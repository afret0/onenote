import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/sync/sync_engine.dart';
import 'package:onenote/sync/sync_manifest.dart';

import '../sync/fake_remote_store.dart';

void main() {
  late FakeRemoteStore remote;
  var now = 1700000000000;
  final engines = <SyncEngine>[];
  final dbs = <AppDb>[];

  Future<(AppDb, SyncEngine)> newDevice(String name) async {
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    await db.setSetting(AppDb.syncDeviceNameKey, name);
    final engine = SyncEngine(db, storeOverride: remote);
    await engine.init();
    dbs.add(db);
    engines.add(engine);
    return (db, engine);
  }

  setUp(() {
    now = 1700000000000;
    remote = FakeRemoteStore();
  });

  tearDown(() async {
    for (final engine in engines) {
      engine.dispose();
    }
    for (final db in dbs) {
      await db.close();
    }
    engines.clear();
    dbs.clear();
  });

  test('博客类型随 manifest 同步到另一台设备', () async {
    final (aDb, a) = await newDevice('device-A');
    final (bDb, b) = await newDevice('device-B');
    final nb = await aDb.createNotebook('博客本');
    now += 1000;
    await aDb.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    expect((await a.requestSync('a-set-blog')).ok, isTrue);
    expect((await b.requestSync('b-pull')).ok, isTrue);
    final pulled = (await bDb.listNotebooks()).single;
    expect(pulled.id, nb.id);
    expect(pulled.type, AppDb.notebookTypeBlog);

    final manifest =
        SyncManifest.decode(utf8.decode(remote.objects['manifest.json']!));
    expect(manifest.notebooks.values.single.type, AppDb.notebookTypeBlog);
  });

  test('改回普通也传播, 普通本 manifest 不写 type 字段', () async {
    final (aDb, a) = await newDevice('device-A');
    final (bDb, b) = await newDevice('device-B');
    final nb = await aDb.createNotebook('本');
    now += 1000;
    await aDb.setNotebookType(nb.id, AppDb.notebookTypeBlog);
    await a.requestSync('a-blog');
    await b.requestSync('b-blog');
    now += 1000;
    await bDb.setNotebookType(nb.id, AppDb.notebookTypeNormal);
    expect((await b.requestSync('b-normal')).ok, isTrue);
    expect((await a.requestSync('a-pull-normal')).ok, isTrue);
    expect((await aDb.listNotebooks()).single.type, AppDb.notebookTypeNormal);

    final raw = jsonDecode(utf8.decode(remote.objects['manifest.json']!))
        as Map<String, dynamic>;
    final notebookJson = (raw['notebooks'] as List).single as Map;
    expect(notebookJson.containsKey('type'), isFalse);
  });

  test('旧设备 manifest 无 type 字段按普通解析', () {
    final notebook = RemoteNotebook.fromJson({
      'id': 'n1',
      'name': '旧本',
      'createAt': 1,
      'updateAt': 1,
    });
    expect(notebook.type, AppDb.notebookTypeNormal);
    expect(notebook.toJson().containsKey('type'), isFalse);
  });
}