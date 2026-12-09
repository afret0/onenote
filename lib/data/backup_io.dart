import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

class BackupStore {
  BackupStore._(this._support, this._dir, this._clock);

  @visibleForTesting
  BackupStore.forTest(Directory support, Directory dir,
      {DateTime Function()? clock})
      : _support = support,
        _dir = dir,
        _clock = clock ?? DateTime.now;

  static const keepCount = 5;
  static const _prefix = 'onenote_backup_';

  final Directory _support;
  final Directory _dir;
  final DateTime Function() _clock;

  static Future<BackupStore?> open({DateTime Function()? clock}) async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/backups');
    await dir.create(recursive: true);
    return BackupStore._(support, dir, clock ?? DateTime.now);
  }

  String get directoryPath => _dir.path;

  List<File> existing() {
    if (!_dir.existsSync()) {
      return [];
    }
    final files = _dir
        .listSync()
        .whereType<File>()
        .where((f) =>
            _baseName(f.path).startsWith(_prefix) &&
            f.path.endsWith('.zip'))
        .toList()
      ..sort((a, b) => _baseName(b.path).compareTo(_baseName(a.path)));
    return files;
  }

  Future<File?> runDaily() async {
    final now = _clock();
    final stamp = _dateStamp(now);
    final files = existing();
    if (files.isNotEmpty &&
        _baseName(files.first.path).startsWith('$_prefix$stamp')) {
      return null;
    }
    return create();
  }

  Future<File?> create() async {
    final entries = _support.listSync();
    final dbFiles = entries
        .whereType<File>()
        .where((f) =>
            _baseName(f.path).startsWith('onenote') &&
            f.path.endsWith('.sqlite'))
        .toList();
    final assetDirs = entries
        .whereType<Directory>()
        .where((d) => _baseName(d.path).startsWith('attachments'))
        .toList();
    if (dbFiles.isEmpty && assetDirs.isEmpty) {
      developer.log('skip, 无可备份数据, support: ${_support.path}');
      return null;
    }
    await _dir.create(recursive: true);
    final staging = await Directory.systemTemp.createTemp('onenote_backup_');
    final now = _clock();
    final name =
        '$_prefix${_dateStamp(now)}_${_timeStamp(now)}.zip';
    final outPath = '${_dir.path}/$name';
    final dbPaths = [for (final f in dbFiles) f.path];
    final assetPaths = [for (final d in assetDirs) d.path];
    final stagingPath = staging.path;
    try {
      if (Platform.environment.containsKey('FLUTTER_TEST')) {
        _buildBackup(dbPaths, assetPaths, stagingPath, outPath);
      } else {
        await Isolate.run(
            () => _buildBackup(dbPaths, assetPaths, stagingPath, outPath));
      }
      _prune();
      developer.log(
          'done, 备份完成, file: $name, dbCount: ${dbFiles.length}, assetDirCount: ${assetDirs.length}');
      return File(outPath);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  static void _buildBackup(List<String> dbPaths, List<String> assetDirPaths,
      String stagingPath, String outPath) {
    final archive = Archive();
    for (final dbPath in dbPaths) {
      final name = _baseName(dbPath);
      final snapshot = File('$stagingPath/$name');
      final conn = sqlite3.open(dbPath, mode: OpenMode.readOnly);
      try {
        conn.execute(
            "VACUUM INTO '${snapshot.path.replaceAll("'", "''")}'");
      } finally {
        conn.close();
      }
      archive.addFile(ArchiveFile.bytes('db/$name', snapshot.readAsBytesSync()));
    }
    for (final dirPath in assetDirPaths) {
      final dirName = _baseName(dirPath);
      for (final entity in Directory(dirPath).listSync(recursive: true)) {
        if (entity is! File) {
          continue;
        }
        final rel = entity.path.substring(dirPath.length + 1).replaceAll('\\', '/');
        archive.addFile(
            ArchiveFile.bytes('$dirName/$rel', entity.readAsBytesSync()));
      }
    }
    File(outPath).writeAsBytesSync(ZipEncoder().encode(archive), flush: true);
  }

  void _prune() {
    final files = existing();
    for (final file in files.skip(keepCount)) {
      file.deleteSync();
      developer.log('done, 清理过期备份, file: ${_baseName(file.path)}');
    }
  }

  static String _baseName(String path) =>
      path.split(Platform.pathSeparator).last;

  static String _dateStamp(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}'
      '${t.month.toString().padLeft(2, '0')}'
      '${t.day.toString().padLeft(2, '0')}';

  static String _timeStamp(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}'
      '${t.minute.toString().padLeft(2, '0')}'
      '${t.second.toString().padLeft(2, '0')}';
}