import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_mirror_core.dart';
import 'package:onenote/blog/blog_service.dart';
import 'package:onenote/blog/github_store.dart';

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

class FakeGithubSite {
  FakeGithubSite(this.files);

  Map<String, String> files;
  String head = 'head-1';
  bool truncated = false;
  final List<String> blobReads = [];

  http.Client client() => MockClient((request) async {
        final path = request.url.path;
        if (path == '/repos/o/o.github.io/commits/master') {
          return http.Response(head, 200);
        }
        if (path == '/repos/o/o.github.io/git/trees/$head') {
          return http.Response(
              jsonEncode({
                'truncated': truncated,
                'tree': [
                  for (final e in files.entries)
                    {
                      'path': e.key,
                      'sha': gitBlobSha(bytes(e.value)),
                      'size': e.value.length,
                      'type': 'blob',
                    },
                  {'path': 'css', 'sha': 'dir', 'type': 'tree'},
                ],
              }),
              200);
        }
        if (path.startsWith('/repos/o/o.github.io/git/blobs/')) {
          final sha = path.split('/').last;
          blobReads.add(sha);
          final content = files.entries
              .firstWhere((e) => gitBlobSha(bytes(e.value)) == sha)
              .value;
          return http.Response(
              jsonEncode(
                  {'encoding': 'base64', 'content': base64Encode(bytes(content))}),
              200);
        }
        return http.Response('unexpected ${request.method} $path', 500);
      });
}

class FakeSession implements BlogSftpSession {
  final puts = <String, String>{};
  final removes = <String>[];
  bool closed = false;
  String? failPutOn;
  String? rememberedFp;

  @override
  Future<void> put(String path, Uint8List data) async {
    if (path == failPutOn) {
      throw BlogException('磁盘已满');
    }
    puts[path] = utf8.decode(data);
  }

  @override
  Future<void> remove(String path) async {
    removes.add(path);
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

const sftpConfig = BlogConfig(
  repo: 'o/myblog',
  token: 't',
  deployRepo: 'o/o.github.io',
  sftpHost: 'h',
  sftpUser: 'u',
  sftpPass: 'p',
  sftpDir: '/var/www',
);

Future<BlogMirrorOutcome> mirror(
  FakeGithubSite site,
  FakeSession session, {
  BlogMirrorState? lastState,
  BlogConfig config = sftpConfig,
  GithubStore? sourceStore,
  String? waitForSourceSha,
  Future<void> Function(Duration)? sleep,
  int Function()? clock,
  bool Function()? isCancelled,
}) =>
    runBlogMirror(
      config: config,
      siteStore: GithubStore(
          repo: 'o/o.github.io', token: 't', client: site.client()),
      connect: (cfg, known, remember) async {
        remember('fp-1');
        return session;
      },
      sourceStore: sourceStore,
      waitForSourceSha: waitForSourceSha,
      lastState: lastState,
      sleep: sleep,
      clock: clock,
      isCancelled: isCancelled,
      pollInterval: const Duration(seconds: 10),
    );

void main() {
  test('gitBlobSha matches git hash-object', () {
    expect(gitBlobSha(bytes('hello')),
        'b6fc4c620b67d95f953a5c1c1230aaab5db5a1b0');
    expect(gitBlobSha(bytes('')), 'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391');
  });

  group('blogTreeDiff', () {
    GithubTreeEntry entry(String path, String sha) =>
        GithubTreeEntry(path: path, sha: sha, size: 1);

    test('changed sorted by path, removed sorted, unchanged skipped', () {
      final diff = blogTreeDiff(
        [entry('b.html', '2'), entry('a.html', '1'), entry('c.html', '9')],
        {'a.html': '1', 'b.html': 'old', 'gone.html': '3', 'aaa.html': '4'},
      );
      expect(diff.changed.map((e) => e.path), ['b.html', 'c.html']);
      expect(diff.removed, ['aaa.html', 'gone.html']);
      expect(diff.isEmpty, isFalse);
    });

    test('identical tree is empty diff', () {
      final diff = blogTreeDiff([entry('a.html', '1')], {'a.html': '1'});
      expect(diff.isEmpty, isTrue);
    });
  });

  group('runBlogMirror', () {
    test('first mirror uploads every blob and stores state', () async {
      final site = FakeGithubSite({'index.html': 'home', 'css/a.css': 'body{}'});
      final session = FakeSession();
      final outcome = await mirror(site, session);
      expect(outcome.ok, isTrue);
      expect(outcome.uploaded, 2);
      expect(session.puts, {'css/a.css': 'body{}', 'index.html': 'home'});
      expect(session.closed, isTrue);
      expect(outcome.state!.headSha, 'head-1');
      expect(outcome.state!.files.keys, containsAll(['index.html', 'css/a.css']));
    });

    test('same head with recorded files transfers nothing', () async {
      final site = FakeGithubSite({'index.html': 'home'});
      final session = FakeSession();
      final last = BlogMirrorState(
        target: BlogMirrorState.targetOf(sftpConfig),
        headSha: 'head-1',
        mirroredAt: 1,
        files: {'index.html': gitBlobSha(bytes('home'))},
      );
      final outcome = await mirror(site, session, lastState: last);
      expect(outcome.ok, isTrue);
      expect(outcome.uploaded, 0);
      expect(session.puts, isEmpty);
      expect(site.blobReads, isEmpty);
    });

    test('incremental: only changed and added upload, gone removed', () async {
      final site = FakeGithubSite({
        'index.html': 'home-v2',
        'keep.html': 'same',
        'new.html': 'fresh',
      });
      final session = FakeSession();
      final last = BlogMirrorState(
        target: BlogMirrorState.targetOf(sftpConfig),
        headSha: 'head-0',
        mirroredAt: 1,
        files: {
          'index.html': gitBlobSha(bytes('home')),
          'keep.html': gitBlobSha(bytes('same')),
          'old.html': 'gone-sha',
        },
      );
      final outcome = await mirror(site, session, lastState: last);
      expect(outcome.ok, isTrue);
      expect(outcome.uploaded, 2);
      expect(outcome.removed, 1);
      expect(session.puts.keys, containsAll(['index.html', 'new.html']));
      expect(session.puts.containsKey('keep.html'), isFalse);
      expect(session.removes, ['old.html']);
      expect(outcome.state!.files.containsKey('old.html'), isFalse);
      expect(outcome.state!.headSha, 'head-1');
    });

    test('target change forces full re-upload', () async {
      final site = FakeGithubSite({'index.html': 'home'});
      final session = FakeSession();
      final last = BlogMirrorState(
        target: 'other-target',
        headSha: 'head-1',
        mirroredAt: 1,
        files: {'index.html': gitBlobSha(bytes('home'))},
      );
      final outcome = await mirror(site, session, lastState: last);
      expect(outcome.uploaded, 1);
    });

    test('partial failure keeps uploaded files and old head', () async {
      final site =
          FakeGithubSite({'a.html': 'first', 'b.html': 'second'});
      final session = FakeSession()..failPutOn = 'b.html';
      final outcome = await mirror(site, session);
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('磁盘已满'));
      expect(outcome.uploaded, 1);
      expect(outcome.state!.files.keys, ['a.html']);
      expect(outcome.state!.headSha, '');
      expect(session.closed, isTrue);

      final retrySite =
          FakeGithubSite({'a.html': 'first', 'b.html': 'second'});
      final retry = FakeSession();
      final second =
          await mirror(retrySite, retry, lastState: outcome.state);
      expect(second.ok, isTrue);
      expect(retry.puts.keys, ['b.html']);
    });

    test('truncated tree refuses mirror', () async {
      final site = FakeGithubSite({'index.html': 'home'})..truncated = true;
      final outcome = await mirror(site, FakeSession());
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('截断'));
    });

    test('unconfigured sftp short-circuits', () async {
      final outcome = await mirror(
          FakeGithubSite({}), FakeSession(), config: const BlogConfig());
      expect(outcome.ran, isFalse);
    });

    test('cancel mid upload keeps progress and old head', () async {
      final site = FakeGithubSite({'a.html': '1', 'b.html': '2'});
      final session = FakeSession();
      var cancelled = false;
      final outcome = await mirror(site, session, isCancelled: () {
        if (session.puts.isNotEmpty) {
          cancelled = true;
        }
        return cancelled;
      });
      expect(outcome.ok, isFalse);
      expect(outcome.error, '已取消');
      expect(outcome.uploaded, 1);
      expect(outcome.state!.headSha, '');
    });
  });

  group('wait for cloud build', () {
    GithubStore sourceWith(List<List<Map<String, dynamic>>> polls) {
      var i = 0;
      return GithubStore(
        repo: 'o/myblog',
        token: 't',
        client: MockClient((request) async {
          expect(request.url.path, '/repos/o/myblog/actions/runs');
          expect(request.url.queryParameters['head_sha'], 'src-1');
          final runs = polls[i < polls.length ? i : polls.length - 1];
          i++;
          return http.Response(jsonEncode({'workflow_runs': runs}), 200);
        }),
      );
    }

    Map<String, dynamic> run(String status, String conclusion) =>
        {'id': 1, 'status': status, 'conclusion': conclusion};

    test('polls until success then mirrors', () async {
      final site = FakeGithubSite({'index.html': 'home'});
      final session = FakeSession();
      var now = 0;
      final outcome = await mirror(
        site,
        session,
        sourceStore: sourceWith([
          [run('in_progress', '')],
          [run('completed', 'success')],
        ]),
        waitForSourceSha: 'src-1',
        clock: () => now,
        sleep: (d) async {
          now += d.inMilliseconds;
        },
      );
      expect(outcome.ok, isTrue);
      expect(outcome.uploaded, 1);
      expect(now, 10000);
    });

    test('failed build reports error without mirroring', () async {
      final site = FakeGithubSite({'index.html': 'home'});
      final session = FakeSession();
      final outcome = await mirror(
        site,
        session,
        sourceStore: sourceWith([
          [run('completed', 'failure')],
        ]),
        waitForSourceSha: 'src-1',
        clock: () => 0,
        sleep: (d) async {},
      );
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('failure'));
      expect(session.puts, isEmpty);
    });

    test('budget exhausted reports timeout', () async {
      final site = FakeGithubSite({'index.html': 'home'});
      var now = 0;
      final outcome = await mirror(
        site,
        FakeSession(),
        sourceStore: sourceWith([
          [run('in_progress', '')],
        ]),
        waitForSourceSha: 'src-1',
        clock: () => now,
        sleep: (d) async {
          now += d.inMilliseconds;
        },
      );
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('超时'));
      expect(now, greaterThanOrEqualTo(const Duration(minutes: 8).inMilliseconds));
    });
  });

  group('mirror state codec', () {
    test('roundtrip and target key', () {
      final state = BlogMirrorState(
        target: BlogMirrorState.targetOf(sftpConfig),
        headSha: 'h',
        mirroredAt: 42,
        files: {'a.html': 's'},
      );
      final decoded = BlogMirrorState.decode(state.encode())!;
      expect(decoded.target, state.target);
      expect(decoded.headSha, 'h');
      expect(decoded.files, {'a.html': 's'});
      expect(BlogMirrorState.decode(null), isNull);
      expect(BlogMirrorState.decode('{bad'), isNull);
      expect(BlogMirrorState.targetOf(sftpConfig),
          'h:22|/var/www|o/o.github.io|master');
    });
  });
}