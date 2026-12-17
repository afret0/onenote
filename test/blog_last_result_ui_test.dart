import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/lock/app_focus.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/blog_settings_page.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/theme.dart';

import 'blog/fake_github.dart';
import 'blog/fluid_fixture.dart';

void main() {
  late FakeGithub github;

  Future<AppState> seed(WidgetTester tester, {String? lastResultRaw}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_blog_last_ui');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    github = FakeGithub();
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db, blogHttpClient: github.client());
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      useFluidFixture(await loadFluidFixture());
      final nb = await db.createNotebook('博客本');
      await db.setNotebookType(nb.id, AppDb.notebookTypeBlog);
      now += 1000;
      await db.createNote(nb.id, title: '游记', content: '旅行正文');
      await db.setSetting(AppDb.blogDeployRepoKey, 'afret0/afret0.github.io');
      await db.setSetting(AppDb.blogTokenKey, 'tok');
      await db.setSetting(AppDb.blogSiteUrlKey, 'https://blog.afreto.top');
      if (lastResultRaw != null) {
        await db.setSetting(AppDb.blogLastResultKey, lastResultRaw);
      }
      await state.init();
    });
    addTearDown(() => fluidAssetLoaderOverride = null);
    return state;
  }

  Widget wrap(Widget home) => MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: home,
      );

  testWidgets('重建全站行展示上次结果, 未配镜像不含镜像字样', (tester) async {
    final state = await seed(tester);
    await tester.runAsync(() async {
      final outcome = await state.blog.rebuildNow();
      expect(outcome.ok, isTrue, reason: outcome.error);
    });
    await tester.pumpWidget(wrap(BlogSettingsPage(state: state)));
    await tester.pumpAndSettle();
    final line = find.textContaining('上次重建 · ');
    expect(line, findsOneWidget);
    final text = tester.widget<Text>(line).data!;
    expect(text, contains('成功'));
    expect(text, contains('全站已重建并推送到部署仓库'));
    expect(text, isNot(contains('镜像')));
  });

  testWidgets('镜像失败的上次结果显示部分成功并染危险色', (tester) async {
    final raw = const BlogLastResult(
      id: 1,
      kind: BlogLastResult.kindRebuild,
      ok: true,
      atMs: 1700000000000,
      message: '全站已重建并推送到部署仓库',
      detail: '推送 3 个文件',
      mirrorOk: false,
      mirrorError: 'disk full',
    ).encode();
    final state = await seed(tester, lastResultRaw: raw);
    await tester.pumpWidget(wrap(BlogSettingsPage(state: state)));
    await tester.pumpAndSettle();
    final line = find.textContaining('部分成功');
    expect(line, findsOneWidget);
    final text = tester.widget<Text>(line);
    expect(text.data, contains('镜像失败：disk full'));
    expect(text.style?.color, buildInkTheme(Brightness.dark).extension<InkTokens>()!.danger);
  });

  testWidgets('后台完成的博客结果回前台补提示且停留 10 秒', (tester) async {
    final state = await seed(tester);
    AppFocus.debugForeground = false;
    addTearDown(() => AppFocus.debugForeground = null);
    await tester.pumpWidget(wrap(HomePage(state: state)));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final outcome = await state.blog.rebuildNow();
      expect(outcome.ok, isTrue, reason: outcome.error);
    });
    await tester.pump();
    expect(find.textContaining('全站已重建并推送到部署仓库'), findsNothing);

    AppFocus.debugReturnToForeground();
    // 通知源自 runAsync，回前台续体落在真实区，pump _flush 不到真实微任务。
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('全站已重建并推送到部署仓库'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).duration,
        const Duration(seconds: 10));

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.textContaining('全站已重建并推送到部署仓库'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}