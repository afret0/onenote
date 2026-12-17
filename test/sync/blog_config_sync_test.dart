import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/blog_config.dart';
import 'package:onenote/blog/blog_service.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/content_vault.dart';
import 'package:onenote/sync/sync_engine.dart';
import 'package:onenote/sync/sync_manifest.dart';

import 'fake_remote_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeRemoteStore remote;
  var now = 1700000000000;
  final dbs = <AppDb>[];
  final engines = <SyncEngine>[];
  final services = <BlogService>[];
  Directory? supportDir;

  Future<AppDb> newDb(String name) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    await db.setSetting(AppDb.syncDeviceNameKey, name);
    dbs.add(db);
    return db;
  }

  Future<SyncEngine> engineFor(AppDb db) async {
    final engine = SyncEngine(db, storeOverride: remote);
    await engine.init();
    engines.add(engine);
    return engine;
  }

  BlogService serviceFor(AppDb db) {
    final service = BlogService(db: db, vault: ContentVault(db));
    services.add(service);
    return service;
  }

  SyncManifest manifest() => SyncManifest.decode(
      utf8.decode(remote.objects[SyncEngine.manifestFile]!));

  setUp(() async {
    now = 1700000000000;
    remote = FakeRemoteStore();
    supportDir = Directory.systemTemp.createTempSync('onenote_blog_cfg_sync');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir!.path,
    );
  });

  tearDown(() async {
    for (final service in services) {
      service.dispose();
    }
    services.clear();
    for (final engine in engines) {
      engine.dispose();
    }
    engines.clear();
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
    supportDir?.deleteSync(recursive: true);
    supportDir = null;
  });

  test('全局博客配置含令牌与 SFTP 凭据随同步传播', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    await serviceFor(a).saveGlobalConfig(const BlogConfig(
      token: 'pat-aaa',
      deployRepo: 'afret0/afret0.github.io',
      siteUrl: 'https://blog.afreto.top',
      sftpHost: 'example.com',
      sftpPass: 'secret-pass',
      mirrorEnabled: true,
    ));
    expect((await ea.requestSync('a-push')).ok, isTrue);
    final pushed = manifest();
    expect(pushed.blogConfig, isNotNull);
    expect(pushed.blogConfig![AppDb.blogTokenKey], 'pat-aaa');
    expect(pushed.blogConfig![AppDb.blogSftpPassKey], 'secret-pass');
    expect(pushed.blogConfigUpdateAt, now);

    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(await b.getSetting(AppDb.blogTokenKey), 'pat-aaa');
    expect(await b.getSetting(AppDb.blogDeployRepoKey), 'afret0/afret0.github.io');
    expect(await b.getSetting(AppDb.blogSftpPassKey), 'secret-pass');
    expect(await b.getSetting(AppDb.blogMirrorEnabledKey), '1');
    expect(await b.getSetting(AppDb.blogConfigUpdateAtKey), '$now');
  });

  test('配置冲突按更新时间新的赢，平局保本地', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final sa = serviceFor(a);
    final sb = serviceFor(b);
    await sa.saveGlobalConfig(const BlogConfig(token: 'old-a'));
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(await b.getSetting(AppDb.blogTokenKey), 'old-a');

    now += 1000;
    await sb.saveGlobalConfig(const BlogConfig(token: 'new-b'));
    expect((await eb.requestSync('b-push')).ok, isTrue);
    expect((await ea.requestSync('a-pull')).ok, isTrue);
    expect(await a.getSetting(AppDb.blogTokenKey), 'new-b');

    now += 1000;
    final tieTs = now;
    await a.setSetting(AppDb.blogTokenKey, 'tie-a');
    await a.setSetting(AppDb.blogConfigUpdateAtKey, '$tieTs');
    await b.setSetting(AppDb.blogTokenKey, 'tie-b');
    await b.setSetting(AppDb.blogConfigUpdateAtKey, '$tieTs');
    expect((await eb.requestSync('b-tie')).ok, isTrue);
    expect((await ea.requestSync('a-tie')).ok, isTrue);
    expect(await a.getSetting(AppDb.blogTokenKey), 'tie-a');
    expect((await eb.requestSync('b-tie-2')).ok, isTrue);
    expect(await b.getSetting(AppDb.blogTokenKey), 'tie-b');
  });

  test('笔记本独立配置传播与清空', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final nb = await a.createNotebook('myblog');
    now += 1000;
    await serviceFor(a).saveOverride(
        nb.id, const BlogOverride(enabled: true, token: 'ovr-token'));
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    final key = '${AppDb.blogOverridePrefix}${nb.id}';
    final got = BlogOverride.decode(await b.getSetting(key));
    expect(got?.enabled, isTrue);
    expect(got?.token, 'ovr-token');

    now += 1000;
    await serviceFor(a).saveOverride(nb.id, null);
    expect((await ea.requestSync('a-clear')).ok, isTrue);
    expect(manifest().blogConfig!.containsKey(key), isFalse);
    expect((await eb.requestSync('b-clear')).ok, isTrue);
    expect(await b.getSetting(key), isNull);
  });

  test('存量配置首次同步补时间戳并上传', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    await a.setSetting(AppDb.blogTokenKey, 'legacy-token');
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect(await a.getSetting(AppDb.blogConfigUpdateAtKey), '$now');
    expect(manifest().blogConfig![AppDb.blogTokenKey], 'legacy-token');
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(await b.getSetting(AppDb.blogTokenKey), 'legacy-token');
  });

  test('收敛后稳态同步零写入', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    await serviceFor(a).saveGlobalConfig(const BlogConfig(token: 'steady'));
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    remote.clearLogs();
    expect((await ea.requestSync('a-idle')).ok, isTrue);
    expect((await eb.requestSync('b-idle')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
  });

  test('以远端为准重建全量替换博客配置', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final nb = await a.createNotebook('myblog');
    now += 1000;
    final sa = serviceFor(a);
    await sa.saveGlobalConfig(const BlogConfig(token: 'remote-token'));
    await sa.saveOverride(nb.id, const BlogOverride(enabled: true));
    expect((await ea.requestSync('a-push')).ok, isTrue);

    await b.setSetting(AppDb.blogTokenKey, 'local-token');
    await b.setSetting('${AppDb.blogOverridePrefix}phantom',
        const BlogOverride(enabled: true).encode());
    expect((await eb.rebuildFromRemote()).ok, isTrue);
    expect(await b.getSetting(AppDb.blogTokenKey), 'remote-token');
    expect(await b.getSetting('${AppDb.blogOverridePrefix}phantom'), isNull);
    expect(
        await b.getSetting('${AppDb.blogOverridePrefix}${nb.id}'), isNotNull);
  });

  test('删除笔记本清理两端独立配置', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final nb = await a.createNotebook('gone');
    now += 1000;
    await serviceFor(a)
        .saveOverride(nb.id, const BlogOverride(enabled: true));
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    final key = '${AppDb.blogOverridePrefix}${nb.id}';
    expect(await b.getSetting(key), isNotNull);

    now += 1000;
    await a.deleteNotebook(nb.id);
    expect((await ea.requestSync('a-clean')).ok, isTrue);
    expect(manifest().blogConfig!.containsKey(key), isFalse);
    expect((await eb.requestSync('b-clean')).ok, isTrue);
    expect(await b.getSetting(key), isNull);
  });
}