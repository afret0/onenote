import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/data/content_cipher.dart';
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
  final stores = <AttachmentStore>[];

  Future<AppDb> newDb(String deviceName) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    await db.setSetting(AppDb.syncDeviceNameKey, deviceName);
    dbs.add(db);
    return db;
  }

  Future<AttachmentStore> newStore(String name) async {
    final dir = Directory('${supportDir.path}/$name')..createSync();
    final store = AttachmentStore.forTest(dir);
    stores.add(store);
    return store;
  }

  Future<SyncEngine> engineFor(AppDb db, AttachmentStore store,
      ContentVault vault) async {
    final engine =
        SyncEngine(db, storeOverride: remote, attachments: () => store, vault: vault);
    await engine.init();
    engines.add(engine);
    return engine;
  }

  setUp(() async {
    now = 1700000000000;
    remote = FakeRemoteStore();
    supportDir = await Directory.systemTemp.createTemp('onenote_enc_sync_test');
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
    stores.clear();
    await supportDir.delete(recursive: true);
  });

  test('密文与加密附件跨设备同步, 无密钥设备只存密文输密码后可读', () async {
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
    final bytes = Uint8List.fromList(List.generate(48, (i) => i * 3 % 256));
    final sha = await storeA.save(bytes, 'pic.png');
    final ref = AttachmentStore.imageMarkdown(sha, 'pic.png');
    final note =
        await a.createNote(notebook.id, title: 'plain-title', content: ref);
    now += 1000;
    final lock = PasswordLock.create('nb-pass', now);
    await vaultA.remember('notebook:${notebook.id}', 'nb-pass', lock);
    await a.setNotebookLock(notebook.id, lock.encode());
    await vaultA.sealScope('notebook:${notebook.id}');

    expect((await ea.requestSync('a-push')).ok, isTrue);
    final encKey = '${AttachmentStore.encPrefix}notebook_${notebook.id}/$sha';
    expect(remote.objects.containsKey(SegLayout.blobKey(encKey)), isTrue);
    expect(remote.objects.containsKey(SegLayout.blobKey(sha)), isFalse,
        reason: '只有加密笔记本引用时不上传明文份');

    expect((await eb.requestSync('b-pull')).ok, isTrue);
    final stored = await b.getNote(note.id);
    expect(ContentCipher.isEncrypted(stored.content), isTrue);
    expect(stored.title, 'plain-title');
    expect(stored.assetRefs, contains(encKey));
    expect(vaultB.plainOf(stored.content), isNull);
    expect(await storeB.keyFileOf(encKey).exists(), isTrue);

    await vaultB.remember('notebook:${notebook.id}', 'nb-pass', lock);
    expect(vaultB.plainOf(stored.content), ref);
    final sealed = await storeB.readKey(encKey);
    final key = ContentCipher.deriveKey(
        'nb-pass', lock.salt);
    expect(ContentCipher.decryptBytes(sealed!, key), bytes);
  });

  test('双端密文改动无密钥保留两份, 无密钥裁决被拒绝', () async {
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
    final note = await a.createNote(notebook.id, title: 't', content: 'v1');
    now += 1000;
    final lock = PasswordLock.create('nb-pass', now);
    final scope = 'notebook:${notebook.id}';
    await vaultA.remember(scope, 'nb-pass', lock);
    await a.setNotebookLock(notebook.id, lock.encode());
    await vaultA.sealScope(scope);
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);

    now += 1000;
    await b.saveNote(note.id, 't', 'local plain edit');
    now += 1000;
    final remotePlain = vaultA.sealContent('remote v2', scope);
    await a.saveNote(note.id, 't', remotePlain);
    expect((await ea.requestSync('a-push-2')).ok, isTrue);

    expect((await eb.requestSync('b-conflict')).ok, isTrue);
    expect(eb.conflictIds.contains(note.id), isTrue);
    final payload = await b.getConflict(note.id);
    final segments = payload!['segments'] as List;
    expect(segments.single['conflict'], isTrue);
    expect(segments.single['local'], 'local plain edit');
    expect(ContentCipher.isEncrypted(segments.single['remote'] as String),
        isTrue);

    await eb.resolveConflict(note.id, [true]);
    expect(eb.conflictIds.contains(note.id), isTrue,
        reason: '无密钥不得裁决密文冲突');

    await vaultB.remember(scope, 'nb-pass', lock);
    await eb.resolveConflict(note.id, [true]);
    expect(eb.conflictIds.contains(note.id), isFalse);
    final resolved = await b.getNote(note.id);
    expect(vaultB.plainOf(resolved.content), 'local plain edit');
  });
}