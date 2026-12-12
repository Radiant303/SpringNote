#include "crash_dump.h"

#include <windows.h>
#include <dbghelp.h>
#include <shlobj.h>
#include <strsafe.h>

namespace {

constexpr int kDumpSlots = 5;
constexpr DWORD kDumpTimeoutMs = 15000;

wchar_t dump_directory[MAX_PATH]{};
HANDLE crash_event = nullptr;
HANDLE writer_thread = nullptr;
DWORD writer_id = 0;
LONG writing = 0;
MINIDUMP_EXCEPTION_INFORMATION exception_info{};
LPTOP_LEVEL_EXCEPTION_FILTER previous_filter = nullptr;

bool SelectDumpSlot(wchar_t (&target)[MAX_PATH]) {
  FILETIME oldest{};
  for (int slot = 1; slot <= kDumpSlots; ++slot) {
    wchar_t path[MAX_PATH];
    if (FAILED(StringCchPrintfW(path, MAX_PATH, L"%s\\SpringNote-%d.dmp",
                                dump_directory, slot))) {
      return false;
    }
    WIN32_FILE_ATTRIBUTE_DATA data{};
    if (!GetFileAttributesExW(path, GetFileExInfoStandard, &data)) {
      if (GetLastError() == ERROR_FILE_NOT_FOUND) {
        return SUCCEEDED(StringCchCopyW(target, MAX_PATH, path));
      }
      continue;
    }
    if (data.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY |
                                 FILE_ATTRIBUTE_REPARSE_POINT)) {
      continue;
    }
    if (!target[0] || CompareFileTime(&data.ftLastWriteTime, &oldest) < 0) {
      oldest = data.ftLastWriteTime;
      StringCchCopyW(target, MAX_PATH, path);
    }
  }
  return target[0] != L'\0';
}

DWORD WINAPI WriteCrashDump(void*) {
  if (WaitForSingleObject(crash_event, INFINITE) != WAIT_OBJECT_0) {
    return 1;
  }
  const int status = SHCreateDirectoryExW(nullptr, dump_directory, nullptr);
  if (status != ERROR_SUCCESS && status != ERROR_ALREADY_EXISTS &&
      status != ERROR_FILE_EXISTS) {
    return 1;
  }

  wchar_t target[MAX_PATH]{};
  wchar_t temporary[MAX_PATH];
  const DWORD pid = GetCurrentProcessId();
  if (!SelectDumpSlot(target) ||
      FAILED(StringCchPrintfW(temporary, MAX_PATH, L"%s\\SpringNote-%lu.tmp",
                              dump_directory, pid))) {
    return 1;
  }
  HANDLE file = CreateFileW(temporary, GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return 1;
  }
  const BOOL written = MiniDumpWriteDump(GetCurrentProcess(), pid, file,
                                         MiniDumpNormal, &exception_info,
                                         nullptr, nullptr);
  CloseHandle(file);
  if (!written || !MoveFileExW(temporary, target, MOVEFILE_REPLACE_EXISTING)) {
    DeleteFileW(temporary);
    return 1;
  }
  return 0;
}

LONG WINAPI OnUnhandledException(EXCEPTION_POINTERS* exception) {
  const DWORD thread_id = GetCurrentThreadId();
  if (thread_id != writer_id) {
    if (InterlockedCompareExchange(&writing, 1, 0) == 0) {
      exception_info = {thread_id, exception, FALSE};
      SetEvent(crash_event);
    }
    // Keep the faulting thread's context alive until DbgHelp finishes.
    WaitForSingleObject(writer_thread, kDumpTimeoutMs);
  }
  return previous_filter ? previous_filter(exception) : EXCEPTION_CONTINUE_SEARCH;
}

}  // namespace

void InstallCrashDumpHandler() {
  wchar_t local[MAX_PATH];
  const DWORD length = GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
  if (writer_thread || !length || length >= MAX_PATH ||
      FAILED(StringCchPrintfW(dump_directory, MAX_PATH,
                              L"%s\\SpringNote\\CrashDumps", local))) {
    return;
  }

  // Reserve a clean stack before Flutter starts. Keep the handler and both
  // handles alive through process teardown, including native plugin shutdown.
  crash_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  if (!crash_event) {
    return;
  }
  writer_thread = CreateThread(nullptr, 0, WriteCrashDump, nullptr, 0, &writer_id);
  if (!writer_thread) {
    CloseHandle(crash_event);
    return;
  }
  previous_filter = SetUnhandledExceptionFilter(OnUnhandledException);
}
