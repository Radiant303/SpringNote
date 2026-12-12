import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spring_note/core/attachments/pending_image.dart';
import 'package:spring_note/core/models/app_config.dart';
import 'package:spring_note/core/models/cloud_sync_config.dart';
import 'package:spring_note/core/models/global_sign_item.dart';
import 'package:spring_note/core/models/local_data_state.dart';
import 'package:spring_note/core/models/model_config.dart';
import 'package:spring_note/core/models/model_reference.dart';
import 'package:spring_note/core/models/provider_config.dart';
import 'package:spring_note/core/models/structured_note_section_config.dart';
import 'package:spring_note/core/models/structured_work_note.dart';
import 'package:spring_note/core/models/wallpaper_settings.dart';
import 'package:spring_note/app.dart';
import 'package:spring_note/core/router/app_shell.dart';
import 'package:spring_note/core/services/cloud_sync_service.dart';
import 'package:spring_note/core/services/ai_client_service.dart';
import 'package:spring_note/core/services/daily_note_service.dart';
import 'package:spring_note/core/services/desktop_widget_controller.dart';
import 'package:spring_note/core/services/home_overview_service.dart';
import 'package:spring_note/core/services/pending_image_clipboard_service.dart';
import 'package:spring_note/core/services/pending_image_service.dart';
import 'package:spring_note/core/services/local_data_service.dart';
import 'package:spring_note/core/services/stats_service.dart';
import 'package:spring_note/core/services/update_check_service.dart';
import 'package:spring_note/core/theme/app_theme.dart';
import 'package:spring_note/features/home/home_page.dart';
import 'package:spring_note/src/rust/stats.dart' as rust_stats;

void main() {
  testWidgets(
    'SpringNote app disables theme transition to avoid input flicker',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        SpringNoteApp(
          localDataService: _ImmediateLocalDataService(_testLocalDataState()),
          statsService: const _NoopStartupStatsService(),
        ),
      );

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.themeAnimationDuration, Duration.zero);
      expect(app.themeAnimationCurve, Curves.linear);
    },
  );

  testWidgets('SpringNote app shows home shell', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final temp = await tester.runAsync(
      () => Directory.systemTemp.createTemp('spring_note_widget_test_'),
    );
    expect(temp, isNotNull);

    addTearDown(() async {
      final directory = temp;
      if (directory != null && await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    final state = await tester.runAsync(
      () => LocalDataService(appDataPath: temp!.path).initialize(),
    );
    expect(state, isNotNull);
    // AppConfig.defaults() 的语言跟随宿主系统 locale（CI 是英文环境，
    // 结构化栏目默认标题会变成英文），这里固定为中文，保证断言与宿主无关。
    final rawState = state!;
    final zhState = rawState.copyWith(
      config: rawState.config.copyWith(
        language: 'zh',
        structuredNoteSections: StructuredNoteSectionConfig.defaultsFor('zh'),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: zhState,
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    expect(find.text('首页'), findsOneWidget);
    expect(find.text('EARNINGS TODAY'), findsOneWidget);
    expect(find.text('完成事项'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    expect(find.text('偏好设置'), findsOneWidget);
  });

  testWidgets('rapid sidebar clicks after startup keep the active page in sync', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    expect(tester.binding.semanticsEnabled, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: _testLocalDataState(),
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    final sidebar = find.byType(GlobalSidebar);
    const buttons = [
      (Icons.sticky_note_2_outlined, AppSection.notes),
      (Icons.menu_book_outlined, AppSection.memory),
      (Icons.settings_outlined, AppSection.settings),
      (Icons.settings_outlined, AppSection.settings),
      (Icons.dashboard_outlined, AppSection.home),
    ];
    for (var round = 0; round < 3; round++) {
      for (final (icon, section) in buttons) {
        await tester.tap(
          find.descendant(of: sidebar, matching: find.byIcon(icon)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.widget<GlobalSidebar>(sidebar).selectedSection, section);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('wallpaper theme keeps state surfaces readable', (
    WidgetTester tester,
  ) async {
    final localDataState = _testLocalDataState(
      config: AppConfig.defaults().copyWith(
        wallpaperSettings: WallpaperSettings.defaults.copyWith(
          transparentControls: true,
          controlAlpha: 0.2,
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: localDataState,
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    final colors = AppTheme.colors(tester.element(find.byType(HomePage)));
    expect(colors.surface.a, 0.2);
    expect(colors.surfaceMuted.a, 0.2);
    expect(colors.surfaceHover.a, 0.30);
    expect(colors.surfacePressed.a, 0.30);
    expect(colors.inputFocusedFill.a, 0.30);
  });

  testWidgets('startup cloud sync confirmation shows home warning', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cloudSyncService = _StartupPendingCloudSyncService();
    final localDataState = _testLocalDataState(
      config: AppConfig.defaults().copyWith(
        cloudSync: CloudSyncConfig.defaults().copyWith(
          enabled: true,
          serverUrl: 'https://example.com/dav',
          username: 'me',
          password: 'token',
          syncOnStartup: true,
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: localDataState,
          cloudSyncService: cloudSyncService,
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    await _pumpUntil(
      tester,
      () => find.text('自动同步遇到问题，请手动同步').evaluate().isNotEmpty,
      'startup cloud sync warning to be shown',
    );

    expect(cloudSyncService.syncCalls, 1);
    expect(find.text('自动同步遇到问题，请手动同步'), findsOneWidget);
  });

  testWidgets('startup cloud sync retries transient failures silently', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cloudSyncService = _RetryingStartupCloudSyncService([
      const CloudSyncResult(
        ok: false,
        message: '无法连接 WebDAV 服务: DNS lookup failed',
        errorCode: 'network',
      ),
      const CloudSyncResult(
        ok: false,
        message: '列出远端文件：HTTP 502',
        errorCode: 'webdav',
      ),
      const CloudSyncResult(ok: true, message: '笔记自动同步完成'),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: _startupSyncLocalDataState(),
          cloudSyncService: cloudSyncService,
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 1,
      'initial startup cloud sync to finish',
    );
    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 2,
      'startup cloud sync retry to finish',
    );
    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 3,
      'second startup cloud sync retry to finish',
    );

    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);
  });

  testWidgets('startup cloud sync shows warning after retry exhaustion', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cloudSyncService = _RetryingStartupCloudSyncService(
      List.filled(
        4,
        const CloudSyncResult(
          ok: false,
          message: '读取远端同步清单超时',
          errorCode: 'network',
        ),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: _startupSyncLocalDataState(),
          cloudSyncService: cloudSyncService,
          updateCheckService: _IdleUpdateCheckService(),
        ),
      ),
    );

    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 1,
      'initial startup cloud sync to finish',
    );
    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 2,
      'first startup cloud sync retry to finish',
    );
    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await _pumpUntil(
      tester,
      () => cloudSyncService.syncCalls == 3,
      'second startup cloud sync retry to finish',
    );
    expect(find.text('自动同步遇到问题，请手动同步'), findsNothing);

    await tester.pump(const Duration(seconds: 15));
    await _pumpUntil(
      tester,
      () =>
          cloudSyncService.syncCalls == 4 &&
          find.text('自动同步遇到问题，请手动同步').evaluate().isNotEmpty,
      'startup cloud sync warning to be shown after retries',
    );

    expect(find.text('自动同步遇到问题，请手动同步'), findsOneWidget);
  });

  testWidgets('startup update check retries offline failure silently', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final updateCheckService = _RetryingUpdateCheckService([
      UpdateCheckResult.failedWithKind(
        currentVersion: '1.0.0',
        failureKind: UpdateCheckFailureKind.offline,
      ),
      UpdateCheckResult.updateAvailable(
        currentVersion: '1.0.0',
        latest: const AppUpdateInfo(
          version: '1.0.1',
          changeTime: '2026-06-30',
          downloadUrl: 'https://example.com/SpringNote.exe',
          changelog: '更新内容',
        ),
      ),
    ]);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: AppShell(
          localDataState: _testLocalDataState(),
          updateCheckService: updateCheckService,
        ),
      ),
    );

    await _pumpUntil(
      tester,
      () => updateCheckService.calls == 1,
      'initial update check to finish',
    );
    expect(find.text('更新检测失败'), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    await _pumpUntil(
      tester,
      () => updateCheckService.calls == 2,
      'retry update check to finish',
    );

    expect(find.textContaining('发现新版本 1.0.1'), findsOneWidget);
  });

  testWidgets('home input updates overview with mock structured result', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();
    final localDataState = _testLocalDataState();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: localDataState,
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
        ),
      ),
    );

    await tester.enterText(
      find.byType(TextField),
      '完成首页输入流程\n问题：按钮状态需要校验\n明天补充更多测试',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => fakeHomeOverviewService.savedOverview != null,
      'home overview to be saved',
    );

    expect(find.text('完成首页输入流程'), findsOneWidget);
    expect(find.text('问题：按钮状态需要校验'), findsOneWidget);
    expect(find.text('明天补充更多测试'), findsOneWidget);
    expect(fakeDailyNoteService.savedNote, isNotNull);
    expect(fakeHomeOverviewService.savedOverview, isNotNull);
    expect(fakeDailyNoteService.savedNote?.rawInput, contains('完成首页输入流程'));
    expect(
      fakeHomeOverviewService.savedOverview?.itemsFor(
        StructuredNoteSectionIds.a,
      ),
      contains('完成首页输入流程'),
    );
  });

  testWidgets('home keeps the next draft while generation is running', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final aiClientService = _DelayedStructuredAiClientService();
    final homeOverviewService = _FakeHomeOverviewService();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(),
          dailyNoteService: _FakeDailyNoteService(),
          homeOverviewService: homeOverviewService,
          aiClientService: aiClientService,
        ),
      ),
    );

    final inputFinder = find.byType(TextField);
    await tester.enterText(inputFinder, '第一条整理内容');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => aiClientService.started,
      'structured generation to start',
    );

    expect(tester.widget<TextField>(inputFinder).enabled, isTrue);
    await tester.enterText(inputFinder, '下一条预先输入的内容');
    expect(
      tester.widget<TextField>(inputFinder).controller?.text,
      '下一条预先输入的内容',
    );

    aiClientService.complete();
    await _pumpUntil(
      tester,
      () => homeOverviewService.savedOverview != null,
      'structured generation to finish',
    );

    expect(aiClientService.generatedInput, '第一条整理内容');
    expect(
      tester.widget<TextField>(inputFinder).controller?.text,
      '下一条预先输入的内容',
    );
  });

  testWidgets('home overview reads section titles from config', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final defaults = StructuredNoteSectionConfig.defaults;
    final config = AppConfig.defaults().copyWith(
      structuredNoteSections: [
        defaults[0].copyWith(title: '今日进展'),
        defaults[1].copyWith(title: '当前阻塞'),
        defaults[2].copyWith(title: '后续安排'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(config: config),
          homeOverviewService: _FakeHomeOverviewService(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Overview · 今日进展'), findsOneWidget);
    expect(find.text('Featured · 当前阻塞'), findsOneWidget);
    expect(find.text('Overview · 后续安排'), findsOneWidget);
  });

  testWidgets('home overview dialog shows full sections and switches columns', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const overview = StructuredWorkNote(
      rawInput: '',
      sections: [
        StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.a,
          items: ['进展一', '进展二', '进展完整内容'],
        ),
        StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.b,
          items: ['问题一', '问题二', '问题完整内容'],
        ),
        StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.c,
          items: ['计划一', '计划二', '计划完整内容'],
        ),
      ],
    );
    final homeOverviewService = _FakeHomeOverviewService(
      initialOverview: overview,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(),
          homeOverviewService: homeOverviewService,
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.text('进展一').evaluate().isNotEmpty,
      'home overview to load',
    );

    expect(find.text('进展完整内容'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-overview-card-0')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('home-overview-details-dialog')),
      findsOneWidget,
    );
    final detailsDialog = tester.widget<Dialog>(
      find.byKey(const ValueKey('home-overview-details-dialog')),
    );
    expect(detailsDialog.shape, isA<RoundedRectangleBorder>());
    expect(find.text('进展完整内容'), findsOneWidget);
    expect(find.text('问题完整内容'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('home-overview-details-section-1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('进展完整内容'), findsNothing);
    expect(find.text('问题完整内容'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-overview-details-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-overview-card-1')));
    await tester.pumpAndSettle();
    expect(find.text('问题完整内容'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-overview-details-close')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('home-overview-card-2')));
    await tester.pumpAndSettle();
    expect(find.text('计划完整内容'), findsOneWidget);
  });

  testWidgets('home reports local fallback when structured AI returns null', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dailyNoteService = _FakeDailyNoteService();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(
            config: _textOnlyGenerationConfig(),
          ),
          dailyNoteService: dailyNoteService,
          homeOverviewService: _FakeHomeOverviewService(),
          aiClientService: const _StructuredFailureAiClientService(),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '完成结构化降级测试');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => dailyNoteService.savedNote != null,
      'local structured fallback',
    );

    expect(
      dailyNoteService.savedNote?.itemsFor(StructuredNoteSectionIds.a),
      contains('完成结构化降级测试'),
    );
    expect(find.textContaining('本地 mock / 简单合并'), findsOneWidget);
  });

  for (final shortcut in const [
    (name: 'ctrl enter', key: LogicalKeyboardKey.controlLeft),
    (name: 'meta enter', key: LogicalKeyboardKey.metaLeft),
  ]) {
    testWidgets('home input submits with ${shortcut.name}', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeDailyNoteService = _FakeDailyNoteService();
      final fakeHomeOverviewService = _FakeHomeOverviewService();
      final localDataState = _testLocalDataState();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: HomePage(
            localDataState: localDataState,
            dailyNoteService: fakeDailyNoteService,
            homeOverviewService: fakeHomeOverviewService,
          ),
        ),
      );

      await tester.enterText(find.byType(TextField), '用快捷键整理首页内容');
      await tester.sendKeyDownEvent(shortcut.key);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(shortcut.key);
      await _pumpUntil(
        tester,
        () => fakeDailyNoteService.savedNote != null,
        'daily note to be saved after ${shortcut.name}',
      );

      expect(fakeDailyNoteService.savedNote, isNotNull);
      expect(fakeHomeOverviewService.savedOverview, isNotNull);
      expect(fakeDailyNoteService.savedNote?.rawInput, contains('用快捷键整理首页内容'));
      expect(
        fakeHomeOverviewService.savedOverview?.itemsFor(
          StructuredNoteSectionIds.a,
        ),
        contains('用快捷键整理首页内容'),
      );
    });
  }

  testWidgets('home input submits with enter when submit shortcut is enter', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(
            config: AppConfig.defaults().copyWith(submitShortcut: 'enter'),
          ),
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '回车直接发送的内容');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pumpUntil(
      tester,
      () => fakeDailyNoteService.savedNote != null,
      'daily note to be saved after enter',
    );

    expect(fakeDailyNoteService.savedNote?.rawInput, contains('回车直接发送的内容'));
  });

  testWidgets('home input ctrl enter inserts newline in enter submit mode', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeDailyNoteService = _FakeDailyNoteService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(
            config: AppConfig.defaults().copyWith(submitShortcut: 'enter'),
          ),
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: _FakeHomeOverviewService(),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '第一行');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(fakeDailyNoteService.savedNote, isNull);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      '第一行\n',
    );
  });

  testWidgets('home attachment buttons add files to submitted note', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final imageBytes = Uint8List.fromList(_transparentPngBytes);
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();
    final fakePendingImageService = _FakePendingImageService();
    final localDataState = _testLocalDataState(
      config: AppConfig.defaults().copyWith(language: 'zh'),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: localDataState,
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
          pendingImageService: fakePendingImageService,
          imageAttachmentPicker: () async => [
            PendingImage(
              id: 'picked-image',
              bytes: imageBytes,
              name: 'screenshot.png',
              extension: 'png',
            ),
          ],
          documentAttachmentPicker: () async => const [
            HomeAttachment(
              path: '/Users/demo/Documents/spec.pdf',
              name: 'spec.pdf',
              kind: HomeAttachmentKind.document,
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.byTooltip('上传图片'));
    await tester.pump();
    await tester.tap(find.byTooltip('添加文件'));
    await tester.pump();

    expect(find.text('图片 · screenshot.png'), findsOneWidget);
    expect(find.text('文件 · spec.pdf'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '整理附件内容');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => fakeDailyNoteService.savedNote != null,
      'daily note with attachments to be saved',
    );

    expect(fakeDailyNoteService.savedNote, isNotNull);
    expect(fakePendingImageService.savedBytes.single, imageBytes);
    final rawInput = fakeDailyNoteService.savedNote?.rawInput ?? '';
    expect(rawInput, contains('整理附件内容'));
    expect(rawInput, contains('图片：'));
    expect(rawInput, contains('![screenshot.png](../images/screenshot.png)'));
    expect(rawInput, contains('附件：'));
    expect(rawInput, contains('[文件] spec.pdf'));
    expect(rawInput, contains('/Users/demo/Documents/spec.pdf'));
  });

  testWidgets('home image attachment is sent to AI as multimodal input', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final imageBytes = Uint8List.fromList(_transparentPngBytes);
    final aiClientService = _RecordingAiClientService();
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();
    final fakePendingImageService = _FakePendingImageService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(
            config: _imageCapableGenerationConfig(),
          ),
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
          pendingImageService: fakePendingImageService,
          aiClientService: aiClientService,
          imageAttachmentPicker: () async => [
            PendingImage(
              id: 'picked-image',
              bytes: imageBytes,
              name: 'screen.jpg',
              extension: 'jpg',
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.byTooltip('上传图片'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '根据截图整理今天进展');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => aiClientService.generatedImages != null,
      'AI image inputs to be recorded',
    );

    expect(aiClientService.generatedInput, contains('根据截图整理今天进展'));
    expect(
      aiClientService.generatedInput,
      contains('![screen.jpg](../images/screen.jpg)'),
    );
    expect(aiClientService.generatedImages, hasLength(1));
    final image = aiClientService.generatedImages!.single;
    expect(image.name, 'screen.jpg');
    expect(image.mimeType, 'image/jpeg');
    expect(image.bytes, imageBytes);
    expect(
      fakeDailyNoteService.savedNote?.itemsFor(StructuredNoteSectionIds.a),
      contains('AI 识别了 1 张图片'),
    );
  });

  testWidgets('home image attachments enforce count and size limits', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final imageBytes = Uint8List.fromList(_transparentPngBytes);
    final oversizedBytes = Uint8List(5 * 1024 * 1024 + 1);
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakePendingImageService = _FakePendingImageService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(
            config: _imageCapableGenerationConfig(),
          ),
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: _FakeHomeOverviewService(),
          pendingImageService: fakePendingImageService,
          imageAttachmentPicker: () async => [
            for (var index = 0; index < 11; index++)
              PendingImage(
                id: 'picked-image-$index',
                bytes: imageBytes,
                name: 'screen-$index.png',
                extension: 'png',
              ),
            PendingImage(
              id: 'oversized-image',
              bytes: oversizedBytes,
              name: 'huge.png',
              extension: 'png',
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.byTooltip('上传图片'));
    await tester.pump();

    expect(find.text('图片 · screen-0.png'), findsOneWidget);
    expect(find.text('图片 · screen-3.png'), findsOneWidget);
    expect(find.text('图片 · screen-9.png'), findsOneWidget);
    expect(find.text('图片 · screen-10.png'), findsNothing);
    expect(find.text('图片 · huge.png'), findsNothing);
    expect(find.textContaining('单张图片不能超过 5 MB'), findsOneWidget);
    expect(find.textContaining('最多添加 10 张图片'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => fakeDailyNoteService.savedNote != null,
      'daily note with limited image attachments to be saved',
    );

    expect(fakePendingImageService.savedBytes, hasLength(10));
  });

  testWidgets('home image attachment unsupported by AI is saved but not sent', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final svgBytes = Uint8List.fromList('<svg></svg>'.codeUnits);
    final aiClientService = _RecordingAiClientService();
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakePendingImageService = _FakePendingImageService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: _testLocalDataState(),
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: _FakeHomeOverviewService(),
          pendingImageService: fakePendingImageService,
          aiClientService: aiClientService,
          imageAttachmentPicker: () async => [
            PendingImage(
              id: 'picked-svg',
              bytes: svgBytes,
              name: 'diagram.svg',
              extension: 'svg',
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.byTooltip('上传图片'));
    await tester.pump();
    expect(find.text('图片 · diagram.svg'), findsOneWidget);
    expect(find.textContaining('不会发送给 AI'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '整理 SVG 图');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => aiClientService.generatedImages != null,
      'AI image inputs to be recorded for unsupported image',
    );

    expect(aiClientService.generatedImages, isEmpty);
    expect(fakePendingImageService.savedBytes.single, svgBytes);
    expect(
      fakeDailyNoteService.savedNote?.rawInput,
      contains('![diagram.svg](../images/diagram.svg)'),
    );
  });

  testWidgets(
    'home image attachment for text-only model is saved but not sent',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final imageBytes = Uint8List.fromList(_transparentPngBytes);
      final aiClientService = _RecordingAiClientService();
      final fakeDailyNoteService = _FakeDailyNoteService();
      final fakePendingImageService = _FakePendingImageService();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: HomePage(
            localDataState: _testLocalDataState(
              config: _textOnlyGenerationConfig(),
            ),
            dailyNoteService: fakeDailyNoteService,
            homeOverviewService: _FakeHomeOverviewService(),
            pendingImageService: fakePendingImageService,
            aiClientService: aiClientService,
            imageAttachmentPicker: () async => [
              PendingImage(
                id: 'picked-png',
                bytes: imageBytes,
                name: 'screen.png',
                extension: 'png',
              ),
            ],
          ),
        ),
      );

      await tester.tap(find.byTooltip('上传图片'));
      await tester.pump();
      expect(find.text('图片 · screen.png'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '整理文本模型截图');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('home-smart-generate-button')),
      );
      await _pumpUntil(
        tester,
        () => fakeDailyNoteService.savedNote != null,
        'daily note for text-only image attachment to be saved',
      );

      expect(aiClientService.generatedImages, isEmpty);
      expect(fakePendingImageService.savedBytes.single, imageBytes);
      expect(
        fakeDailyNoteService.savedNote?.rawInput,
        contains('![screen.png](../images/screen.png)'),
      );
      expect(find.text('当前智能生成模型未标记支持图像输入，图片已保存进日报但未发送给 AI。'), findsOneWidget);
    },
  );

  testWidgets('home paste image saves markdown path on submit', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final imageBytes = Uint8List.fromList(_transparentPngBytes);
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();
    final fakePendingImageService = _FakePendingImageService();
    final localDataState = _testLocalDataState();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: localDataState,
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
          pendingImageClipboardService: _FakePendingImageClipboardService(
            imageBytes,
          ),
          pendingImageService: fakePendingImageService,
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(find.text('图片 · clipboard.png'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '整理带图日报');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => fakeDailyNoteService.savedNote != null,
      'daily note with pasted image to be saved',
    );

    expect(fakeDailyNoteService.savedNote, isNotNull);
    expect(
      fakePendingImageService.notePath,
      contains(_joinPath('notes', 'daily')),
    );
    expect(fakePendingImageService.notePath, endsWith('.md'));
    expect(fakePendingImageService.savedBytes.single, imageBytes);
    final rawInput = fakeDailyNoteService.savedNote?.rawInput ?? '';
    expect(rawInput, contains('整理带图日报'));
    expect(rawInput, contains('![clipboard.png](../images/clipboard.png)'));
    expect(find.text('图片 · clipboard.png'), findsNothing);
  });

  testWidgets('home image markdown keeps readable non-ascii relative path', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final imageBytes = Uint8List.fromList(_transparentPngBytes);
    final fakeDailyNoteService = _FakeDailyNoteService();
    final fakeHomeOverviewService = _FakeHomeOverviewService();
    final fakePendingImageService = _FakePendingImageService();
    final localDataState = _testLocalDataState();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: localDataState,
          dailyNoteService: fakeDailyNoteService,
          homeOverviewService: fakeHomeOverviewService,
          pendingImageClipboardService: _FakePendingImageClipboardService(
            imageBytes,
            name: '【哲风壁纸】庭院雨景-树木-清新.png',
          ),
          pendingImageService: fakePendingImageService,
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('home-smart-generate-button')));
    await _pumpUntil(
      tester,
      () => fakeDailyNoteService.savedNote != null,
      'daily note with non-ascii image to be saved',
    );

    expect(fakeDailyNoteService.savedNote, isNotNull);
    final rawInput = fakeDailyNoteService.savedNote?.rawInput ?? '';
    expect(
      rawInput,
      contains('![【哲风壁纸】庭院雨景-树木-清新.png](../images/【哲风壁纸】庭院雨景-树木-清新.png)'),
    );
  });

  testWidgets('home income stays in sync with desktop widget controller', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final localDataState = _testLocalDataState(
      config: AppConfig.defaults().copyWith(
        dailyWorkHours: 1,
        dailySalary: 3600,
      ),
    );
    final controller = DesktopWidgetController(
      statsService: const _FakeStatsService(),
      tickDuration: const Duration(seconds: 1),
    )..attach(localDataState);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: HomePage(
          localDataState: localDataState,
          homeOverviewService: _FakeHomeOverviewService(),
          desktopWidgetController: controller,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('10'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('11'), findsOneWidget);
    expect(find.text('+1.000 c/s'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}

LocalDataState _testLocalDataState({AppConfig? config}) {
  final tempDir = Directory.systemTemp.createTempSync(
    'spring_note_widget_test_',
  );
  addTearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });
  final notes = _joinPath(tempDir.path, 'notes');
  return LocalDataState(
    dataDirectory: tempDir.path,
    configPath: _joinPath(tempDir.path, 'config.json'),
    dailyNotesDirectory: _joinPath(notes, 'daily'),
    weeklyNotesDirectory: _joinPath(notes, 'weekly'),
    monthlyNotesDirectory: _joinPath(notes, 'monthly'),
    config: config ?? AppConfig.defaults(),
  );
}

LocalDataState _startupSyncLocalDataState() {
  return _testLocalDataState(
    config: AppConfig.defaults().copyWith(
      cloudSync: CloudSyncConfig.defaults().copyWith(
        enabled: true,
        serverUrl: 'https://example.com/dav',
        username: 'me',
        password: 'token',
        syncOnStartup: true,
      ),
    ),
  );
}

AppConfig _imageCapableGenerationConfig() {
  return _generationConfig(
    const ModelConfig(
      modelId: 'gpt-4.1-mini',
      displayName: 'GPT-4.1 Mini',
      inputModes: ['text', 'image'],
    ),
  );
}

AppConfig _textOnlyGenerationConfig() {
  return _generationConfig(
    const ModelConfig(modelId: 'qwen-plus', displayName: 'Qwen Plus'),
  );
}

AppConfig _generationConfig(ModelConfig model) {
  const providerId = 'test-provider';
  return AppConfig.defaults().copyWith(
    providers: [
      ProviderConfig(
        id: providerId,
        enabled: true,
        name: 'Test Provider',
        protocol: 'openaiCompatible',
        apiKey: 'test-key',
        baseUrl: 'https://example.com/v1',
        apiPath: '/chat/completions',
        models: [model],
      ),
    ],
    defaultModels: {
      ...AppConfig.defaults().defaultModels,
      'intelligentGenerationModel': ModelReference.encode(
        providerId: providerId,
        modelId: model.modelId,
      ),
    },
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition,
  String description,
) async {
  for (var index = 0; index < 20; index++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) {
      return;
    }
  }
  fail('Timed out waiting for $description.');
}

String _joinPath(String left, String right) {
  if (left.endsWith(Platform.pathSeparator)) {
    return '$left$right';
  }
  return '$left${Platform.pathSeparator}$right';
}

String _sharedImagePathForNote(String notePath, String imageName) {
  final noteDirectory = File(notePath).parent;
  final notesDirectory = noteDirectory.parent;
  return _joinPath(_joinPath(notesDirectory.path, 'images'), imageName);
}

class _FakeDailyNoteService extends DailyNoteService {
  StructuredWorkNote? savedNote;

  @override
  Future<String> readDailyMarkdown({
    required String dailyNotesDirectory,
    required DateTime date,
  }) async {
    return '';
  }

  @override
  Future<String> mergeStructuredNote({
    required String dailyNotesDirectory,
    required DateTime date,
    required StructuredWorkNote note,
    List<StructuredNoteSectionConfig> sectionConfigs =
        StructuredNoteSectionConfig.defaults,
    String? mergedMarkdown,
    String language = 'zh',
  }) async {
    savedNote = note;
    return '$dailyNotesDirectory\\2026-06-18.md';
  }
}

class _FakeHomeOverviewService extends HomeOverviewService {
  _FakeHomeOverviewService({this.initialOverview = StructuredWorkNote.empty});

  final StructuredWorkNote initialOverview;
  StructuredWorkNote? savedOverview;

  @override
  Future<StructuredWorkNote> readOverview({
    required String appDataDir,
    required DateTime date,
  }) async {
    return initialOverview;
  }

  @override
  Future<StructuredWorkNote> mergeAndSaveOverview({
    required String appDataDir,
    required DateTime date,
    required StructuredWorkNote current,
    required StructuredWorkNote incoming,
  }) async {
    savedOverview = incoming.mergeWithOlder(current);
    return savedOverview!;
  }
}

class _FakePendingImageClipboardService extends PendingImageClipboardService {
  const _FakePendingImageClipboardService(
    this.bytes, {
    this.name = 'clipboard.png',
  });

  final Uint8List bytes;
  final String name;

  @override
  Future<List<PendingImage>> readPendingImages() async {
    return [
      PendingImage(
        id: 'test-image',
        bytes: bytes,
        name: name,
        extension: 'png',
      ),
    ];
  }
}

class _FakePendingImageService extends PendingImageService {
  String? notePath;
  final List<Uint8List> savedBytes = [];

  @override
  Future<List<SavedPendingImage>> saveForDailyNote({
    required String notePath,
    required List<PendingImage> images,
  }) async {
    this.notePath = notePath;
    savedBytes.addAll(images.map((image) => image.bytes));
    return images
        .map(
          (image) => SavedPendingImage(
            path: _sharedImagePathForNote(notePath, image.name),
            name: image.name,
            markdownPath: '../images/${image.name}',
          ),
        )
        .toList();
  }
}

class _RecordingAiClientService extends AiClientService {
  String? generatedInput;
  List<AiImageInput>? generatedImages;

  @override
  Future<List<GlobalSignDraftItem>?> generateGlobalSign({
    required String appDataDir,
    required AppConfig config,
    required DateTime date,
    required String dailyMarkdown,
    required String currentItemsJson,
    required String rawInput,
  }) async {
    return null;
  }

  @override
  Future<StructuredWorkNote?> generateStructuredNote({
    required String appDataDir,
    required AppConfig config,
    required String input,
    List<AiImageInput> images = const [],
  }) async {
    generatedInput = input;
    generatedImages = List.of(images);
    return StructuredWorkNote(
      rawInput: input,
      sections: [
        StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.a,
          items: ['AI 识别了 ${images.length} 张图片'],
        ),
        const StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.b,
          items: [],
        ),
        const StructuredWorkNoteSection(
          id: StructuredNoteSectionIds.c,
          items: [],
        ),
      ],
    );
  }

  @override
  Future<String?> mergeDailyMarkdown({
    required String appDataDir,
    required AppConfig config,
    required String existingMarkdown,
    required StructuredWorkNote note,
    required DateTime date,
  }) async {
    return note.rawInput;
  }
}

class _DelayedStructuredAiClientService extends AiClientService {
  final Completer<StructuredWorkNote?> _completer = Completer();
  bool started = false;
  String? generatedInput;

  @override
  Future<List<GlobalSignDraftItem>?> generateGlobalSign({
    required String appDataDir,
    required AppConfig config,
    required DateTime date,
    required String dailyMarkdown,
    required String currentItemsJson,
    required String rawInput,
  }) async {
    return null;
  }

  @override
  Future<StructuredWorkNote?> generateStructuredNote({
    required String appDataDir,
    required AppConfig config,
    required String input,
    List<AiImageInput> images = const [],
  }) {
    started = true;
    generatedInput = input;
    return _completer.future;
  }

  void complete() {
    final input = generatedInput ?? '';
    _completer.complete(
      StructuredWorkNote(
        rawInput: input,
        sections: [
          StructuredWorkNoteSection(
            id: StructuredNoteSectionIds.a,
            items: [input],
          ),
          const StructuredWorkNoteSection(
            id: StructuredNoteSectionIds.b,
            items: [],
          ),
          const StructuredWorkNoteSection(
            id: StructuredNoteSectionIds.c,
            items: [],
          ),
        ],
      ),
    );
  }

  @override
  Future<String?> mergeDailyMarkdown({
    required String appDataDir,
    required AppConfig config,
    required String existingMarkdown,
    required StructuredWorkNote note,
    required DateTime date,
  }) async {
    return note.rawInput;
  }
}

class _StructuredFailureAiClientService extends AiClientService {
  const _StructuredFailureAiClientService();

  @override
  Future<List<GlobalSignDraftItem>?> generateGlobalSign({
    required String appDataDir,
    required AppConfig config,
    required DateTime date,
    required String dailyMarkdown,
    required String currentItemsJson,
    required String rawInput,
  }) async {
    return null;
  }

  @override
  Future<StructuredWorkNote?> generateStructuredNote({
    required String appDataDir,
    required AppConfig config,
    required String input,
    List<AiImageInput> images = const [],
  }) async {
    return null;
  }

  @override
  Future<String?> mergeDailyMarkdown({
    required String appDataDir,
    required AppConfig config,
    required String existingMarkdown,
    required StructuredWorkNote note,
    required DateTime date,
  }) async {
    return note.rawInput;
  }
}

class _FakeStatsService extends StatsService {
  const _FakeStatsService();

  @override
  Future<rust_stats.StatsSnapshot> readSnapshot({
    required LocalDataState localDataState,
    required DateTime start,
    required DateTime end,
  }) async {
    return const rust_stats.StatsSnapshot(
      summary: rust_stats.StatsSummary(
        summaries: 0,
        fimCompletions: 0,
        totalRecords: 0,
        dailyNotes: 0,
        weeklyNotes: 0,
        monthlyNotes: 0,
        inputTokens: 0,
        outputTokens: 0,
        cachedTokens: 0,
        appLaunches: 0,
        workSeconds: 10,
        coins: 10,
      ),
      activity: [],
      tokenUsage: [],
      providerUsage: [],
    );
  }

  @override
  Future<void> recordWorkTime({
    required String appDataDir,
    required int workSeconds,
    required double coins,
  }) async {}
}

class _ImmediateLocalDataService extends LocalDataService {
  const _ImmediateLocalDataService(this.state);

  final LocalDataState state;

  @override
  Future<LocalDataState> initialize() async => state;
}

class _NoopStartupStatsService extends StatsService {
  const _NoopStartupStatsService();

  @override
  Future<void> recordAppStartup({required String appDataDir}) async {}
}

class _StartupPendingCloudSyncService extends CloudSyncService {
  int syncCalls = 0;

  @override
  Future<CloudSyncResult> sync({
    required LocalDataState localDataState,
    required CloudSyncTrigger trigger,
    List<String> confirmedDeleteLocal = const [],
    List<String> confirmedDeleteRemote = const [],
    List<String> confirmedOverwriteLocal = const [],
    List<String> confirmedOverwriteRemote = const [],
    List<String> skippedDeleteModifyConflicts = const [],
  }) async {
    syncCalls++;
    return const CloudSyncResult(
      ok: true,
      message: '检测到删除项，请确认后继续同步',
      needsDeleteConfirmation: true,
      pendingDeleteRemote: ['notes/daily/old.md'],
    );
  }
}

class _RetryingStartupCloudSyncService extends CloudSyncService {
  _RetryingStartupCloudSyncService(this.results);

  final List<CloudSyncResult> results;
  int syncCalls = 0;

  @override
  Future<CloudSyncResult> sync({
    required LocalDataState localDataState,
    required CloudSyncTrigger trigger,
    List<String> confirmedDeleteLocal = const [],
    List<String> confirmedDeleteRemote = const [],
    List<String> confirmedOverwriteLocal = const [],
    List<String> confirmedOverwriteRemote = const [],
    List<String> skippedDeleteModifyConflicts = const [],
  }) async {
    final index = syncCalls < results.length ? syncCalls : results.length - 1;
    syncCalls++;
    return results[index];
  }
}

class _IdleUpdateCheckService extends UpdateCheckService {
  @override
  Future<UpdateCheckResult> check({
    UpdateCheckMode mode = UpdateCheckMode.background,
  }) async {
    return UpdateCheckResult.idle;
  }
}

class _RetryingUpdateCheckService extends UpdateCheckService {
  _RetryingUpdateCheckService(this.results);

  final List<UpdateCheckResult> results;
  int calls = 0;

  @override
  Future<UpdateCheckResult> check({
    UpdateCheckMode mode = UpdateCheckMode.background,
  }) async {
    final index = calls < results.length ? calls : results.length - 1;
    calls++;
    return results[index];
  }
}

const _transparentPngBytes = [
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  6,
  0,
  0,
  0,
  31,
  21,
  196,
  137,
  0,
  0,
  0,
  13,
  73,
  68,
  65,
  84,
  120,
  156,
  99,
  248,
  15,
  4,
  0,
  9,
  251,
  3,
  253,
  167,
  132,
  129,
  130,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];
