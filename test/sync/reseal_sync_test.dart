import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/data/password_lock.dart';
import 'package:onenote/state/content_vault.dart';
import 'package:onenote/sync/seg_record.dart';
import 'package:onenote/sync/sync_engine.dart';

import 'fake_remote_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeRemoteStore remote;
  late Directory supportDir;
  var now = 1700000000000;
  final dbs = <AppDb>[];
  final engines = <SyncEngine>[];

  Future<AppDb> newDb(String deviceName) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    await db.setSetting(AppDb.syncDeviceNameKey, deviceName);
    dbs.add(db);
    return db;
  }

  Future<AttachmentStore> newStore(String name) async {
    final dir = Directory('${supportDir.path}/$name')..createSync();
    return AttachmentStore.forTest(dir);
  }

  Future<SyncEngine> engineFor(
      AppDb db, AttachmentStore store, ContentVault vault) async {
    final engine = SyncEngine(db,
        storeOverride: remote, attachments: () => store, vault: vault);
    await engine.init();
    engines.add(engine);
    return engine;
  }

  setUp(() async {
    now = 1700000000000;
    remote = FakeRemoteStore();
    supportDir =
        await Directory.systemTemp.createTemp('onenote_reseal_sync_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
  });

  tearDown(() async {
    for (final engine in engines) {
      engine.dispose();
    }
    engines.clear();
    for (final db in dbs) {
      await db.close();
    }
    dbs.clear();
    await supportDir.delete(recursive: true);
  });

  test('换密重密封不改 updateAt 仍跨设备传播, 收敛后零额外读写', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final storeA = await newStore('a');
    final storeB = await newStore('b');
    final vaultA = ContentVault(a, attachments: () => storeA);
    final vaultB = ContentVault(b, attachments: () => storeB);
    final ea = await engineFor(a, storeA, vaultA);
    final eb = await engineFor(b, storeB, vaultB);

    final notebook = await a.createNotebook('work');
    now += 1000;
    final note = await a.createNote(notebook.id, title: 't', content: 'secret');
    now += 1000;
    final scope = 'notebook:${notebook.id}';
    final lock1 = PasswordLock.create('p1', now);
    await vaultA.remember(scope, 'p1', lock1);
    await a.setNotebookLock(notebook.id, lock1.encode());
    await vaultA.sealScope(scope);
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    await vaultB.remember(scope, 'p1', lock1);
    final oldCipher = (await b.getNote(note.id)).content;
    expect(vaultB.plainOf(oldCipher), 'secret');
    final oldUpdateAt = (await b.getNote(note.id)).updateAt;

    now += 1000;
    final lock2 = PasswordLock.create('p2', now);
    await vaultA.remember(scope, 'p2', lock2);
    await a.setNotebookLock(notebook.id, lock2.encode());
    await vaultA.resealScope(scope);
    final resealAt = (await a.getNote(note.id)).updateAt;
    expect(resealAt, oldUpdateAt, reason: '重密封不改 updateAt');
    expect((await ea.requestSync('a-reseal-push')).ok, isTrue);

    expect((await eb.requestSync('b-pull-reseal')).ok, isTrue);
    final adopted = await b.getNote(note.id);
    expect(adopted.content, isNot(oldCipher));
    expect(adopted.updateAt, resealAt);
    expect(vaultB.plainOf(adopted.content), isNull);
    await vaultB.remember(scope, 'p2', lock2);
    expect(vaultB.plainOf(adopted.content), 'secret');

    remote.clearLogs();
    expect((await ea.requestSync('a-steady')).ok, isTrue);
    expect((await eb.requestSync('b-steady')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
    expect(
        remote.readLog.every(
            (p) => p == 'LIST:devices/' || p.endsWith('/head.json')),
        isTrue,
        reason: '收敛后只读设备列表与 head: ${remote.readLog}');
  });

  test('加密附件换密后推送覆盖远端, 旧盐接收方不推旧字节且开图回源', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final storeA = await newStore('a');
    final storeB = await newStore('b');
    final vaultA = ContentVault(a, attachments: () => storeA);
    final vaultB = ContentVault(b, attachments: () => storeB);
    final ea = await engineFor(a, storeA, vaultA);
    final eb = await engineFor(b, storeB, vaultB);
    vaultB.refetchEncryptedAsset = eb.refetchEncryptedAsset;

    final notebook = await a.createNotebook('work');
    now += 1000;
    final bytes = Uint8List.fromList(List.generate(64, (i) => i * 7 % 256));
    final sha = await storeA.save(bytes, 'pic.png');
    final ref = AttachmentStore.imageMarkdown(sha, 'pic.png');
    final note =
        await a.createNote(notebook.id, title: 't', content: ref);
    now += 1000;
    final scope = 'notebook:${notebook.id}';
    final encKey = '${AttachmentStore.encPrefix}notebook_${notebook.id}/$sha';
    final lock1 = PasswordLock.create('p1', now);
    await vaultA.remember(scope, 'p1', lock1);
    await a.setNotebookLock(notebook.id, lock1.encode());
    await vaultA.sealScope(scope);
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    await vaultB.remember(scope, 'p1', lock1);
    final oldRemoteAsset = remote.objects[SegLayout.blobKey(encKey)]!;
    expect(await storeB.readKey(encKey), oldRemoteAsset);

    now += 1000;
    final lock2 = PasswordLock.create('p2', now);
    await vaultA.remember(scope, 'p2', lock2);
    await a.setNotebookLock(notebook.id, lock2.encode());
    await vaultA.resealScope(scope);
    expect((await ea.requestSync('a-reseal-push')).ok, isTrue);
    final newRemoteAsset = remote.objects[SegLayout.blobKey(encKey)]!;
    expect(newRemoteAsset, isNot(oldRemoteAsset));

    expect((await eb.requestSync('b-pull-reseal')).ok, isTrue);
    expect(await storeB.readKey(encKey), oldRemoteAsset,
        reason: '接收方本地加密附件仍是旧盐字节');
    remote.clearLogs();
    expect((await eb.requestSync('b-stale-push')).ok, isTrue);
    expect(remote.writeLog, isEmpty,
        reason: '旧盐缓存密钥不得把旧字节推回远端: ${remote.writeLog}');

    await vaultB.remember(scope, 'p2', lock2);
    remote.clearLogs();
    expect((await eb.requestSync('b-stale-bytes-push')).ok, isTrue);
    expect(remote.writeLog.where((p) => p.startsWith('blobs/')), isEmpty,
        reason: '新密钥但本地仍旧盐字节不推送: ${remote.writeLog}');

    final vaultB2 = ContentVault(b, attachments: () => storeB);
    vaultB2.refetchEncryptedAsset = eb.refetchEncryptedAsset;
    await vaultB2.remember(scope, 'p2', lock2);
    final viewed = await vaultB2.readAsset(note.id, sha);
    expect(viewed, bytes);
    expect(await storeB.readKey(encKey), newRemoteAsset);

    remote.clearLogs();
    expect((await ea.requestSync('a-steady')).ok, isTrue);
    expect((await eb.requestSync('b-steady')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
    expect(
        remote.readLog.every(
            (p) => p == 'LIST:devices/' || p.endsWith('/head.json')),
        isTrue,
        reason: '收敛后不再读正文与附件: ${remote.readLog}');
  });

  test('本地密文解不开时回源刷新正文, 远端相同则不动', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final storeA = await newStore('a');
    final storeB = await newStore('b');
    final vaultA = ContentVault(a, attachments: () => storeA);
    final vaultB = ContentVault(b, attachments: () => storeB);
    final ea = await engineFor(a, storeA, vaultA);
    final eb = await engineFor(b, storeB, vaultB);

    final notebook = await a.createNotebook('work');
    now += 1000;
    final note = await a.createNote(notebook.id, title: 't', content: 'secret');
    now += 1000;
    final scope = 'notebook:${notebook.id}';
    final lock1 = PasswordLock.create('p1', now);
    await vaultA.remember(scope, 'p1', lock1);
    await a.setNotebookLock(notebook.id, lock1.encode());
    await vaultA.sealScope(scope);
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    final oldCipher = (await b.getNote(note.id)).content;

    now += 1000;
    final lock2 = PasswordLock.create('p2', now);
    await vaultA.remember(scope, 'p2', lock2);
    await a.setNotebookLock(notebook.id, lock2.encode());
    await vaultA.resealScope(scope);
    expect((await ea.requestSync('a-reseal-push')).ok, isTrue);

    await vaultB.remember(scope, 'p2', lock2);
    expect(vaultB.plainOf(oldCipher), isNull);
    expect(await eb.refreshStaleNoteBody(note.id), isTrue);
    final refreshed = await b.getNote(note.id);
    expect(vaultB.plainOf(refreshed.content), 'secret');
    expect(await eb.refreshStaleNoteBody(note.id), isFalse);
  });

  test('缓存密钥盐与当前锁不匹配时 canSeal 为假, 输对新密码后为真', () async {
    final db = await newDb('device-A');
    final store = await newStore('a');
    final vault = ContentVault(db, attachments: () => store);
    final notebook = await db.createNotebook('work');
    final scope = 'notebook:${notebook.id}';
    final lock1 = PasswordLock.create('p1', now);
    await db.setNotebookLock(notebook.id, lock1.encode());
    await vault.remember(scope, 'p1', lock1);
    now += 1000;
    final lock2 = PasswordLock.create('p2', now);
    await db.setNotebookLock(notebook.id, lock2.encode());
    expect(vault.hasKey(scope), isTrue);
    expect(vault.canSeal(scope, lock2), isFalse);
    expect(await vault.canSealScope(scope), isFalse);
    await vault.remember(scope, 'p2', lock2);
    expect(vault.canSeal(scope, lock2), isTrue);
    expect(await vault.canSealScope(scope), isTrue);
    vault.forget(scope);
    expect(vault.canSeal(scope, lock2), isFalse);
  });
}