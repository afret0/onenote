import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_mirror_core.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/state/app_state.dart';

import 'fake_github.dart';
import 'fluid_fixture.dart';

Uint8List utf8Bytes(String s) => Uint8List.fromList(utf8.encode(s));

class RecordingSession implements BlogSftpSession {
  final puts = <String, Uint8List>{};

  @override
  Future<void> put(String path, Uint8List bytes) async {
    puts[path] = bytes;
  }

  @override
  Future<void> remove(String path) async {}

  @override
  Future<void> close() async {}
}

class FailingSession implements BlogSftpSession {
  @override
  Future<void> put(String path, Uint8List bytes) async =>
      throw Exception('disk full');

  @override
  Future<void> remove(String path) async {}

  @override
  Future<void> close() async {}
}

Future<void> waitFor(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  late FakeGithub github;
  late BlogSftpSession session;
  late AttachmentStore store;
  late Map<String, Uint8List> fixture;
  var now = 1700000000000;

  setUpAll(() async {
    fixture = await loadFluidFixture();
  });

  setUp(() async {
    now = 1700000000000;
    useFluidFixture(fixture);
    supportDir = Directory.systemTemp.createTempSync('onenote_blog_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    db = AppDb(NativeDatabase.memory(), clock: () => now);
    github = FakeGithub();
    session = RecordingSession();
    store = AttachmentStore.forTest(
        Directory('${supportDir.path}/attachments')..createSync());
    state = AppState(
      db,
      blogHttpClient: github.client(),
      blogSftpConnect: (config, known, remember) async => session,
    );
    await state.init();
    await state.blog.saveGlobalConfig(const BlogConfig(
      deployRepo: 'afret0/afret0.github.io',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
    ));
  });

  tearDown(() async {
    fluidAssetLoaderOverride = null;
    state.dispose();
    await db.close();
    supportDir.deleteSync(recursive: true);
  });

  BlogPostMeta meta(String filename, {String? title, String page = 'post'}) =>
      BlogPostMeta(
        title: title ?? filename,
        filename: filename,
        dateMs: DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch,
        tags: const ['dart'],
        page: page,
      );

  Map<String, Uint8List> siteFiles() =>
      github.files['afret0/afret0.github.io'] ?? {};

  test('首发全量建站推送到部署仓, 空仓走 bootstrap', () async {
    final nb = await db.createNotebook('博客本');
    await state.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    expect(state.isBlogNotebook(nb.id), isTrue);
    now += 1000;
    final note = await db.createNote(nb.id, title: '你好', content: '正文内容');
    final outcome =
        await state.publishBlogNote(note, meta('hello', title: '你好'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.path, '2026/12/07/hello/index.html');
    expect(outcome.commitSha, isNotNull);
    expect(outcome.permalink, 'https://blog.afreto.top/2026/12/07/hello/');
    final files = siteFiles();
    expect(files.keys,
        containsAll(['index.html', '2026/12/07/hello/index.html',
          'archives/index.html', 'tags/index.html', 'local-search.xml',
          '404.html', 'css/main.css', 'js/boot.js']));
    expect(utf8.decode(files['2026/12/07/hello/index.html']!),
        contains('正文内容'));
    expect(utf8.decode(files['index.html']!), contains('你好'));
    expect(state.blogRecords[note.id]?.filename, 'hello');
    expect(github.requests,
        contains('POST afret0/afret0.github.io/git/refs'));
  });

  test('publishablePostCount 计已发布文章, 排除关于页与无记录', () async {
    expect(await state.blog.publishablePostCount(), 0);
    final nb = await db.createNotebook('博客本');
    await state.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    now += 1000;
    final a = await db.createNote(nb.id, title: '甲', content: 'a');
    await state.publishBlogNote(a, meta('jia', title: '甲'));
    now += 1000;
    final b = await db.createNote(nb.id, title: '乙', content: 'b');
    await state.publishBlogNote(b, meta('yi', title: '乙'));
    expect(await state.blog.publishablePostCount(), 2);
    now += 1000;
    final about = await db.createNote(nb.id, title: '关于', content: 'about');
    await state.publishBlogNote(about, meta('about', title: '关于', page: 'about'));
    expect(await state.blog.publishablePostCount(), 2);
  });

  test('额外 front matter 保留, hideInList 不进首页但进归档', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: '隐藏文', content: 'body');
    final first = await state.publishBlogNote(
        note,
        BlogPostMeta(
          title: '隐藏文',
          filename: 'hidden',
          dateMs: DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch,
          tags: const ['dart'],
          extraFront: const ['hideInList: true', 'isTop: true'],
        ));
    expect(first.ok, isTrue, reason: first.error);
    expect((await state.blog.recordOf(note.id))?.extraFront,
        ['hideInList: true', 'isTop: true']);
    final homeMain =
        utf8.decode(siteFiles()['index.html']!).split('<aside id="l_side"').first;
    expect(homeMain, isNot(contains('隐藏文')));
    expect(utf8.decode(siteFiles()['archives/index.html']!),
        contains('隐藏文'));
    now += 1000;
    await db.saveNote(note.id, '隐藏文', 'changed');
    final fresh = (await state.blog.recordOf(note.id))!;
    final again = await state.publishBlogNote(
        await db.getNote(note.id),
        BlogPostMeta(
          title: fresh.title,
          filename: fresh.filename,
          dateMs: fresh.dateMs,
          tags: fresh.tags,
          extraFront: fresh.extraFront,
        ));
    expect(again.ok, isTrue, reason: again.error);
    expect(
        utf8.decode(siteFiles()['2026/12/07/hidden/index.html']!),
        contains('changed'));
    expect((await state.blog.recordOf(note.id))?.extraFront,
        ['hideInList: true', 'isTop: true']);
  });

  test('内容未变再发布零提交, 改了才推', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'same');
    final first = await state.publishBlogNote(note, meta('same'));
    expect(first.commitSha, isNotNull);
    github.requests.clear();
    final again = await state.publishBlogNote(note, meta('same'));
    expect(again.ok, isTrue, reason: again.error);
    expect(again.commitSha, isNull);
    expect(
        github.requests.where((r) =>
            r.contains('git/blobs') || r.contains('git/commits')),
        isEmpty);

    now += 1000;
    await db.saveNote(note.id, 't', 'changed');
    final updated =
        await state.publishBlogNote(await db.getNote(note.id), meta('same'));
    expect(updated.commitSha, isNotNull);
    expect(utf8.decode(siteFiles()['2026/12/07/same/index.html']!),
        contains('changed'));
  });

  test('改文件名旧目录删除新目录生成', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    await state.publishBlogNote(note, meta('old-name'));
    final outcome = await state.publishBlogNote(note, meta('new-name'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.path, '2026/12/07/new-name/index.html');
    expect(siteFiles().containsKey('2026/12/07/old-name/index.html'), isFalse);
    expect(siteFiles().containsKey('2026/12/07/new-name/index.html'), isTrue);
    expect(state.blogRecords[note.id]?.filename, 'new-name');
  });

  test('附件带拖宽导出 img 并上传, 未变跳过', () async {
    final nb = await db.createNotebook('博客本');
    final png = Uint8List.fromList(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3]);
    final sha = await store.save(png, '照片.png');
    await db.setSetting('${AppDb.assetWidthPrefix}$sha', '420');
    now += 1000;
    final note = await db.createNote(nb.id,
        title: 't', content: '![照片](onenote-asset://$sha)');
    final outcome = await state.publishBlogNote(note, meta('pic'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(siteFiles()['img/$sha.png'], png);
    expect(utf8.decode(siteFiles()['2026/12/07/pic/index.html']!),
        contains('<img src="/img/$sha.png" alt="照片" width="420">'));

    github.requests.clear();
    final again = await state.publishBlogNote(note, meta('pic'));
    expect(again.commitSha, isNull);
    expect(github.requests.where((r) => r.contains('git/blobs')), isEmpty);
  });

  test('本地缺失附件拒绝发布', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id,
        title: 't', content: '![x](onenote-asset://${'f' * 64})');
    final outcome = await state.publishBlogNote(note, meta('missing'));
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('本地缺失'));
    expect(github.requests.where((r) => r.contains('git/commits')), isEmpty);
  });

  test('密文无密钥拒绝发布', () async {
    final nb = await db.createNotebook('私密本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'secret');
    await state.setNotebookPassword(nb.id, 'pass');
    await state.lockApp();
    state.vault.forget('notebook:${nb.id}');
    final stored = await db.getNote(note.id);
    final outcome = await state.publishBlogNote(stored, meta('secret'));
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('加密'));
    expect(github.requests.where((r) => r.contains('git/commits')), isEmpty);
  });

  test('它篇已发布笔记密文无密钥时整轮报错点名', () async {
    final locked = await db.createNotebook('私密本');
    final open = await db.createNotebook('公开本');
    now += 1000;
    final a = await db.createNote(locked.id, title: '秘密文', content: 'a');
    final b = await db.createNote(open.id, title: '公开文', content: 'b');
    final first =
        await state.publishBlogNote(a, meta('secret-post', title: '秘密文'));
    expect(first.ok, isTrue, reason: first.error);
    await state.setNotebookPassword(locked.id, 'pass');
    await state.lockApp();
    state.vault.forget('notebook:${locked.id}');
    final outcome = await state.publishBlogNote(b, meta('open-post'));
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('《秘密文》'));
    expect(outcome.error, contains('加密'));
  });

  test('撤回重建站点删除文章目录并清记录', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    await state.publishBlogNote(note, meta('bye'));
    final error = await state.unpublishBlogNote(note.id);
    expect(error, isNull);
    expect(siteFiles().containsKey('2026/12/07/bye/index.html'), isFalse);
    expect(utf8.decode(siteFiles()['index.html']!), isNot(contains('bye')));
    expect(state.blogRecords.containsKey(note.id), isFalse);
    expect(await state.blog.recordOf(note.id), isNull);
  });

  test('笔记本独立配置覆盖全局部署仓库', () async {
    final nb = await db.createNotebook('另一个博客');
    await state.blog.saveOverride(nb.id,
        const BlogOverride(enabled: true, deployRepo: 'other/blog2'));
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final outcome = await state.publishBlogNote(note, meta('ov'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(github.files['other/blog2']!['2026/12/07/ov/index.html'], isNotNull);
    expect(github.files['afret0/afret0.github.io'] ?? {}, isEmpty);
  });

  test('关于页发布到 about 不进首页, 同站点第二篇拒绝', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final about = await db.createNote(nb.id, title: '关于我', content: '自我介绍');
    final outcome = await state.publishBlogNote(
        about, meta('about', title: '关于我', page: 'about'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.path, 'about/index.html');
    expect(outcome.permalink, 'https://blog.afreto.top/about/');
    expect(utf8.decode(siteFiles()['about/index.html']!), contains('自我介绍'));
    expect(utf8.decode(siteFiles()['index.html']!), isNot(contains('关于我')));
    expect(state.blogRecords[about.id]?.page, 'about');

    now += 1000;
    final second = await db.createNote(nb.id, title: '另一个关于', content: 'x');
    final blocked = await state.publishBlogNote(
        second, meta('about2', title: '另一个关于', page: 'about'));
    expect(blocked.ok, isFalse);
    expect(blocked.error, contains('关于页'));
  });

  test('发布成功后自动镜像到服务器, 本地字节免下载', () async {
    await state.blog.saveGlobalConfig(const BlogConfig(
      deployRepo: 'afret0/afret0.github.io',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'h',
      sftpUser: 'u',
      sftpPass: 'p',
      sftpDir: '/var/www',
    ));
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final outcome = await state.publishBlogNote(note, meta('auto'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      if ((session as RecordingSession).puts.containsKey('index.html') &&
          !state.blog.mirroring) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(state.blog.mirroring, isFalse);
    expect((session as RecordingSession).puts['index.html'],
        siteFiles()['index.html']);
    expect(
        github.requests.where((r) =>
            r.startsWith('GET') && r.contains('git/blobs')),
        isEmpty);
    final stateRaw = await db.getSetting(
        '${AppDb.blogMirrorStatePrefix}h:22|/var/www|afret0/afret0.github.io|master');
    expect(BlogMirrorState.decode(stateRaw)?.headSha,
        github.heads['afret0/afret0.github.io']!['master']);
  });

  test('重建全站清理远端漂移文件, 保留 CNAME 等', () async {
    github.seed('afret0/afret0.github.io', {
      'CNAME': utf8Bytes('blog.afreto.top'),
      'LICENSE': utf8Bytes('MIT'),
      'stray.html': utf8Bytes('old'),
      'xml/feed.xml': utf8Bytes('<feed/>'),
    });
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final first = await state.publishBlogNote(note, meta('keep'));
    expect(first.ok, isTrue, reason: first.error);
    expect(siteFiles().containsKey('stray.html'), isFalse);
    expect(siteFiles()['CNAME'], utf8Bytes('blog.afreto.top'));
    expect(siteFiles()['xml/feed.xml'], isNotNull);

    github.drift('afret0/afret0.github.io', 'stray2.html', utf8Bytes('x'));
    final rebuilt = await state.blog.rebuildNow();
    expect(rebuilt.ok, isTrue, reason: rebuilt.error);
    expect(rebuilt.commitSha, isNotNull);
    expect(siteFiles().containsKey('stray2.html'), isFalse);
    final again = await state.blog.rebuildNow();
    expect(again.ok, isTrue);
    expect(again.commitSha, isNull);
  });

  test('setNotebookType 同值不 bump, 上锁拦截', () async {
    final nb = await db.createNotebook('本');
    final before = (await db.listNotebooks()).first.updateAt;
    await state.setNotebookType(nb.id, AppDb.notebookTypeNormal);
    expect((await db.listNotebooks()).first.updateAt, before);
    now += 1000;
    await state.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    final changed = (await db.listNotebooks()).first;
    expect(changed.type, AppDb.notebookTypeBlog);
    expect(changed.updateAt, greaterThan(before));

    await state.setNotebookPassword(nb.id, 'pass');
    await state.lockApp();
    now += 1000;
    await state.setNotebookType(nb.id, AppDb.notebookTypeNormal);
    expect((await db.listNotebooks()).first.type, AppDb.notebookTypeBlog);
  });

  test('上次发布结果落库, 新 AppState 启动恢复', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: '你好', content: '正文');
    final outcome =
        await state.publishBlogNote(note, meta('hello', title: '你好'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    final result = state.blog.lastResult!;
    expect(result.kind, BlogLastResult.kindPublish);
    expect(result.ok, isTrue);
    expect(result.title, '你好');
    expect(result.link, 'https://blog.afreto.top/2026/12/07/hello/');
    expect(result.notice, contains('已发布到博客'));
    expect(result.mirrorOk, isNull);
    expect(result.notice, isNot(contains('镜像')));
    final raw = await db.getSetting(AppDb.blogLastResultKey);
    expect(BlogLastResult.decode(raw)?.encode(), result.encode());
    final revived = AppState(db, blogHttpClient: github.client());
    await revived.init();
    expect(revived.blog.lastResult?.encode(), result.encode());
    revived.dispose();
  });

  test('推后镜像失败记部分成功, 手动镜像记镜像结果', () async {
    await state.blog.saveGlobalConfig(const BlogConfig(
      deployRepo: 'afret0/afret0.github.io',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'example.com',
      sftpUser: 'u',
      sftpPass: 'p',
      sftpDir: '/var/www/blog',
    ));
    final notices = <BlogLastResult>[];
    state.blog.onResult = notices.add;
    session = FailingSession();
    final rebuilt = await state.blog.rebuildNow();
    expect(rebuilt.ok, isTrue, reason: rebuilt.error);
    expect(state.blog.lastResult!.mirrorPending, isTrue);
    expect(notices, isEmpty);
    await waitFor(() => state.blog.lastResult?.mirrorOk != null);
    final partial = state.blog.lastResult!;
    expect(partial.ok, isTrue);
    expect(partial.mirrorOk, isFalse);
    expect(partial.statusLabel, '部分成功');
    expect(partial.notice, contains('镜像失败'));
    expect(notices.last.notice, contains('镜像失败'));
    expect(
        BlogLastResult.decode(await db.getSetting(AppDb.blogLastResultKey))
            ?.mirrorOk,
        isFalse);

    session = RecordingSession();
    final mirrored = await state.mirrorBlogNow();
    expect(mirrored.ok, isTrue, reason: mirrored.error);
    final manual = state.blog.lastResult!;
    expect(manual.kind, BlogLastResult.kindMirror);
    expect(manual.ok, isTrue);
    expect(manual.notice, contains('镜像完成'));
  });

  test('自动镜像成功把上次结果补成含镜像完成', () async {
    await state.blog.saveGlobalConfig(const BlogConfig(
      deployRepo: 'afret0/afret0.github.io',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'example.com',
      sftpUser: 'u',
      sftpPass: 'p',
      sftpDir: '/var/www/blog',
    ));
    final recording = RecordingSession();
    session = recording;
    final rebuilt = await state.blog.rebuildNow();
    expect(rebuilt.ok, isTrue, reason: rebuilt.error);
    await waitFor(() => state.blog.lastResult?.mirrorOk != null);
    final result = state.blog.lastResult!;
    expect(result.mirrorOk, isTrue);
    expect(result.statusLabel, '成功');
    expect(result.notice, contains('镜像完成'));
    expect(recording.puts, isNotEmpty);
  });

  test('忙时拒绝只提示不覆盖上次结果', () async {
    final first = await state.blog.rebuildNow();
    expect(first.ok, isTrue, reason: first.error);
    final before = state.blog.lastResult!;
    final notices = <BlogLastResult>[];
    state.blog.onResult = notices.add;
    final inflight = state.blog.rebuildNow();
    final rejected = await state.blog.rebuildNow();
    expect(rejected.ok, isFalse);
    expect(state.blog.lastResult?.id, before.id);
    expect(notices.single.ok, isFalse);
    expect(notices.single.notice, contains('已有发布或重建任务进行中'));
    await inflight;
  });
}