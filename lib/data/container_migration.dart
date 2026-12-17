import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

const legacyMacContainerData =
    'Library/Containers/com.afreto.onenote/Data';

Future<void> migrateLegacyMacContainer() async {
  if (kIsWeb || !Platform.isMacOS) return;
  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) return;
  try {
    final oldData = Directory('$home/$legacyMacContainerData');
    final documents = await getApplicationDocumentsDirectory();
    final newSupport = await getApplicationSupportDirectory();
    await migrateMacData(
      documents: documents,
      containerDocs: Directory('${oldData.path}/Documents'),
      containerSupport: Directory(
          '${oldData.path}/Library/Application Support/com.afreto.onenote'),
      newSupport: newSupport,
    );
  } catch (e) {
    developer.log('fail, 旧数据迁移失败(不阻塞启动), err: $e');
  }
}

Future<void> migrateMacData({
  required Directory documents,
  required Directory containerDocs,
  required Directory containerSupport,
  required Directory newSupport,
}) async {
  if (_hasRealDb(newSupport)) {
    developer.log('skip, 新位置已有数据库, 不再迁移, path: ${newSupport.path}');
    return;
  }
  final source = _dbSource(documents) ?? _dbSource(containerDocs);
  var dbCount = 0;
  if (source != null) {
    newSupport.createSync(recursive: true);
    for (final e in source.listSync()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      if (!name.startsWith('onenote') || !name.contains('.sqlite')) continue;
      final target = File('${newSupport.path}/$name');
      if (target.existsSync() && target.lengthSync() > 0) continue;
      e.copySync(target.path);
      dbCount++;
    }
  }
  var supportCount = 0;
  if (containerSupport.existsSync()) {
    newSupport.createSync(recursive: true);
    for (final e in containerSupport.listSync()) {
      final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!name.startsWith('attachments') && name != 'fonts') continue;
      final targetPath = '${newSupport.path}/$name';
      if (FileSystemEntity.typeSync(targetPath) != FileSystemEntityType.notFound) {
        continue;
      }
      supportCount += _copyEntity(e, targetPath);
    }
  }
  developer.log(
      'done, 旧数据已迁移(旧库保留可回退), dbFiles: $dbCount, supportEntries: $supportCount');
}

bool _hasRealDb(Directory dir) {
  final f = File('${dir.path}/onenote.sqlite');
  return f.existsSync() && f.lengthSync() > 0;
}

Directory? _dbSource(Directory dir) {
  if (!dir.existsSync()) return null;
  try {
    final has = dir.listSync().any((e) =>
        e is File &&
        e.uri.pathSegments.last.startsWith('onenote') &&
        e.uri.pathSegments.last.contains('.sqlite'));
    return has ? dir : null;
  } on FileSystemException catch (e) {
    developer.log(
        'fail, 旧库目录不可读(可能未授权文稿访问), path: ${dir.path}, err: $e');
    return null;
  }
}

int _copyEntity(FileSystemEntity entity, String targetPath) {
  if (entity is File) {
    entity.copySync(targetPath);
    return 1;
  }
  if (entity is Directory) {
    Directory(targetPath).createSync(recursive: true);
    var count = 0;
    for (final child in entity.listSync()) {
      final name = child.uri.pathSegments.where((s) => s.isNotEmpty).last;
      count += _copyEntity(child, '$targetPath/$name');
    }
    return count;
  }
  return 0;
}