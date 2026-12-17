import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/container_migration.dart';

void main() {
  late Directory root;
  late Directory documents;
  late Directory containerDocs;
  late Directory containerSupport;
  late Directory newSupport;

  setUp(() {
    root = Directory.systemTemp.createTempSync('container_migration_test_');
    documents = Directory('${root.path}/Documents')..createSync(recursive: true);
    containerDocs = Directory('${root.path}/old/Documents')
      ..createSync(recursive: true);
    containerSupport = Directory(
        '${root.path}/old/Library/Application Support/com.afreto.onenote')
      ..createSync(recursive: true);
    newSupport = Directory(
        '${root.path}/new/Application Support/com.afreto.onenote');
  });

  tearDown(() => root.deleteSync(recursive: true));

  void seedDocuments() {
    File('${documents.path}/onenote.sqlite').writeAsStringSync('db-main');
    File('${documents.path}/onenote.sqlite-wal').writeAsStringSync('wal');
    File('${documents.path}/onenote_space_abc.sqlite')
        .writeAsStringSync('db-space');
    File('${documents.path}/unrelated.txt').writeAsStringSync('user-file');
  }

  void seedContainer() {
    File('${containerDocs.path}/onenote.sqlite').writeAsStringSync('old-db');
    Directory('${containerSupport.path}/attachments').createSync();
    File('${containerSupport.path}/attachments/aa').writeAsStringSync('asset-a');
    File('${containerSupport.path}/attachments/aa.name')
        .writeAsStringSync('a.png');
    Directory('${containerSupport.path}/attachments_space_abc').createSync();
    File('${containerSupport.path}/attachments_space_abc/bb')
        .writeAsStringSync('asset-b');
    Directory('${containerSupport.path}/fonts').createSync();
    File('${containerSupport.path}/fonts/f.ttf').writeAsStringSync('font');
    Directory('${containerSupport.path}/misc').createSync();
    File('${containerSupport.path}/misc/keep-out').writeAsStringSync('x');
  }

  Future<void> migrate() => migrateMacData(
        documents: documents,
        containerDocs: containerDocs,
        containerSupport: containerSupport,
        newSupport: newSupport,
      );

  test('文稿库优先于容器, 迁到 Application Support, 不带无关文件, 旧库保留', () async {
    seedDocuments();
    seedContainer();
    await migrate();
    expect(
        File('${newSupport.path}/onenote.sqlite').readAsStringSync(), 'db-main');
    expect(
        File('${newSupport.path}/onenote.sqlite-wal').readAsStringSync(), 'wal');
    expect(
        File('${newSupport.path}/onenote_space_abc.sqlite').existsSync(), isTrue);
    expect(File('${newSupport.path}/unrelated.txt').existsSync(), isFalse);
    expect(
        File('${newSupport.path}/attachments/aa').readAsStringSync(), 'asset-a');
    expect(File('${newSupport.path}/attachments/aa.name').existsSync(), isTrue);
    expect(
        File('${newSupport.path}/attachments_space_abc/bb').readAsStringSync(),
        'asset-b');
    expect(File('${newSupport.path}/fonts/f.ttf').readAsStringSync(), 'font');
    expect(Directory('${newSupport.path}/misc').existsSync(), isFalse);
    expect(File('${documents.path}/onenote.sqlite').existsSync(), isTrue);
    expect(File('${containerDocs.path}/onenote.sqlite').existsSync(), isTrue);
  });

  test('文稿无库时回退容器库', () async {
    seedContainer();
    await migrate();
    expect(
        File('${newSupport.path}/onenote.sqlite').readAsStringSync(), 'old-db');
    expect(File('${newSupport.path}/attachments/aa').existsSync(), isTrue);
  });

  test('文稿目录不可读(未授权)时回退容器库', () async {
    seedDocuments();
    seedContainer();
    Process.runSync('chmod', ['000', documents.path]);
    addTearDown(() => Process.runSync('chmod', ['755', documents.path]));
    await migrate();
    expect(
        File('${newSupport.path}/onenote.sqlite').readAsStringSync(), 'old-db');
  });

  test('新位置已有真库则整体跳过不覆盖', () async {
    seedDocuments();
    seedContainer();
    newSupport.createSync(recursive: true);
    File('${newSupport.path}/onenote.sqlite').writeAsStringSync('newer-db');
    await migrate();
    expect(File('${newSupport.path}/onenote.sqlite').readAsStringSync(),
        'newer-db');
    expect(File('${newSupport.path}/attachments/aa').existsSync(), isFalse);
  });

  test('新位置 0 字节库不算已迁移, 照常覆盖', () async {
    seedDocuments();
    newSupport.createSync(recursive: true);
    File('${newSupport.path}/onenote.sqlite').writeAsStringSync('');
    await migrate();
    expect(
        File('${newSupport.path}/onenote.sqlite').readAsStringSync(), 'db-main');
  });

  test('重复跑幂等, 已存在目标不覆盖', () async {
    seedDocuments();
    await migrate();
    File('${newSupport.path}/onenote.sqlite').writeAsStringSync('edited-after');
    File('${documents.path}/onenote.sqlite').writeAsStringSync('stale-old');
    await migrate();
    expect(File('${newSupport.path}/onenote.sqlite').readAsStringSync(),
        'edited-after');
  });

  test('两处都无库不建库, 容器附件字体仍迁移', () async {
    seedContainer();
    File('${containerDocs.path}/onenote.sqlite').deleteSync();
    await migrate();
    expect(File('${newSupport.path}/onenote.sqlite').existsSync(), isFalse);
    expect(File('${newSupport.path}/attachments/aa').existsSync(), isTrue);
  });

  test('源目录都不存在直接返回', () async {
    await migrateMacData(
        documents: Directory('${root.path}/absent'),
        containerDocs: Directory('${root.path}/absent2'),
        containerSupport: Directory('${root.path}/absent3'),
        newSupport: newSupport);
    expect(newSupport.existsSync(), isFalse);
  });
}