import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/sync_engine.dart';
import 'package:onenote/sync/seg_record.dart';

import 'fake_remote_store.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeRemoteStore remote;
  var now = 1700000000000;
  final dbs = <AppDb>[];
  final engines = <SyncEngine>[];
  final states = <AppState>[];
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

  List<SegRecord> remoteRecords() {
    final records = <SegRecord>[];
    for (final entry in remote.objects.entries) {
      if (entry.key.endsWith('.jsonl')) {
        records.addAll(SegLayout.decodeSegment(utf8.decode(entry.value)));
      } else if (entry.key.contains('/baseline-')) {
        records.addAll(SegLayout.decodeBaseline(utf8.decode(entry.value)));
      }
    }
    return records;
  }

  SegRecord? latestMeta(String kind, String id) {
    SegRecord? best;
    for (final record in remoteRecords()) {
      if (record.table != kind || record.id != id) {
        continue;
      }
      if (best == null || record.updatedAt >= best.updatedAt) {
        best = record;
      }
    }
    return best;
  }

  Set<String> metaIds(String kind, String id) {
    final record = latestMeta(kind, id);
    if (record == null || record.deleted) {
      return {};
    }
    return {
      for (final item in (record.payload['ids'] as List? ?? const []))
        item as String,
    };
  }

  Future<void> exclude(AppDb db, String notebookId, Set<String> ids) async {
    if (ids.isEmpty) {
      await db.deleteSetting('${AppDb.searchExcludeNotesPrefix}$notebookId');
    } else {
      await db.setSetting(
          '${AppDb.searchExcludeNotesPrefix}$notebookId', ids.join(','));
    }
    await db.setSetting(
        '${AppDb.searchExcludeUpdateAtPrefix}$notebookId', '$now');
  }

  setUp(() async {
    now = 1700000000000;
    remote = FakeRemoteStore();
    supportDir = Directory.systemTemp.createTempSync('onenote_sel_sync_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir!.path,
    );
  });

  tearDown(() async {
    for (final state in states) {
      state.dispose();
    }
    states.clear();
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

  test('笔记本勾选与笔记排除随同步传播到另一台设备', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final work = await a.createNotebook('work');
    now += 1000;
    final life = await a.createNotebook('life');
    now += 1000;
    final keep = await a.createNote(work.id, title: 'keep', content: 'shared');
    now += 1000;
    final drop = await a.createNote(work.id, title: 'drop', content: 'shared');
    now += 1000;
    await a.setSetting(AppDb.searchScopeKey, work.id);
    await a.setSetting(AppDb.searchScopeUpdateAtKey, '$now');
    await exclude(a, work.id, {drop.id});

    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect(metaIds(AppDb.syncKindSearchScope, 'scope'), {work.id});
    expect(metaIds(AppDb.syncKindSearchExclude, work.id), {drop.id});

    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(await b.getSetting(AppDb.searchScopeKey), work.id);
    expect(await b.getSetting('${AppDb.searchExcludeNotesPrefix}${work.id}'),
        drop.id);
    expect((await b.listNotebooks()).map((n) => n.id),
        containsAll([work.id, life.id]));
    final hits =
        await b.searchNotes('shared', {work.id}, excludedNotes: {drop.id});
    expect(hits.map((n) => n.id), [keep.id]);
  });

  test('双端改勾选按 updateAt 新的赢, 清空排除也传播', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final work = await a.createNotebook('work');
    now += 1000;
    final life = await a.createNotebook('life');
    now += 1000;
    final note = await a.createNote(work.id, title: 'n', content: 'shared');
    now += 1000;
    await a.setSetting(AppDb.searchScopeKey, work.id);
    await a.setSetting(AppDb.searchScopeUpdateAtKey, '$now');
    await exclude(a, work.id, {note.id});
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);

    now += 1000;
    await b.setSetting(AppDb.searchScopeKey, life.id);
    await b.setSetting(AppDb.searchScopeUpdateAtKey, '$now');
    await exclude(b, work.id, <String>{});
    expect((await eb.requestSync('b-push')).ok, isTrue);
    expect((await ea.requestSync('a-pull')).ok, isTrue);

    expect(await a.getSetting(AppDb.searchScopeKey), life.id);
    expect(await a.getSetting('${AppDb.searchExcludeNotesPrefix}${work.id}'),
        isNull);
    expect(metaIds(AppDb.syncKindSearchExclude, work.id), isEmpty);
  });

  test('收敛后零写, 旧版无时间戳本地值首次同步补齐并传播', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final work = await a.createNotebook('work');
    now += 1000;
    final note = await a.createNote(work.id, title: 'n', content: 'shared');
    now += 1000;
    await a.setSetting(AppDb.searchScopeKey, work.id);
    await a.setSetting('${AppDb.searchExcludeNotesPrefix}${work.id}', note.id);

    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect(await a.getSetting(AppDb.searchScopeUpdateAtKey), '$now');
    expect(
        await a.getSetting('${AppDb.searchExcludeUpdateAtPrefix}${work.id}'),
        '$now');
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(await b.getSetting(AppDb.searchScopeKey), work.id);

    remote.clearLogs();
    expect((await ea.requestSync('a-idle')).ok, isTrue);
    expect((await eb.requestSync('b-idle')).ok, isTrue);
    expect(remote.writeLog, isEmpty);
  });

  test('删除笔记本与彻底删除笔记清理远端排除记录', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final work = await a.createNotebook('work');
    now += 1000;
    final gone = await a.createNotebook('gone');
    now += 1000;
    final drop = await a.createNote(work.id, title: 'drop', content: 'shared');
    now += 1000;
    await exclude(a, work.id, {drop.id});
    now += 1000;
    await exclude(a, gone.id, {'phantom'});
    expect((await ea.requestSync('a-push')).ok, isTrue);
    expect((await eb.requestSync('b-pull')).ok, isTrue);
    expect(metaIds(AppDb.syncKindSearchExclude, work.id), {drop.id});
    expect(metaIds(AppDb.syncKindSearchExclude, gone.id), {'phantom'});

    now += 1000;
    await a.hardDeleteNote(drop.id);
    await a.addTombstone(drop.id, AppDb.syncKindNote);
    now += 1000;
    await a.deleteNotebook(gone.id);
    await a.deleteSetting('${AppDb.searchExcludeNotesPrefix}${gone.id}');
    await a.deleteSetting('${AppDb.searchExcludeUpdateAtPrefix}${gone.id}');
    expect((await ea.requestSync('a-clean')).ok, isTrue);
    expect(latestMeta(AppDb.syncKindSearchExclude, gone.id)!.deleted, isTrue);
    expect(metaIds(AppDb.syncKindSearchExclude, work.id), isEmpty);

    expect((await eb.requestSync('b-clean')).ok, isTrue);
    expect(await b.getSetting('${AppDb.searchExcludeNotesPrefix}${work.id}'),
        isNull);
    expect(await b.getSetting('${AppDb.searchExcludeNotesPrefix}${gone.id}'),
        isNull);
    expect(
        await b.getSetting('${AppDb.searchExcludeUpdateAtPrefix}${gone.id}'),
        isNull);
  });

  test('AppState 勾选写后推送, 另一台设备拉取后搜索即时生效', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final sa = AppState(a, syncStoreOverride: remote);
    final sb = AppState(b, syncStoreOverride: remote);
    states.addAll([sa, sb]);
    final work = await a.createNotebook('work');
    now += 1000;
    final keep = await a.createNote(work.id, title: 'keep', content: 'shared');
    now += 1000;
    final drop = await a.createNote(work.id, title: 'drop', content: 'shared');
    await sa.init();
    await sb.init();
    await sa.syncNow('seed-a');
    await sb.syncNow('seed-b');

    now += 1000;
    await sa.setNoteExcludedFromSearch(work.id, drop.id, true);
    await sa.syncNow('flush-a');
    await sb.syncNow('pull-b');
    expect(sb.searchNoteExclusions[work.id], {drop.id});
    expect((await sb.search('shared')).map((n) => n.id), [keep.id]);

    now += 1000;
    await sb.setNoteExcludedFromSearch(work.id, drop.id, false);
    await sb.syncNow('flush-b');
    await sa.syncNow('pull-a');
    expect(sa.searchNoteExclusions, isEmpty);
    expect(await sa.search('shared'), hasLength(2));
  });

  test('以远端为准重建替换本地搜索选择', () async {
    final a = await newDb('device-A');
    final b = await newDb('device-B');
    final ea = await engineFor(a);
    final eb = await engineFor(b);
    final work = await a.createNotebook('work');
    now += 1000;
    final note = await a.createNote(work.id, title: 'n', content: 'shared');
    now += 1000;
    await a.setSetting(AppDb.searchScopeKey, work.id);
    await a.setSetting(AppDb.searchScopeUpdateAtKey, '$now');
    await exclude(a, work.id, {note.id});
    expect((await ea.requestSync('a-push')).ok, isTrue);

    now += 1000;
    await b.setSetting(AppDb.searchScopeKey, 'stale');
    await b.setSetting(AppDb.searchScopeUpdateAtKey, '$now');
    await exclude(b, 'stale-book', {'stale-note'});
    expect((await eb.rebuildFromRemote()).ok, isTrue);
    expect(await b.getSetting(AppDb.searchScopeKey), work.id);
    expect(await b.getSetting('${AppDb.searchExcludeNotesPrefix}${work.id}'),
        note.id);
    expect(await b.getSetting('${AppDb.searchExcludeNotesPrefix}stale-book'),
        isNull);
    expect(await b.getSetting(AppDb.searchScopeUpdateAtKey),
        isNot('$now'));
  });
}