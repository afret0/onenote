import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/update/update_checker.dart';
import 'package:onenote/update/update_download.dart';
import 'package:onenote/update/update_mirror.dart';

const release = UpdateRelease(
  version: '9.9.9',
  pageUrl: 'https://example.com/release',
  assets: [
    UpdateAsset(name: 'onenote_9.9.9.dmg', url: 'https://x/dmg', size: 100),
  ],
);

const release2 = UpdateRelease(
  version: '9.9.10',
  pageUrl: 'https://example.com/release2',
  assets: [
    UpdateAsset(name: 'onenote_9.9.10.dmg', url: 'https://x/dmg2', size: 200),
  ],
);

void main() {
  test('ensureStarted 去重, 完成后 waitReady 直接给路径', () async {
    var calls = 0;
    final gate = Completer<String>();
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => null,
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) {
        calls++;
        return gate.future;
      },
    );
    m.ensureStarted(release);
    m.ensureStarted(release);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    expect(m.downloading, isTrue);
    gate.complete('/tmp/a.dmg');
    expect(await m.waitReady(), '/tmp/a.dmg');
    expect(m.ready, isTrue);
    m.ensureStarted(release);
    expect(calls, 1);
  });

  test('进度回调更新 received/total 并通知', () async {
    final gate = Completer<String>();
    var notified = 0;
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => null,
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) {
        onProgress(40, 100);
        return gate.future;
      },
    );
    m.addListener(() => notified++);
    m.ensureStarted(release);
    await Future<void>.delayed(Duration.zero);
    expect(m.received, 40);
    expect(m.total, 100);
    gate.complete('/tmp/a.dmg');
    await m.waitReady();
    expect(notified, greaterThan(0));
  });

  test('已下载完成的同大小文件直接复用不发请求', () async {
    var calls = 0;
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => '/tmp/cached.dmg',
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) {
        calls++;
        return Future.value('/tmp/new.dmg');
      },
    );
    m.ensureStarted(release);
    expect(await m.waitReady(), '/tmp/cached.dmg');
    expect(calls, 0);
  });

  test('失败后 restart 重下, 新版本替换旧任务', () async {
    var calls = 0;
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => null,
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) {
        calls++;
        if (calls == 1) return Future.error(const FormatException('net down'));
        return Future.value('/tmp/$name');
      },
    );
    m.ensureStarted(release);
    await expectLater(m.waitReady(), throwsA(isA<FormatException>()));
    m.restart();
    expect(await m.waitReady(), '/tmp/onenote_9.9.9.dmg');
    m.ensureStarted(release2);
    expect(await m.waitReady(), '/tmp/onenote_9.9.10.dmg');
    expect(m.version, '9.9.10');
  });

  test('cancel 中断在途下载并清空任务', () async {
    final gate = Completer<String>();
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => null,
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) {
        return gate.future.then((p) {
          if (isCancelled()) throw const FormatException('cancelled');
          return p;
        });
      },
    );
    m.ensureStarted(release);
    m.cancel();
    expect(m.version, isNull);
    expect(m.downloading, isFalse);
    gate.complete('/tmp/a.dmg');
    await expectLater(m.waitReady(), throwsA(isA<StateError>()));
    expect(m.readyPath, isNull);
  });

  test('cancel 删除已下载完成的更新包', () async {
    final deleted = <String>[];
    final m = SilentUpdateDownload(
      installSupported: true,
      existingCheck: (n, s) async => '/tmp/cached.dmg',
      mirrorResolve: (version, a) async => null,
      deletePackage: (n) async => deleted.add(n),
      downloader: (url, name, {required onProgress, required isCancelled}) =>
          Future.value('/tmp/new.dmg'),
    );
    m.ensureStarted(release);
    await m.waitReady();
    m.cancel();
    await Future<void>.delayed(Duration.zero);
    expect(deleted, ['onenote_9.9.9.dmg']);
    expect(m.readyPath, isNull);
  });

  test('不支持应用内安装的平台不建任务', () {
    final m = SilentUpdateDownload(
      installSupported: false,
      existingCheck: (n, s) async => null,
      mirrorResolve: (version, a) async => null,
      downloader: (url, name, {required onProgress, required isCancelled}) =>
          Future.value('x'),
    );
    m.ensureStarted(release);
    expect(m.version, isNull);
  });
  group('WebDAV 镜像', () {
    const asset = UpdateAsset(
        name: 'onenote_9.9.9.dmg', url: 'https://github/x.dmg', size: 100);

    test('sha256 副文件自证不依赖 release; 无副文件回落大小比对; 404 回落', () async {
      var sidecarStatus = 200;
      var sidecarBody = 'a' * 64;
      var fileStatus = 200;
      var len = '100';
      final client = MockClient((req) async {
        if (req.method == 'GET' && req.url.path.endsWith('.sha256')) {
          return http.Response(
              sidecarStatus == 200 ? sidecarBody : '', sidecarStatus);
        }
        expect(req.method, 'HEAD');
        expect(req.url.path, '/9.9.9/onenote_9.9.9.dmg');
        return http.Response('', fileStatus,
            headers: fileStatus == 200 ? {'content-length': len} : {});
      });
      UpdateMirror.baseUrl = 'http://mirror.test';
      addTearDown(() => UpdateMirror.baseUrl = updateMirrorBase);
      const url = 'http://mirror.test/9.9.9/onenote_9.9.9.dmg';

      len = '999';
      expect(await UpdateMirror.resolve('9.9.9', asset, client: client), url);

      sidecarStatus = 404;
      len = '100';
      expect(await UpdateMirror.resolve('9.9.9', asset, client: client), url);
      len = '99';
      expect(
          await UpdateMirror.resolve('9.9.9', asset, client: client), isNull);

      sidecarStatus = 200;
      sidecarBody = 'not-a-sha';
      len = '100';
      expect(await UpdateMirror.resolve('9.9.9', asset, client: client), url);

      fileStatus = 404;
      expect(
          await UpdateMirror.resolve('9.9.9', asset, client: client), isNull);
    });

    test('镜像命中时静默下载走镜像地址', () async {
      final urls = <String>[];
      final m = SilentUpdateDownload(
        installSupported: true,
        existingCheck: (n, s) async => null,
        mirrorResolve: (version, a) async => 'http://mirror/$version/${a.name}',
        downloader: (url, name, {required onProgress, required isCancelled}) {
          urls.add(url);
          onProgress(100, 100);
          return Future.value('/tmp/$name');
        },
      );
      m.ensureStarted(release);
      expect(await m.waitReady(), '/tmp/onenote_9.9.9.dmg');
      expect(urls, ['http://mirror/9.9.9/onenote_9.9.9.dmg']);
    });

    test('镜像下载失败自动回落 GitHub 直连', () async {
      final urls = <String>[];
      final m = SilentUpdateDownload(
        installSupported: true,
        existingCheck: (n, s) async => null,
        mirrorResolve: (version, a) async => 'http://mirror/$version/${a.name}',
        downloader: (url, name, {required onProgress, required isCancelled}) {
          urls.add(url);
          if (url.startsWith('http://mirror/')) {
            onProgress(40, 100);
            throw const HttpException('镜像断流');
          }
          onProgress(100, 100);
          return Future.value('/tmp/$name');
        },
      );
      m.ensureStarted(release);
      expect(await m.waitReady(), '/tmp/onenote_9.9.9.dmg');
      expect(urls, ['http://mirror/9.9.9/onenote_9.9.9.dmg', release.assets.first.url]);
      expect(m.error, isNull);
    });

    test('GitHub 直连也失败时错误 surfaced, 不无限重试', () async {
      var calls = 0;
      final m = SilentUpdateDownload(
        installSupported: true,
        existingCheck: (n, s) async => null,
        mirrorResolve: (version, a) async => 'http://mirror/$version/${a.name}',
        downloader: (url, name, {required onProgress, required isCancelled}) {
          calls++;
          throw const HttpException('都断了');
        },
      );
      m.ensureStarted(release);
      await expectLater(m.waitReady(), throwsA(isA<HttpException>()));
      expect(calls, 2);
      expect(m.error, isA<HttpException>());
    });

    group('版本检查', () {
      Map<String, dynamic> dirEntry(String type, String name, int size) =>
          {'path_type': type, 'name': name, 'size': size};

      MockClient mirrorClient({
        required List<Map<String, dynamic>> rootPaths,
        required Map<String, List<Map<String, dynamic>>> dirs,
        Map<String, dynamic>? githubLatest,
        int rootStatus = 200,
        List<String>? seen,
      }) {
        return MockClient((req) async {
          seen?.add(req.url.toString());
          if (req.url.host == 'api.github.com') {
            if (githubLatest == null) return http.Response('', 404);
            return http.Response.bytes(
                utf8.encode(jsonEncode(githubLatest)), 200);
          }
          final path = req.url.path;
          if (path == '/updates/onenote/' || path == '/updates/onenote') {
            if (rootStatus != 200) return http.Response('', rootStatus);
            return http.Response.bytes(
                utf8.encode(jsonEncode({'paths': rootPaths})), 200);
          }
          final ver = path.split('/').where((s) => s.isNotEmpty).last;
          final entries = dirs[ver];
          if (entries == null) return http.Response('', 404);
          return http.Response.bytes(
              utf8.encode(jsonEncode({'paths': entries})), 200);
        });
      }

      test('镜像最大版本目录+副文件齐全才成资产, URL 仍指 GitHub', () async {
        final seen = <String>[];
        final client = mirrorClient(
          seen: seen,
          rootPaths: [
            dirEntry('Dir', '1.0.9', 8),
            dirEntry('Dir', '1.0.80', 8),
            dirEntry('Dir', 'garbage', 8),
            dirEntry('File', 'notes.txt', 3),
          ],
          dirs: {
            '1.0.80': [
              dirEntry('File', 'onenote_1.0.80.apk', 100),
              dirEntry('File', 'onenote_1.0.80.apk.sha256', 65),
              dirEntry('File', 'onenote_1.0.80.dmg', 200),
              dirEntry('File', 'onenote_1.0.80.dmg.sha256', 65),
              dirEntry('File', 'onenote_1.0.80_web.zip', 300),
              dirEntry('File', 'onenote_1.0.80_windows.zip', 0),
              dirEntry('File', 'onenote_1.0.80_windows.zip.sha256', 65),
            ],
          },
        );
        final mirrorRelease = await fetchLatestRelease(
            client: client, platform: 'android');
        expect(mirrorRelease, isNotNull);
        expect(mirrorRelease!.version, '1.0.80');
        expect(mirrorRelease.assets.map((a) => a.name),
            ['onenote_1.0.80.apk', 'onenote_1.0.80.dmg']);
        expect(mirrorRelease.assetFor('android')!.url,
            '$updateRepoDownloadBase/v1.0.80/onenote_1.0.80.apk');
        expect(mirrorRelease.assetFor('android')!.size, 100);
        expect(seen.where((u) => u.contains('api.github.com')), isEmpty);
      });

      test('镜像缺当前平台完整包回落 GitHub', () async {
        final seen = <String>[];
        final client = mirrorClient(
          seen: seen,
          rootPaths: [dirEntry('Dir', '1.0.80', 8)],
          dirs: {
            '1.0.80': [
              dirEntry('File', 'onenote_1.0.80.apk', 100),
              dirEntry('File', 'onenote_1.0.80.apk.sha256', 65),
            ],
          },
          githubLatest: {
            'tag_name': 'v1.0.79',
            'assets': [
              {
                'name': 'onenote_1.0.79.dmg',
                'browser_download_url': 'https://github/x.dmg',
                'size': 5,
              }
            ],
          },
        );
        final mirrorRelease = await fetchLatestRelease(
            client: client, platform: 'macos');
        expect(mirrorRelease!.version, '1.0.79');
        expect(seen.last, contains('api.github.com'));
      });

      test('镜像列举失败回落 GitHub', () async {
        final client = mirrorClient(
          rootStatus: 500,
          rootPaths: const [],
          dirs: const {},
          githubLatest: {
            'tag_name': 'v1.0.79',
            'assets': [
              {
                'name': 'onenote_1.0.79.dmg',
                'browser_download_url': 'https://github/x.dmg',
                'size': 5,
              }
            ],
          },
        );
        final mirrorRelease = await fetchLatestRelease(
            client: client, platform: 'macos');
        expect(mirrorRelease!.version, '1.0.79');
      });

      test('镜像无副文件不算完整包, 全缺回落 GitHub', () async {
        final client = mirrorClient(
          rootPaths: [dirEntry('Dir', '1.0.80', 8)],
          dirs: {
            '1.0.80': [dirEntry('File', 'onenote_1.0.80.apk', 100)],
          },
          githubLatest: {'tag_name': 'v1.0.79', 'assets': []},
        );
        final mirrorRelease = await fetchLatestRelease(
            client: client, platform: 'android');
        expect(mirrorRelease!.version, '1.0.79');
      });
    });
  });
}
