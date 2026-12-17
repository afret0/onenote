import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_mirror_core.dart';
import 'package:onenote/blog/blog_service.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/state/app_state.dart';

Uint8List utf8Bytes(String s) => Uint8List.fromList(utf8.encode(s));

class FakeGithub {
  final files = <String, Map<String, Uint8List>>{};
  final requests = <String>[];
  String siteHead = 'site-1';
  List<Map<String, dynamic>> runs = [];

  http.Client client() => MockClient((request) async {
        final segments = request.url.pathSegments;
        final repo = '${segments[1]}/${segments[2]}';
        final rest = segments.sublist(3);
        final key = rest.join('/');
        requests.add('${request.method} $repo/$key');
        final store = files.putIfAbsent(repo, () => {});
        if (rest.first == 'contents') {
          final path = rest.sublist(1).join('/');
          if (request.method == 'GET') {
            final bytes = store[path];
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
            store[path] =
                Uint8List.fromList(base64Decode(body['content'] as String));
            return http.Response(
                jsonEncode({
                  'commit': {'sha': 'commit-${requests.length}'}
                }),
                200);
          }
          if (request.method == 'DELETE') {
            store.remove(path);
            return http.Response('{}', 200);
          }
        }
        if (rest.first == 'actions' && rest[1] == 'runs') {
          return http.Response(jsonEncode({'workflow_runs': runs}), 200);
        }
        if (rest.first == 'commits') {
          return http.Response(siteHead, 200);
        }
        if (rest.first == 'git' && rest[1] == 'trees') {
          return http.Response(
              jsonEncode({
                'tree': [
                  for (final e in store.entries)
                    {
                      'path': e.key,
                      'sha': gitBlobSha(e.value),
                      'size': e.value.length,
                      'type': 'blob',
                    },
                ],
              }),
              200);
        }
        if (rest.first == 'git' && rest[1] == 'blobs') {
          final sha = rest[2];
          Uint8List? bytes;
          for (final b in store.values) {
            if (gitBlobSha(b) == sha) {
              bytes = b;
              break;
            }
          }
          if (bytes == null) {
            return http.Response('{"message":"Not Found"}', 404);
          }
          return http.Response(
              jsonEncode(
                  {'encoding': 'base64', 'content': base64Encode(bytes)}),
              200);
        }
        return http.Response(
            'unexpected ${request.method} ${request.url.path}', 500);
      });
}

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

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  late FakeGithub github;
  late RecordingSession session;
  late AttachmentStore store;
  var now = 1700000000000;

  setUp(() async {
    now = 1700000000000;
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
      blogSleep: (d) async {},
    );
    await state.init();
    await state.blog.saveGlobalConfig(const BlogConfig(
      repo: 'afret0/myblog',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
    ));
  });

  tearDown(() async {
    state.dispose();
    await db.close();
    supportDir.deleteSync(recursive: true);
  });

  BlogPostMeta meta(String filename, {String? title}) => BlogPostMeta(
        title: title ?? filename,
        filename: filename,
        dateMs: DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch,
        tags: const ['dart'],
      );

  test('首发推送到 source/_posts 并记录 permalink', () async {
    final nb = await db.createNotebook('博客本');
    await state.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    expect(state.isBlogNotebook(nb.id), isTrue);
    now += 1000;
    final note = await db.createNote(nb.id, title: '你好', content: '正文内容');
    final outcome = await state.publishBlogNote(note, meta('hello', title: '你好'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(outcome.path, 'source/_posts/hello.md');
    expect(outcome.commitSha, isNotNull);
    expect(outcome.permalink,
        'https://blog.afreto.top/2026/12/07/hello/');
    final pushed =
        utf8.decode(github.files['afret0/myblog']!['source/_posts/hello.md']!);
    expect(pushed, contains('title: "你好"'));
    expect(pushed, contains('published: true'));
    expect(pushed, contains('正文内容'));
    expect(state.blogRecords[note.id]?.filename, 'hello');
    expect(github.requests.where((r) => r.startsWith('PUT')).length, 1);
  });

  test('额外 front matter 随记录保留, 更新发布不丢', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final first = await state.publishBlogNote(
        note,
        BlogPostMeta(
          title: 't',
          filename: 'keep',
          dateMs: DateTime(2026, 12, 7, 9, 30).millisecondsSinceEpoch,
          tags: const ['dart'],
          extraFront: const ['hideInList: true', 'isTop: true'],
        ));
    expect(first.ok, isTrue, reason: first.error);
    expect((await state.blog.recordOf(note.id))?.extraFront,
        ['hideInList: true', 'isTop: true']);
    now += 1000;
    await db.saveNote(note.id, 't', 'changed');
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
    final pushed = utf8
        .decode(github.files['afret0/myblog']!['source/_posts/keep.md']!);
    expect(pushed, contains('hideInList: true\nisTop: true\n---'));
    expect(pushed, contains('changed'));
  });

  test('内容未变再发布零 PUT, 改了才推', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'same');
    final first = await state.publishBlogNote(note, meta('same'));
    expect(first.commitSha, isNotNull);
    github.requests.clear();
    final again = await state.publishBlogNote(note, meta('same'));
    expect(again.ok, isTrue);
    expect(again.commitSha, isNull);
    expect(github.requests.where((r) => r.startsWith('PUT')), isEmpty);

    now += 1000;
    await db.saveNote(note.id, 't', 'changed');
    final updated =
        await state.publishBlogNote(await db.getNote(note.id), meta('same'));
    expect(updated.commitSha, isNotNull);
    expect(
        utf8.decode(
            github.files['afret0/myblog']!['source/_posts/same.md']!),
        contains('changed'));
  });

  test('改文件名删旧建新', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    await state.publishBlogNote(note, meta('old-name'));
    github.requests.clear();
    final outcome = await state.publishBlogNote(note, meta('new-name'));
    expect(outcome.ok, isTrue);
    expect(outcome.path, 'source/_posts/new-name.md');
    expect(github.requests,
        contains('DELETE afret0/myblog/contents/source/_posts/old-name.md'));
    expect(github.files['afret0/myblog']!.containsKey('source/_posts/old-name.md'),
        isFalse);
    expect(state.blogRecords[note.id]?.filename, 'new-name');
  });

  test('附件随拖宽导出 img 并上传, 未变跳过', () async {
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
    expect(github.files['afret0/myblog']!['source/img/$sha.png'], png);
    final pushed =
        utf8.decode(github.files['afret0/myblog']!['source/_posts/pic.md']!);
    expect(pushed, contains('<img src="/img/$sha.png" alt="照片" width="420">'));

    github.requests.clear();
    final again = await state.publishBlogNote(note, meta('pic'));
    expect(again.commitSha, isNull);
    expect(github.requests.where((r) => r.startsWith('PUT')), isEmpty);
  });

  test('本地缺失附件拒绝发布', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id,
        title: 't', content: '![x](onenote-asset://${'f' * 64})');
    final outcome = await state.publishBlogNote(note, meta('missing'));
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('本地缺失'));
    expect(github.requests.where((r) => r.startsWith('PUT')), isEmpty);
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
    expect(github.requests.where((r) => r.startsWith('PUT')), isEmpty);
  });

  test('撤回删除远端文章并清记录', () async {
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    await state.publishBlogNote(note, meta('bye'));
    github.requests.clear();
    final error = await state.unpublishBlogNote(note.id);
    expect(error, isNull);
    expect(github.requests,
        contains('DELETE afret0/myblog/contents/source/_posts/bye.md'));
    expect(state.blogRecords.containsKey(note.id), isFalse);
    expect(await state.blog.recordOf(note.id), isNull);
  });

  test('笔记本独立配置覆盖全局仓库', () async {
    final nb = await db.createNotebook('另一个博客');
    await state.blog.saveOverride(
        nb.id, const BlogOverride(enabled: true, repo: 'other/blog2'));
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final outcome = await state.publishBlogNote(note, meta('ov'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect(github.files['other/blog2']!['source/_posts/ov.md'], isNotNull);
    expect(github.files['afret0/myblog'] ?? {}, isEmpty);
  });

  test('initWorkflow 写入云端构建文件, 二次带 sha 更新', () async {
    final error = await state.blog.initWorkflow();
    expect(error, isNull);
    final yaml = utf8.decode(github.files['afret0/myblog']![
        '.github/workflows/onenote-blog.yml']!);
    expect(yaml, contains('afret0/afret0.github.io'));
    expect(yaml, contains('hexo generate'));
    github.requests.clear();
    final again = await state.blog.initWorkflow();
    expect(again, isNull);
    final put = github.requests
        .firstWhere((r) => r.startsWith('PUT'));
    expect(put, contains('.github/workflows/onenote-blog.yml'));
  });

  test('发布成功后自动镜像到服务器', () async {
    await state.blog.saveGlobalConfig(const BlogConfig(
      repo: 'afret0/myblog',
      token: 'tok',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'h',
      sftpUser: 'u',
      sftpPass: 'p',
      sftpDir: '/var/www',
    ));
    github.files['afret0/afret0.github.io'] = {
      'index.html': utf8Bytes('<html>home</html>'),
    };
    github.runs = [
      {'id': 1, 'status': 'completed', 'conclusion': 'success'},
    ];
    final nb = await db.createNotebook('博客本');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'body');
    final outcome = await state.publishBlogNote(note, meta('auto'));
    expect(outcome.ok, isTrue, reason: outcome.error);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (session.puts.containsKey('index.html') && !state.blog.mirroring) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(state.blog.mirroring, isFalse);
    expect(utf8.decode(session.puts['index.html']!), '<html>home</html>');
    final stateRaw = await db.getSetting(
        '${AppDb.blogMirrorStatePrefix}h:22|/var/www|afret0/afret0.github.io|master');
    expect(BlogMirrorState.decode(stateRaw)?.headSha, 'site-1');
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
}