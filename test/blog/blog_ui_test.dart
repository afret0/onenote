import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_service.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/blog_settings_page.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/settings_page.dart';
import 'package:onenote/ui/theme.dart';
import 'package:onenote/ui/widgets.dart';

void main() {
  late List<String> requests;
  late Map<String, Uint8List> remoteFiles;

  http.Client githubClient() => MockClient((request) async {
        final segments = request.url.pathSegments;
        final repo = '${segments[1]}/${segments[2]}';
        final rest = segments.sublist(3);
        requests.add('${request.method} $repo/${rest.join('/')}');
        if (rest.first == 'contents') {
          final path = '$repo/${rest.sublist(1).join('/')}';
          if (request.method == 'GET') {
            final bytes = remoteFiles[path];
            if (bytes == null) {
              return http.Response('{"message":"Not Found"}', 404);
            }
            return http.Response(
                jsonEncode({
                  'sha': gitBlobSha(bytes),
                  'encoding': 'base64',
                  'content': base64Encode(bytes),
                }),
                200);
          }
          if (request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            remoteFiles[path] =
                Uint8List.fromList(base64Decode(body['content'] as String));
            return http.Response(
                jsonEncode({
                  'commit': {'sha': 'commit-${requests.length}'}
                }),
                200);
          }
          if (request.method == 'DELETE') {
            remoteFiles.remove(path);
            return http.Response('{}', 200);
          }
        }
        return http.Response(
            'unexpected ${request.method} ${request.url.path}', 500);
      });

  Future<(AppDb, AppState, Notebook, Note)> seed(WidgetTester tester,
      {bool configured = true}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_blog_ui_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    requests = [];
    remoteFiles = {};
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db, blogHttpClient: githubClient());
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late Notebook blog;
    late Notebook normal;
    late Note post;
    await tester.runAsync(() async {
      blog = await db.createNotebook('博客本');
      await db.setNotebookType(blog.id, AppDb.notebookTypeBlog);
      normal = await db.createNotebook('生活');
      now += 1000;
      post = await db.createNote(blog.id, title: '游记', content: '旅行正文');
      now += 1000;
      await db.createNote(normal.id, title: '杂记', content: '日常');
      if (configured) {
        await db.setSetting(AppDb.blogRepoKey, 'afret0/myblog');
        await db.setSetting(AppDb.blogTokenKey, 'tok');
        await db.setSetting(AppDb.blogSiteUrlKey, 'https://blog.afreto.top');
      }
      await state.init();
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: HomePage(state: state),
    ));
    await tester.pumpAndSettle();
    return (db, state, blog, post);
  }

  Future<void> flushSnackBar(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  }

  testWidgets('笔记本右键可改类型为博客, 笔记菜单出现发布项', (tester) async {
    final (_, state, _, _) = await seed(tester);
    await tester.tap(find.widgetWithText(ScopeTile, '生活'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('修改笔记本类型'));
    await tester.pumpAndSettle();
    expect(find.text('普通笔记本'), findsOneWidget);
    expect(find.text('博客笔记本'), findsOneWidget);
    await tester.tap(find.text('博客笔记本'));
    await tester.pumpAndSettle();
    expect(state.isBlogNotebook(
        state.notebooks.firstWhere((n) => n.name == '生活').id), isTrue);
    expect(find.text('已设为博客笔记本，笔记右键可发布到博客'), findsOneWidget);
    await flushSnackBar(tester);

    await tester.tap(find.widgetWithText(NoteCard, '杂记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('发布到博客'), findsOneWidget);
    await tester.tap(find.text('发布到博客'));
    await tester.pumpAndSettle();
    expect(find.text('发布到博客'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('普通笔记本的笔记菜单没有发布项', (tester) async {
    await seed(tester);
    await tester.tap(find.widgetWithText(NoteCard, '杂记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('发布到博客'), findsNothing);
    expect(find.text('版本历史'), findsOneWidget);
  });

  testWidgets('发布弹窗校验文件名并走完整发布流', (tester) async {
    final (_, state, _, post) = await seed(tester);
    await tester.tap(find.widgetWithText(NoteCard, '游记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发布到博客'));
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    final filenameField =
        find.descendant(of: dialog, matching: find.byType(TextField)).at(1);
    expect(tester.widget<TextField>(filenameField).controller?.text, '游记');
    await tester.enterText(filenameField, 'a/b');
    await tester.pump();
    expect(find.text('文件名不含路径分隔符，也不带 .md 后缀'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '发布'))
            .onPressed,
        isNull);
    await tester.enterText(filenameField, 'travel');
    await tester.pump();
    expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '发布'))
            .onPressed,
        isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, '发布'));
    await tester.pumpAndSettle();

    expect(find.text('已发布到博客'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);
    expect(state.blogRecords[post.id]?.filename, 'travel');
    expect(
        utf8.decode(remoteFiles[
            'afret0/myblog/source/_posts/travel.md']!),
        contains('旅行正文'));
    await flushSnackBar(tester);

    await tester.tap(find.widgetWithText(NoteCard, '游记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('更新博客文章'), findsOneWidget);
    expect(find.text('撤回博客文章'), findsOneWidget);
  });

  testWidgets('撤回需确认并删除远端文章', (tester) async {
    final (_, state, _, post) = await seed(tester);
    await tester.runAsync(() async {
      final outcome = await state.publishBlogNote(
          post,
          BlogPostMeta(
              title: '游记',
              filename: 'travel',
              dateMs: post.createAt,
              tags: const []));
      expect(outcome.ok, isTrue, reason: outcome.error);
    });
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(NoteCard, '游记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤回博客文章'));
    await tester.pumpAndSettle();
    expect(find.text('将从博客仓库删除「游记」并触发重建。\n'
        '已上传的图片会保留，笔记本身不受影响。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '撤回'));
    await tester.pumpAndSettle();
    expect(find.text('已撤回博客文章'), findsOneWidget);
    expect(state.blogRecords.containsKey(post.id), isFalse);
    expect(remoteFiles.containsKey('afret0/myblog/source/_posts/travel.md'),
        isFalse);
    await flushSnackBar(tester);
  });

  testWidgets('未配置时点发布引导去设置页', (tester) async {
    await seed(tester, configured: false);
    await tester.tap(find.widgetWithText(NoteCard, '游记'),
        buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('发布到博客'));
    await tester.pumpAndSettle();
    expect(find.text('未配置博客仓库与令牌，先在设置 → 博客里填写'), findsOneWidget);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('设置页博客区块进入博客发布设置', (tester) async {
    tester.view.physicalSize = const Size(800, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_blog_set_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => dir.path,
    );
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    await tester.runAsync(() async {
      await db.createNotebook('工作');
      await db.setSetting(AppDb.blogRepoKey, 'afret0/myblog');
      await state.init();
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: SettingsPage(state: state),
    ));
    await tester.pumpAndSettle();
    expect(find.text('博客'), findsOneWidget);
    await tester.tap(find.text('博客发布'));
    await tester.pumpAndSettle();
    expect(find.byType(BlogSettingsPage), findsOneWidget);
    expect(find.text('源仓库（owner/repo）'), findsOneWidget);
    final repoField = tester.widget<TextField>(
        find.widgetWithText(TextField, '源仓库（owner/repo）'));
    expect(repoField.controller?.text, 'afret0/myblog');
  });
}