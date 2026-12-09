import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/sync/sync_engine.dart';
import 'package:onenote/sync/sync_manifest.dart';
import 'package:onenote/ui/sync_settings_page.dart';
import 'package:onenote/ui/theme.dart';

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

  Future<SyncEngine> engineFor(AppDb db) async {
    final engine = SyncEngine(db, storeOverride: remote);
    await engine.init();
    engines.add(engine);
    return engine;
  }

  Future<String> seedNote(AppDb db, SyncEngine engine,
      {String content = 'important content'}) async {
    final notebook = await db.createNotebook('work');
    now += 1000;
    final note =
        await db.createNote(notebook.id, title: 't', content: content);
    now += 1000;
    final outcome = await engine.requestSync('seed');
    expect(outcome.ok, isTrue);
    return note.id;
  }

  Future<void> bumpRemoteUpdateAt(String noteId) async {
    final json = jsonDecode(utf8.decode(remote.objects['manifest.json']!))
        as Map<String, dynamic>;
    for (final item in (json['notes'] as List)) {
      final map = item as Map<String, dynamic>;
      if (map['id'] == noteId) {
        map['updateAt'] = (map['updateAt'] as int) + 5000;
      }
    }
    await remote.write('manifest.json', utf8.encode(jsonEncode(json)));
  }

  setUp(() {
    now = 1700000000000;
    remote = FakeRemoteStore();
    supportDir =
        Directory.systemTemp.createTempSync('onenote_loss_protect_test');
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
    supportDir.deleteSync(recursive: true);
  });

  test('保护默认开启, 显式关 0 才关闭', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    expect(ea.lossProtect, isTrue);
    await a.setSetting(AppDb.syncLossProtectKey, '0');
    await ea.reloadConfig();
    expect(ea.lossProtect, isFalse);
    await a.setSetting(AppDb.syncLossProtectKey, '1');
    await ea.reloadConfig();
    expect(ea.lossProtect, isTrue);
  });

  test('远端正文缺失保护开启不触碰本地笔记', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    final noteId = await seedNote(a, ea);

    remote.objects.remove(contentFileOf(noteId));
    await bumpRemoteUpdateAt(noteId);
    final outcome = await ea.requestSync('remote-body-loss');
    expect(outcome.ok, isTrue);
    final note = await a.findNote(noteId);
    expect(note, isNotNull);
    expect(note!.content, 'important content');
  });

  test('保护关闭远端正文缺失按空内容同步到本地', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    final noteId = await seedNote(a, ea);

    await a.setSetting(AppDb.syncLossProtectKey, '0');
    await ea.reloadConfig();
    remote.objects.remove(contentFileOf(noteId));
    await bumpRemoteUpdateAt(noteId);
    final outcome = await ea.requestSync('remote-body-loss-unprotected');
    expect(outcome.ok, isTrue);
    expect((await a.findNote(noteId))!.content, '');
  });

  test('新设备遇远端正文缺失本轮不建空笔记, 恢复后可拉取', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    final noteId = await seedNote(a, ea);
    final body = remote.objects.remove(contentFileOf(noteId))!;

    final b = await newDb('device-B');
    final eb = await engineFor(b);
    final outcome = await eb.requestSync('pull-with-missing-body');
    expect(outcome.ok, isTrue);
    expect(await b.listAllNotes(), isEmpty);

    await remote.write(contentFileOf(noteId), body);
    final retry = await eb.requestSync('pull-after-restore');
    expect(retry.ok, isTrue);
    expect((await b.findNote(noteId))!.content, 'important content');
  });

  test('保护开启空远端拒绝重建本地保持原样', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    await seedNote(a, ea);

    await remote.write('manifest.json', utf8.encode('{}'));
    final outcome = await ea.rebuildFromRemote();
    expect(outcome.error, contains('远端丢失保护'));
    expect(await a.listAllNotes(), hasLength(1));
    expect(await a.listNotebooks(), hasLength(1));
  });

  test('保护关闭空远端可重建清空本地', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    await seedNote(a, ea);

    await a.setSetting(AppDb.syncLossProtectKey, '0');
    await ea.reloadConfig();
    await remote.write('manifest.json', utf8.encode('{}'));
    final outcome = await ea.rebuildFromRemote();
    expect(outcome.error, isNull);
    expect(await a.listAllNotes(), isEmpty);
    expect(await a.listNotebooks(), isEmpty);
  });

  test('保护开启重建遇正文缺失先校验后拒绝不清库', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    final noteId = await seedNote(a, ea);
    now += 1000;
    final notebooks = await a.listNotebooks();
    final kept = await a.createNote(notebooks.first.id,
        title: 'kept', content: 'kept body');
    now += 1000;
    await ea.requestSync('seed-second');

    remote.objects.remove(contentFileOf(noteId));
    final outcome = await ea.rebuildFromRemote();
    expect(outcome.error, contains('正文缺失'));
    expect((await a.findNote(noteId))!.content, 'important content');
    expect((await a.findNote(kept.id))!.content, 'kept body');
  });

  test('保护关闭重建遇正文缺失按空内容继续', () async {
    final a = await newDb('device-A');
    final ea = await engineFor(a);
    final noteId = await seedNote(a, ea);
    now += 1000;
    final notebooks = await a.listNotebooks();
    final kept = await a.createNote(notebooks.first.id,
        title: 'kept', content: 'kept body');
    now += 1000;
    await ea.requestSync('seed-second');

    await a.setSetting(AppDb.syncLossProtectKey, '0');
    await ea.reloadConfig();
    remote.objects.remove(contentFileOf(noteId));
    final outcome = await ea.rebuildFromRemote();
    expect(outcome.error, isNull);
    expect((await a.findNote(noteId))!.content, '');
    expect((await a.findNote(kept.id))!.content, 'kept body');
  });

  testWidgets('同步设置页远端丢失保护开关关闭需确认开启即生效', (tester) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    dbs.add(db);
    final state = AppState(db);
    await tester.runAsync(() async {
      await state.init();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    });
    await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: SyncSettingsPage(state: state)));
    await tester.pumpAndSettle();

    final row = find.text('远端丢失保护');
    await tester.scrollUntilVisible(row, 120);
    await tester.pumpAndSettle();
    expect(find.text('开启'), findsOneWidget);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('关闭远端丢失保护'), findsOneWidget);
    await tester.tap(find.text('关闭保护'));
    await tester.pumpAndSettle();
    expect(state.sync.lossProtect, isFalse);
    expect(await db.getSetting(AppDb.syncLossProtectKey), '0');
    expect(find.text('关闭'), findsWidgets);

    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(state.sync.lossProtect, isTrue);
    expect(await db.getSetting(AppDb.syncLossProtectKey), '1');

    await tester.runAsync(() async {
      state.dispose();
      await db.close();
    });
    dbs.remove(db);
    await tester.pump(const Duration(milliseconds: 20));
  });
}