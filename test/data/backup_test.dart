import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/backup_io.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Directory support;
  late Directory backups;
  var now = DateTime(2026, 12, 2, 9, 0, 0);

  setUp(() {
    support = Directory.systemTemp.createTempSync('onenote_backup_support_');
    backups = Directory.systemTemp.createTempSync('onenote_backup_out_');
    now = DateTime(2026, 12, 2, 9, 0, 0);
  });

  tearDown(() {
    support.deleteSync(recursive: true);
    backups.deleteSync(recursive: true);
  });

  void seedDb(String name) {
    final db = sqlite3.open('${support.path}/$name');
    db.execute('CREATE TABLE t (v TEXT)');
    db.execute("INSERT INTO t VALUES ('hello')");
    db.close();
  }

  BackupStore store() =>
      BackupStore.forTest(support, backups, clock: () => now);

  test('create zips database snapshot and attachments', () async {
    seedDb('onenote.sqlite');
    seedDb('onenote_space_abc.sqlite');
    final assets = Directory('${support.path}/attachments')
      ..createSync();
    File('${assets.path}/deadbeef').writeAsBytesSync([1, 2, 3]);

    final file = await store().create();
    expect(file, isNotNull);
    final archive = ZipDecoder().decodeBytes(file!.readAsBytesSync());
    final names = archive.files.map((f) => f.name).toSet();
    expect(names, containsAll(['db/onenote.sqlite', 'db/onenote_space_abc.sqlite', 'attachments/deadbeef']));

    final snapshot = archive.files.firstWhere((f) => f.name == 'db/onenote.sqlite');
    final tmp = File('${backups.path}/snapshot.sqlite');
    tmp.writeAsBytesSync(snapshot.content as List<int>);
    final db = sqlite3.open(tmp.path, mode: OpenMode.readOnly);
    expect(db.select('SELECT v FROM t').single['v'], 'hello');
    db.close();
  });

  test('runDaily creates once per day and prunes to five', () async {
    seedDb('onenote.sqlite');
    final s = store();
    for (var i = 0; i < 6; i++) {
      now = DateTime(2026, 12, 2 + i, 9, 0, 0);
      expect(await s.runDaily(), isNotNull);
      expect(await s.runDaily(), isNull);
    }
    final files = s.existing();
    expect(files, hasLength(BackupStore.keepCount));
    expect(files.first.path, contains('20261207'));
    expect(files.last.path, contains('20261203'));
  });

  test('empty support directory produces no backup', () async {
    expect(await store().create(), isNull);
    expect(await store().runDaily(), isNull);
  });
}