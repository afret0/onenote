import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/sync/manifest_engine.dart';
import 'package:onenote/sync/seg_record.dart';
import 'package:onenote/sync/sync_engine.dart';

import 'fake_remote_store.dart';
import 'seg_remote_reader.dart';

class _Device {
  _Device(this.db, this.attachments, this.engine, this.attachDir);

  final AppDb db;
  AttachmentStore? attachments;
  final SyncEngine engine;
  final Directory? attachDir;

  Future<void> dispose() async {
    engine.dispose();
    await db.close();
    attachDir?.deleteSync(recursive: true);
  }
}

class _GatedStore extends FakeRemoteStore {
  Completer<void>? gate;
  int deviceLists = 0;

  @override
  Future<List<String>> listDevices() async {
    deviceLists++;
    final g = gate;
    gate = null;
    if (g != null) {
      await g.future;
    }
    return super.listDevices();
  }
}

void main() {
  late FakeRemoteStore remote;
  var now = 1700000000000;
  final devices = <_Device>[];

  Future<_Device> newDevice(String name, {bool withAttachments = false}) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    await db.setSetting(AppDb.syncDeviceNameKey, name);
    Directory? dir;
    AttachmentStore? attachments;
    if (withAttachments) {
      dir = Directory.systemTemp.createTempSync('onenote-sync-test-');
      attachments = AttachmentStore.forTest(dir);
    }
    final engine =
        SyncEngine(db, attachments: () => attachments, storeOverride: remote);
    await engine.init();
    final device = _Device(db, attachments, engine, dir);
    devices.add(device);
    return device;
  }

  Future<void> compactRemote(_Device owner) async {
    final deviceId = await owner.db.deviceId();
    final head = SegLayout.decodeHead(
        utf8.decode(remote.objects[SegLayout.headKey(deviceId)]!));
    final latest = <String, SegRecord>{};
    for (final record in allRemoteRecords(remote)) {
      if (record.deviceId != deviceId) {
        continue;
      }
      final prev = latest[record.key];
      if (prev == null || record.winsOver(prev)) {
        latest[record.key] = record;
      }
    }
    for (final key in remote.objects.keys.toList()) {
      if (key.startsWith('devices/$deviceId/') &&
          key != SegLayout.headKey(deviceId)) {
        remote.objects.remove(key);
      }
    }
    await remote.write(
        SegLayout.baselineKey(deviceId, head.latestSeq),
        utf8.encode(
            SegLayout.encodeBaseline(latest.values.toList(), now)));
    await remote.write(
        SegLayout.headKey(deviceId),
        utf8.encode(SegLayout.encodeHead(SegHead(
            latestSeq: head.latestSeq,
            baselineSeq: head.latestSeq,
            compactAt: now,
            headVer: head.headVer + 1))));
  }

  setUp(() {
    now = 1700000000000;
    remote = FakeRemoteStore();
  });

  tearDown(() async {
    for (final device in devices) {
      await device.dispose();
    }
    devices.clear();
  });

  test('首次同步存量迁成基线, 二次同步零写零段下载', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note = await a.db.createNote(notebook.id,
        title: 't1', content: 'hello sync');

    final first = await a.engine.requestSync('test-first');
    expect(first.ok, isTrue);
    expect(remoteHasLiveNote(remote, note.id), isTrue);
    expect(remoteNoteContent(remote, note.id), 'hello sync');
    expect(remoteHasLiveNotebook(remote, notebook.id), isTrue);
    expect(remote.writeLog.where((k) => k.contains('/baseline-')), hasLength(1));

    remote.clearLogs();
    final second = await a.engine.requestSync('test-second');
    expect(second.ok, isTrue);
    expect(second.uploadedNotes, 0);
    expect(second.downloadedNotes, 0);
    expect(remote.writeLog, isEmpty);
    expect(remote.readLog.where((k) => k.contains('seg-')), isEmpty);
    expect(remote.readLog.where((k) => k.contains('/baseline-')), isEmpty);
  });

  test('零增量同步后引擎暴露远端笔记与笔记本计数', () async {
    final a = await newDevice('计数设备');
    final nb = await a.db.createNotebook('计数本');
    await a.db.createNote(nb.id, title: 'n1', content: 'c1');
    await a.engine.requestSync('seed');
    final second = await a.engine.requestSync('zero');
    expect(second.uploadedNotes, 0);
    expect(second.downloadedNotes, 0);
    expect(a.engine.remoteNoteCount, 1);
    expect(a.engine.remoteNotebookCount, 1);
  });

  test('只改一篇时只写一个段与 head, 段内只有该篇', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final n1 = await a.db.createNote(notebook.id, title: 'a', content: 'aaa');
    now += 1000;
    await a.db.createNote(notebook.id, title: 'b', content: 'bbb');
    await a.engine.requestSync('seed');
    remote.clearLogs();

    now += 1000;
    await a.db.saveNote(n1.id, 'a', 'aaa edited');
    final outcome = await a.engine.requestSync('incremental');
    expect(outcome.uploadedNotes, 1);
    expect(remote.writeLog, hasLength(2));
    expect(remote.writeLog.where((k) => k.endsWith('.jsonl')), hasLength(1));
    expect(remote.writeLog.where((k) => k.endsWith('head.json')), hasLength(1));
    final segKey =
        remote.writeLog.firstWhere((k) => k.endsWith('.jsonl'));
    final records =
        SegLayout.decodeSegment(utf8.decode(remote.objects[segKey]!));
    expect(records.map((r) => r.id), [n1.id]);
    expect(records.single.payload['content'], 'aaa edited');
  });

  test('同步进行中远端故障本地数据不动', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    await a.db.createNote(notebook.id, title: 't', content: 'keep me');
    remote.failAll = true;
    final outcome = await a.engine.requestSync('failure');
    expect(outcome.ran, isTrue);
    expect(outcome.error, isNotNull);
    expect(await a.db.listNotebooks(), hasLength(1));
    expect(await a.db.listAllNotes(), hasLength(1));
    expect(a.engine.lastError, isNotNull);
  });

  test('远端设备目录整体丢失但本地有数据绝不清本地并反向重建远端', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note = await a.db.createNote(notebook.id, title: 't', content: 'data');
    await a.engine.requestSync('seed');
    remote.objects.clear();
    remote.etags.clear();

    final outcome = await a.engine.requestSync('empty-remote');
    expect(outcome.ok, isTrue);
    expect(await a.db.listNotebooks(), hasLength(1));
    expect(await a.db.listAllNotes(), hasLength(1));
    expect(remoteHasLiveNote(remote, note.id), isTrue);
    expect(remoteHasLiveNotebook(remote, notebook.id), isTrue);
  });

  test('双设备增量拉取只下载改动笔记', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final n1 = await a.db.createNote(notebook.id, title: 'one', content: 'v1');
    now += 1000;
    await a.db.createNote(notebook.id, title: 'two', content: 'stable');
    await a.engine.requestSync('seed-A');

    final pullB = await b.engine.requestSync('pull-B');
    expect(pullB.downloadedNotes, 2);
    expect((await b.db.getNote(n1.id)).content, 'v1');

    now += 1000;
    await a.db.saveNote(n1.id, 'one', 'v2');
    await a.engine.requestSync('push-A2');
    remote.clearLogs();
    final pullB2 = await b.engine.requestSync('pull-B2');
    expect(pullB2.downloadedNotes, 1);
    expect((await b.db.getNote(n1.id)).content, 'v2');
    expect(remote.readLog.where((p) => p.contains('seg-')).length, 1);
  });

  test('远端删除墓碑传播到本地', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id, title: 't', content: 'x');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await a.db.hardDeleteNote(note.id);
    await a.db.addTombstoneAt(note.id, AppDb.syncKindNote, now);
    final push = await a.engine.requestSync('push-delete');
    expect(push.ok, isTrue);
    expect(remoteNoteTombstoned(remote, note.id), isTrue);

    await b.engine.requestSync('pull-delete');
    expect(await b.db.findNote(note.id), isNull);
    expect((await b.db.listTombstones()).map((t) => t.id), contains(note.id));
  });

  test('远端删除但本地基线后有改动按本地优先复活', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id, title: 't', content: 'base');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await a.db.hardDeleteNote(note.id);
    await a.db.addTombstoneAt(note.id, AppDb.syncKindNote, now);
    await a.engine.requestSync('push-delete');

    now += 1000;
    await b.db.saveNote(note.id, 't', 'local edit after delete');
    final outcome = await b.engine.requestSync('resurrect');
    expect(outcome.ok, isTrue);
    expect((await b.db.getNote(note.id)).content, 'local edit after delete');

    expect(remoteHasLiveNote(remote, note.id), isTrue);
    expect(remoteNoteTombstoned(remote, note.id), isFalse);
    await a.engine.requestSync('pull-resurrect');
    expect((await a.db.getNote(note.id)).content, 'local edit after delete');
  });

  test('双端不相交改动 diff3 自动合并并回传', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id,
        title: 'doc', content: 'l1\nl2\nl3\nl4\n');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await b.db.saveNote(note.id, 'doc', 'L1\nl2\nl3\nl4\n');
    await b.engine.requestSync('push-B');
    now += 1000;
    await a.db.saveNote(note.id, 'doc', 'l1\nl2\nl3\nL4\n');
    final outcome = await a.engine.requestSync('merge-A');
    expect(outcome.ok, isTrue);
    expect(outcome.conflicts, 0);
    expect((await a.db.getNote(note.id)).content, 'L1\nl2\nl3\nL4\n');
    expect(remoteNoteContent(remote, note.id), 'L1\nl2\nl3\nL4\n');
  });

  test('同行双端改动记录冲突, 裁决后合并推送', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id,
        title: 'doc', content: 'head\nbase\ntail\n');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await b.db.saveNote(note.id, 'doc', 'head\nremote version\ntail\n');
    await b.engine.requestSync('push-B');
    now += 1000;
    await a.db.saveNote(note.id, 'doc', 'head\nlocal version\ntail\n');
    final outcome = await a.engine.requestSync('conflict-A');
    expect(outcome.conflicts, 1);
    expect(a.engine.conflictIds, contains(note.id));
    expect((await a.db.getNote(note.id)).content, 'head\nlocal version\ntail\n');
    expect(remoteNoteContent(remote, note.id), 'head\nremote version\ntail\n');

    now += 1000;
    await a.engine.resolveConflict(note.id, [false]);
    expect(await a.db.getConflict(note.id), isNull);
    expect((await a.db.getNote(note.id)).content, 'head\nremote version\ntail\n');
    expect(remoteNoteContent(remote, note.id), 'head\nremote version\ntail\n');
  });

  test('附件内容寻址增量同步：已存在不重传, 缺失才下载', () async {
    final a = await newDevice('device-A', withAttachments: true);
    final b = await newDevice('device-B', withAttachments: true);
    final bytes = Uint8List.fromList(utf8.encode('image-bytes'));
    final assetId = await a.attachments!.save(bytes, 'pic.png');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id,
        title: 'with asset', content: '![pic](onenote-asset://$assetId)');
    final first = await a.engine.requestSync('seed-asset');
    expect(first.uploadedAssets, 1);
    expect(remote.objects.containsKey(SegLayout.blobKey(assetId)), isTrue);

    final pull = await b.engine.requestSync('pull-asset');
    expect(pull.downloadedAssets, 1);
    expect(await b.attachments!.fileOf(assetId).exists(), isTrue);
    expect(await b.attachments!.read(assetId), bytes);
    expect(await b.attachments!.nameOf(assetId), 'pic.png');

    remote.clearLogs();
    now += 1000;
    await a.db.saveNote(note.id, 'with asset',
        'text only change ![pic](onenote-asset://$assetId)');
    final second = await a.engine.requestSync('reuse-asset');
    expect(second.uploadedAssets, 0);
    expect(remote.writeLog.contains(SegLayout.blobKey(assetId)), isFalse);
  });

  test('以远端为准重建：丢弃本地按远端恢复', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'remote', content: 'remote v');
    await a.engine.requestSync('seed');

    final localOnly = await b.db.createNotebook('local-only');
    now += 1000;
    await b.db.createNote(localOnly.id, title: 'local', content: 'local v');
    final outcome = await b.engine.rebuildFromRemote();
    expect(outcome.ok, isTrue);
    expect(outcome.changedLocal, isTrue);
    final notebooks = await b.db.listNotebooks();
    expect(notebooks.map((n) => n.id), [notebook.id]);
    expect((await b.db.getNote(note.id)).content, 'remote v');
    expect(await b.db.listAllNotes(), hasLength(1));
  });

  test('远端无任何设备数据时重建被拒绝且本地保留', () async {
    final b = await newDevice('device-B');
    final localOnly = await b.db.createNotebook('mine');
    now += 1000;
    await b.db.createNote(localOnly.id, title: 'keep', content: 'keep v');
    final outcome = await b.engine.rebuildFromRemote();
    expect(outcome.error, isNotNull);
    expect(await b.db.listNotebooks(), hasLength(1));
    expect(await b.db.listAllNotes(), hasLength(1));
  });

  test('软删除进回收站随同步传播', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('shared');
    now += 1000;
    final note = await a.db.createNote(notebook.id, title: 't', content: 'x');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await a.db.softDeleteNote(note.id);
    await a.engine.requestSync('push-trash');
    await b.engine.requestSync('pull-trash');
    final pulled = await b.db.getNote(note.id);
    expect(pulled.deletedAt, isNotNull);
    expect(await b.db.listNotes(), isEmpty);
    expect(await b.db.listTrash(), hasLength(1));
  });

  test('笔记本改名双端冲突时更新时间新的赢', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('origin');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await b.db.renameNotebook(notebook.id, 'rename-B');
    await b.engine.requestSync('push-B');
    now += 1000;
    await a.db.renameNotebook(notebook.id, 'rename-A');
    await a.engine.requestSync('conflict-A');
    expect((await a.db.listNotebooks()).single.name, 'rename-A');
    await b.engine.requestSync('pull-final');
    expect((await b.db.listNotebooks()).single.name, 'rename-A');
  });

  test('同步进行中的多次写请求合并为一次补跑而非逐次排队', () async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final store = _GatedStore();
    final engine = SyncEngine(db, storeOverride: store);
    await engine.init();
    final notebook = await db.createNotebook('work');
    await db.createNote(notebook.id, title: 't', content: 'c');

    final gate = Completer<void>();
    store.gate = gate;
    final first = engine.requestSync('afterWrite:saveNote');
    await Future<void>.delayed(Duration.zero);
    expect(store.deviceLists, 1);
    final others = [
      for (var i = 0; i < 4; i++) engine.requestSync('afterWrite:saveNote'),
    ];
    gate.complete();
    await Future.wait([first, ...others]);
    expect(store.deviceLists, 2);
    engine.dispose();
    await db.close();
  });

  test('同步失败进入退避期写操作不再发起同步, 手动与成功后恢复', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    await a.db.createNote(notebook.id, title: 't', content: 'c');
    remote.failAll = true;
    final failed = await a.engine.requestSync('afterWrite:saveNote');
    expect(failed.error, isNotNull);
    expect(a.engine.inFailureBackoff, isTrue);

    remote.clearLogs();
    final skipped = await a.engine.requestSync('afterWrite:saveNote');
    expect(skipped.ran, isFalse);
    expect(remote.readLog, isEmpty);

    final forced = await a.engine.requestSync('manual', force: true);
    expect(forced.error, isNotNull);
    expect(remote.readLog, isNotEmpty);

    remote.failAll = false;
    now += SyncEngine.failureBackoff.inMilliseconds + 1000;
    final ok = await a.engine.requestSync('manual', force: true);
    expect(ok.ok, isTrue);
    expect(a.engine.inFailureBackoff, isFalse);
    remote.clearLogs();
    final after = await a.engine.requestSync('afterWrite:saveNote');
    expect(after.ran, isTrue);
    expect(remote.readLog, isNotEmpty);
  });

  test('写操作触发的同步跳过清理与备份维护, 轮询照跑', () async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final engine = SyncEngine(db, storeOverride: remote);
    var maintenance = 0;
    engine.onMaintenance = () async => maintenance++;
    await engine.init();
    final notebook = await db.createNotebook('work');
    await db.createNote(notebook.id, title: 't', content: 'c');

    await engine.requestSync('afterWrite:saveNote');
    expect(maintenance, 0);
    await engine.requestSync('poll', force: true);
    expect(maintenance, 1);
    engine.dispose();
    await db.close();
  });

  test('旧版 manifest 远端升级后一次性导入, 之后不再读 manifest', () async {
    final legacyDb = AppDb(NativeDatabase.memory(), clock: () => now);
    await legacyDb.setSetting(AppDb.syncDeviceNameKey, 'device-Legacy');
    final legacyEngine = SyncManifestEngine(legacyDb, storeOverride: remote);
    await legacyEngine.init();
    final notebook = await legacyDb.createNotebook('work');
    now += 1000;
    final note = await legacyDb.createNote(notebook.id,
        title: 'old', content: 'legacy body');
    expect((await legacyEngine.requestSync('legacy-push')).ok, isTrue);
    legacyEngine.dispose();
    await legacyDb.close();

    final b = await newDevice('device-B');
    expect((await b.engine.requestSync('upgrade-pull')).ok, isTrue);
    expect((await b.db.findNote(note.id))!.content, 'legacy body');
    expect(remoteHasLiveNotebook(remote, notebook.id), isTrue);

    remote.clearLogs();
    expect((await b.engine.requestSync('steady')).ok, isTrue);
    expect(remote.readLog.where((p) => p == 'manifest.json'), isEmpty);
    expect(remote.writeLog.where((p) => p == 'manifest.json'), isEmpty);
  });

  test('离线超出保留窗口按基线重建补齐全部笔记', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final ids = <String>[];
    for (var i = 0; i < 5; i++) {
      ids.add((await a.db.createNote(notebook.id,
              title: 'n$i', content: 'body$i'))
          .id);
      now += 1000;
      expect((await a.engine.requestSync('push$i')).ok, isTrue);
    }
    final b = await newDevice('device-B');
    expect((await b.engine.requestSync('first-pull')).ok, isTrue);
    expect(await b.db.listAllNotes(), hasLength(5));

    final deviceA = await a.db.deviceId();
    await b.db.setSetting('${AppDb.syncDeviceSeqPrefix}$deviceA', '1');
    final head = SegLayout.decodeHead(
        utf8.decode(remote.objects[SegLayout.headKey(deviceA)]!));
    final latest = <String, SegRecord>{};
    for (final record in allRemoteRecords(remote)) {
      if (record.deviceId != deviceA) {
        continue;
      }
      final prev = latest[record.key];
      if (prev == null || record.winsOver(prev)) {
        latest[record.key] = record;
      }
    }
    for (final key in remote.objects.keys.toList()) {
      if (key.startsWith('devices/$deviceA/') &&
          key != SegLayout.headKey(deviceA)) {
        remote.objects.remove(key);
      }
    }
    await remote.write(
        SegLayout.baselineKey(deviceA, head.latestSeq),
        utf8.encode(
            SegLayout.encodeBaseline(latest.values.toList(), now)));
    await remote.write(
        SegLayout.headKey(deviceA),
        utf8.encode(SegLayout.encodeHead(SegHead(
            latestSeq: head.latestSeq,
            baselineSeq: head.latestSeq,
            compactAt: now,
            headVer: head.headVer + 1))));

    final outcome = await b.engine.requestSync('after-compact');
    expect(outcome.ok, isTrue, reason: outcome.error);
    final notes = await b.db.listAllNotes();
    expect(notes.map((n) => n.id), containsAll(ids));
    for (var i = 0; i < 5; i++) {
      expect((await b.db.findNote(ids[i]))!.content, 'body$i');
    }
  });

  test('基线重建时更旧设备记录不得覆盖更新版笔记', () async {
    final a = await newDevice('device-A');
    await a.db.setSetting(AppDb.syncDeviceIdKey, '10-author');
    final b = await newDevice('device-B');
    await b.db.setSetting(AppDb.syncDeviceIdKey, '20-stale');
    final c = await newDevice('device-C');
    await c.db.setSetting(AppDb.syncDeviceIdKey, '30-victim');

    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'rustdesk', content: 'v1');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    expect((await b.engine.requestSync('b-pull-v1')).ok, isTrue);
    expect((await c.engine.requestSync('c-pull-v1')).ok, isTrue);
    expect((await b.db.findNote(note.id))!.content, 'v1');
    expect((await c.db.findNote(note.id))!.content, 'v1');

    now += 1000;
    await a.db.saveNote(note.id, 'rustdesk', 'v2-newer');
    expect((await a.engine.requestSync('a-push-v2')).ok, isTrue);

    final deviceA = await a.db.deviceId();
    final deviceB = await b.db.deviceId();
    final staleNote = SegRecord(
      table: AppDb.syncKindNote,
      id: note.id,
      deleted: false,
      updatedAt: (await b.db.findNote(note.id))!.updateAt,
      deviceId: deviceB,
      payload: {
        'id': note.id,
        'notebookId': notebook.id,
        'title': 'rustdesk',
        'content': 'v1',
        'createAt': note.createAt,
        'updateAt': (await b.db.findNote(note.id))!.updateAt,
        'deviceId': deviceB,
      },
    );
    final staleNotebook = SegRecord(
      table: AppDb.syncKindNotebook,
      id: notebook.id,
      deleted: false,
      updatedAt: notebook.updateAt,
      deviceId: deviceB,
      payload: {
        'id': notebook.id,
        'name': notebook.name,
        'color': notebook.color,
        'createAt': notebook.createAt,
        'updateAt': notebook.updateAt,
        'deviceId': deviceB,
      },
    );
    await remote.write(
        SegLayout.baselineKey(deviceB, 1),
        utf8.encode(
            SegLayout.encodeBaseline([staleNotebook, staleNote], now)));
    await remote.write(
        SegLayout.headKey(deviceB),
        utf8.encode(SegLayout.encodeHead(const SegHead(
            latestSeq: 1, baselineSeq: 1, compactAt: 0, headVer: 1))));

    await c.db.setSetting('${AppDb.syncDeviceSeqPrefix}$deviceA', '1');
    final outcome = await c.engine.requestSync('c-bootstrap');
    expect(outcome.ok, isTrue, reason: outcome.error);
    expect((await c.db.findNote(note.id))!.content, 'v2-newer');
  });

  test('更旧记录跳过后不污染基线, 后续新版直接应用不合并', () async {
    final a = await newDevice('device-A');
    await a.db.setSetting(AppDb.syncDeviceIdKey, '10-author');
    final b = await newDevice('device-B');
    await b.db.setSetting(AppDb.syncDeviceIdKey, '20-stale');
    final c = await newDevice('device-C');
    await c.db.setSetting(AppDb.syncDeviceIdKey, '30-victim');

    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'rustdesk', content: 'v1');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    expect((await b.engine.requestSync('b-pull-v1')).ok, isTrue);
    expect((await c.engine.requestSync('c-pull-v1')).ok, isTrue);

    now += 1000;
    await a.db.saveNote(note.id, 'rustdesk', 'v2-newer');
    expect((await a.engine.requestSync('a-push-v2')).ok, isTrue);

    final deviceB = await b.db.deviceId();
    final staleRow = (await b.db.findNote(note.id))!;
    final staleNote = SegRecord(
      table: AppDb.syncKindNote,
      id: note.id,
      deleted: false,
      updatedAt: staleRow.updateAt,
      deviceId: deviceB,
      payload: {
        'id': note.id,
        'notebookId': notebook.id,
        'title': 'rustdesk',
        'content': 'v1',
        'createAt': note.createAt,
        'updateAt': staleRow.updateAt,
        'deviceId': deviceB,
      },
    );
    await remote.write(
        SegLayout.baselineKey(deviceB, 1),
        utf8.encode(SegLayout.encodeBaseline([staleNote], now)));
    await remote.write(
        SegLayout.headKey(deviceB),
        utf8.encode(SegLayout.encodeHead(const SegHead(
            latestSeq: 1, baselineSeq: 1, compactAt: 0, headVer: 1))));
    expect((await c.engine.requestSync('c-pull-stale')).ok, isTrue);
    expect((await c.db.findNote(note.id))!.content, 'v2-newer');

    now += 1000;
    await a.db.saveNote(note.id, 'rustdesk', 'v3');
    expect((await a.engine.requestSync('a-push-v3')).ok, isTrue);
    expect((await c.engine.requestSync('c-pull-v3')).ok, isTrue);
    final row = (await c.db.findNote(note.id))!;
    final authorRow = (await a.db.findNote(note.id))!;
    expect(row.content, 'v3');
    expect(row.updateAt, authorRow.updateAt);
    expect(row.syncModifiedAt, 0);
    expect(await c.db.conflictNoteIds(), isEmpty);
    expect(
        remote.objects.keys
            .where((k) => k.startsWith('devices/30-victim/seg-')),
        isEmpty);
  });

  test('以远端为准重建乱序回放收敛权威版, 零合并零冲突零待推', () async {
    final a = await newDevice('device-A');
    await a.db.setSetting(AppDb.syncDeviceIdKey, '10-author');
    final b = await newDevice('device-B');
    await b.db.setSetting(AppDb.syncDeviceIdKey, '20-stale');
    final c = await newDevice('device-C');
    await c.db.setSetting(AppDb.syncDeviceIdKey, '30-victim');

    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'clash', content: 'v1');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    expect((await b.engine.requestSync('b-pull-v1')).ok, isTrue);
    expect((await c.engine.requestSync('c-pull-v1')).ok, isTrue);
    final v1At = (await b.db.findNote(note.id))!.updateAt;

    now += 1000;
    await a.db.saveNote(note.id, 'clash', 'v2-newer');
    expect((await a.engine.requestSync('a-push-v2')).ok, isTrue);
    final v2At = (await a.db.findNote(note.id))!.updateAt;

    SegRecord stale(String deviceId, int at, String content) => SegRecord(
          table: AppDb.syncKindNote,
          id: note.id,
          deleted: false,
          updatedAt: at,
          deviceId: deviceId,
          payload: {
            'id': note.id,
            'notebookId': notebook.id,
            'title': 'clash',
            'content': content,
            'createAt': note.createAt,
            'updateAt': at,
            'deviceId': deviceId,
          },
        );
    for (final entry in {'20-stale': stale('20-stale', v1At, 'v1'), '30-victim': stale('30-victim', v1At - 5000, 'v0')}.entries) {
      await remote.write(
          SegLayout.baselineKey(entry.key, 1),
          utf8.encode(SegLayout.encodeBaseline([entry.value], now)));
      await remote.write(
          SegLayout.headKey(entry.key),
          utf8.encode(SegLayout.encodeHead(const SegHead(
              latestSeq: 1, baselineSeq: 1, compactAt: 0, headVer: 1))));
    }

    final outcome = await c.engine.rebuildFromRemote();
    expect(outcome.ok, isTrue, reason: outcome.error);
    final row = (await c.db.findNote(note.id))!;
    expect(row.content, 'v2-newer');
    expect(row.updateAt, v2At);
    expect(row.syncModifiedAt, 0);
    expect(await c.db.conflictNoteIds(), isEmpty);
    expect((await c.engine.requestSync('after-rebuild')).ok, isTrue);
    expect(
        remote.objects.keys
            .where((k) => k.startsWith('devices/30-victim/seg-')),
        isEmpty);
  });

  test('超窗重建不清无关基线, 对端后续编辑直接应用不伪冲突', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'n', content: 'v1');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    now += 1000;
    await a.db.saveNote(note.id, 'n', 'v1-edit');
    expect((await a.engine.requestSync('a-push-v1edit')).ok, isTrue);
    final b = await newDevice('device-B');
    expect((await b.engine.requestSync('b-pull')).ok, isTrue);
    now += 1000;
    await b.db.createNote(notebook.id, title: 'b-only', content: 'mine');
    expect((await b.engine.requestSync('b-push-own')).ok, isTrue);

    await compactRemote(a);
    final deviceA = await a.db.deviceId();
    await b.db.setSetting('${AppDb.syncDeviceSeqPrefix}$deviceA', '1');
    expect((await b.engine.requestSync('b-bootstrap')).ok, isTrue);
    expect((await b.db.findNote(note.id))!.content, 'v1-edit');

    now += 1000;
    await a.db.saveNote(note.id, 'n', 'v2');
    expect((await a.engine.requestSync('a-push-v2')).ok, isTrue);
    expect((await b.engine.requestSync('b-pull-v2')).ok, isTrue);
    final row = (await b.db.findNote(note.id))!;
    expect(row.content, 'v2');
    expect(row.updateAt, (await a.db.findNote(note.id))!.updateAt);
    expect(row.syncModifiedAt, 0);
    expect(await b.db.conflictNoteIds(), isEmpty);
  });

  test('超窗重建保留未推送本地编辑并补推远端', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final note =
        await a.db.createNote(notebook.id, title: 'n', content: 'v1');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    now += 1000;
    await a.db.saveNote(note.id, 'n', 'v1-edit');
    expect((await a.engine.requestSync('a-push-v1edit')).ok, isTrue);
    final b = await newDevice('device-B');
    expect((await b.engine.requestSync('b-pull')).ok, isTrue);
    now += 1000;
    await b.db.createNote(notebook.id, title: 'b-only', content: 'mine');
    expect((await b.engine.requestSync('b-push-own')).ok, isTrue);

    now += 1000;
    await b.db.saveNote(note.id, 'n', 'v2-local');
    await compactRemote(a);
    final deviceA = await a.db.deviceId();
    await b.db.setSetting('${AppDb.syncDeviceSeqPrefix}$deviceA', '1');
    expect((await b.engine.requestSync('b-bootstrap')).ok, isTrue);
    expect((await b.db.findNote(note.id))!.content, 'v2-local');
    expect(await b.db.conflictNoteIds(), isEmpty);

    expect((await a.engine.requestSync('a-pull-local-edit')).ok, isTrue);
    expect((await a.db.findNote(note.id))!.content, 'v2-local');
    expect(await a.db.conflictNoteIds(), isEmpty);
  });

  test('大数据量稳态同步只读设备列表与 head, 成本与总量无关', () async {
    final a = await newDevice('device-A');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    for (var i = 0; i < 150; i++) {
      await a.db.createNote(notebook.id, title: 'n$i', content: 'body$i');
    }
    expect((await a.engine.requestSync('bulk-push')).ok, isTrue);
    final b = await newDevice('device-B');
    expect((await b.engine.requestSync('bulk-pull')).ok, isTrue);
    expect(await b.db.listAllNotes(), hasLength(150));

    remote.clearLogs();
    expect((await a.engine.requestSync('a-steady')).ok, isTrue);
    expect((await b.engine.requestSync('b-steady')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
    expect(
        remote.readLog.every(
            (p) => p == 'LIST:devices/' || p.endsWith('/head.json')),
        isTrue,
        reason: '稳态不得读段/基线/正文: ${remote.readLog}');
  });

  test('拖动排序与回收站不改 updateAt 仍跨设备传播', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('work');
    now += 1000;
    final first = await a.db.createNote(notebook.id, title: 'a', content: 'aaa');
    now += 1000;
    final second =
        await a.db.createNote(notebook.id, title: 'b', content: 'bbb');
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    expect((await b.engine.requestSync('pull')).ok, isTrue);
    final firstUpdateAt = (await a.db.getNote(first.id)).updateAt;
    final secondUpdateAt = (await a.db.getNote(second.id)).updateAt;

    now += 1000;
    await a.db.reorderNote(second.id, 0);
    await a.db.softDeleteNote(first.id);
    expect((await a.db.getNote(second.id)).updateAt, secondUpdateAt);
    expect((await a.engine.requestSync('reorder-trash')).ok, isTrue);

    expect((await b.engine.requestSync('pull-reorder')).ok, isTrue);
    final rows = await b.db.listNotes(notebookId: notebook.id);
    expect(rows.map((n) => n.id), [second.id]);
    expect((await b.db.findNote(second.id))!.updateAt, secondUpdateAt);
    expect((await b.db.findNote(first.id))!.deletedAt, isNotNull);
    expect((await b.db.getNote(first.id)).updateAt, firstUpdateAt);

    remote.clearLogs();
    expect((await a.engine.requestSync('a-steady')).ok, isTrue);
    expect((await b.engine.requestSync('b-steady')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
  });

  test('同毫秒再次编辑仍会推送并覆盖对端', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('work');
    final first =
        await a.db.createNote(notebook.id, title: 'a', content: 'first');
    final second =
        await a.db.createNote(notebook.id, title: 'b', content: 'other');
    final ids = [first.id, second.id]..sort();
    expect((await a.engine.requestSync('seed')).ok, isTrue);
    await a.db.saveNote(ids.last, 'b', 'other edited');
    expect((await a.engine.requestSync('warm-cursor')).uploadedNotes, 1);
    final updateAt = (await a.db.getNote(ids.first)).updateAt;
    await a.db.saveNote(ids.first, 'a', 'second');
    expect((await a.db.getNote(ids.first)).updateAt, updateAt);
    final outcome = await a.engine.requestSync('same-ms');
    expect(outcome.uploadedNotes, 1);
    expect((await b.engine.requestSync('pull')).ok, isTrue);
    expect((await b.db.getNote(ids.first)).content, 'second');
  });

  test('远端删除笔记本时本地回收站笔记一并清理不再外键崩溃', () async {
    final a = await newDevice('device-A');
    final b = await newDevice('device-B');
    final notebook = await a.db.createNotebook('blog');
    now += 1000;
    final note = await a.db.createNote(notebook.id, title: 'post', content: 'x');
    await a.engine.requestSync('seed');
    await b.engine.requestSync('pull-B');

    now += 1000;
    await b.db.softDeleteNote(note.id);

    now += 1000;
    await a.db.hardDeleteNote(note.id);
    await a.db.deleteNotebook(notebook.id);
    expect((await a.engine.requestSync('push-notebook-delete')).ok, isTrue);

    final outcome = await b.engine.requestSync('pull-notebook-delete');
    expect(outcome.ok, isTrue);
    expect(outcome.error, isNull);
    expect(await b.db.findNotebook(notebook.id), isNull);
    expect(await b.db.findNote(note.id), isNull);
  });
}
