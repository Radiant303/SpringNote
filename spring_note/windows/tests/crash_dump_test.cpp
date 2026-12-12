#include <windows.h>
#include <dbghelp.h>
#include <process.h>

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

#include "../runner/crash_dump.h"

namespace {

namespace fs = std::filesystem;
constexpr DWORD kTestException = 0xE0000042;
constexpr int kPreviousHandlerExit = 42;

LONG WINAPI PreviousHandler(EXCEPTION_POINTERS*) {
  // End the isolated probe without invoking the system crash dialog.
  TerminateProcess(GetCurrentProcess(), kPreviousHandlerExit);
  return EXCEPTION_CONTINUE_SEARCH;
}

bool CheckDump(const fs::path& path) {
  std::ifstream input(path, std::ios::binary | std::ios::ate);
  if (!input || input.tellg() < static_cast<std::streamoff>(sizeof(MINIDUMP_HEADER))) {
    return false;
  }
  std::vector<char> bytes(static_cast<size_t>(input.tellg()));
  input.seekg(0);
  if (!input.read(bytes.data(), static_cast<std::streamsize>(bytes.size()))) {
    return false;
  }
  PMINIDUMP_DIRECTORY directory = nullptr;
  void* stream = nullptr;
  ULONG size = 0;
  if (!MiniDumpReadDumpStream(bytes.data(), ExceptionStream, &directory,
                              &stream, &size) ||
      size < sizeof(MINIDUMP_EXCEPTION_STREAM)) {
    return false;
  }
  const auto* info = static_cast<const MINIDUMP_EXCEPTION_STREAM*>(stream);
  return info->ExceptionRecord.ExceptionCode == kTestException &&
         info->ExceptionRecord.ExceptionAddress != 0 &&
         info->ThreadId == info->ExceptionRecord.ExceptionInformation[0] &&
         info->ThreadContext.DataSize > 0;
}

bool RunTest(const wchar_t* executable, const fs::path& root) {
  const auto dir = root / L"SpringNote" / L"CrashDumps";
  if (!SetEnvironmentVariableW(L"LOCALAPPDATA", root.c_str())) {
    return false;
  }
  auto run = [executable](const wchar_t* mode) {
    return _wspawnl(_P_WAIT, executable, L"probe", mode, nullptr);
  };
  if (run(L"normal") != 0 || fs::exists(dir)) {
    return false;
  }
  if (run(L"crash") != kPreviousHandlerExit ||
      !CheckDump(dir / L"SpringNote-1.dmp")) {
    return false;
  }
  const auto unrelated = dir / L"unrelated.dmp";
  std::ofstream(unrelated) << "keep";
  for (int slot = 2; slot <= 5; ++slot) {
    std::ofstream(dir / (L"SpringNote-" + std::to_wstring(slot) + L".dmp")) << "old";
  }
  const auto oldest = dir / L"SpringNote-4.dmp";
  fs::last_write_time(oldest, fs::file_time_type::clock::now() - std::chrono::hours(1));
  if (run(L"crash") != kPreviousHandlerExit || !CheckDump(oldest) ||
      fs::file_size(unrelated) != 4) {
    return false;
  }
  size_t count = 0;
  for (const auto& entry : fs::directory_iterator(dir)) {
    if (entry.path().extension() != L".dmp") {
      return false;
    }
    ++count;
  }
  return count == 6;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc == 2) {
    SetErrorMode(SEM_NOGPFAULTERRORBOX);
    SetUnhandledExceptionFilter(PreviousHandler);
    InstallCrashDumpHandler();
    if (wcscmp(argv[1], L"crash") == 0) {
      const ULONG_PTR thread_id = GetCurrentThreadId();
      RaiseException(kTestException, EXCEPTION_NONCONTINUABLE, 1, &thread_id);
    }
    return 0;
  }
  const auto root = fs::current_path() /
                    (L"crash-dump-test-" + std::to_wstring(GetCurrentProcessId()));
  if (!fs::create_directory(root)) {
    return 1;
  }
  const bool passed = RunTest(fs::absolute(argv[0]).c_str(), root);
  fs::remove_all(root);
  std::puts(passed ? "Crash dump and rotation checks passed" : "Crash dump check failed");
  return passed ? 0 : 1;
}
