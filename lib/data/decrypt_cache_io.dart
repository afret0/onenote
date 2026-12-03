import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class DecryptCache {
  DecryptCache._(this.root);

  DecryptCache.forTest(this.root);

  final Directory root;

  static const defaultMaxBytes = 1024 * 1024 * 1024;
  static const folderPrefix = 'decrypt_cache';

  static Future<DecryptCache> open({String? spaceId}) async {
    final support = await getApplicationSupportDirectory();
    final folder = spaceId == null || spaceId.isEmpty
        ? folderPrefix
        : '${folderPrefix}_space_$spaceId';
    final root = Directory('${support.path}/$folder');
    root.createSync(recursive: true);
    return DecryptCache._(root);
  }

  File fileOf(String key) => File('${root.path}/$key');

  Future<Uint8List?> get(String key) async {
    final file = fileOf(key);
    if (!file.existsSync()) {
      return null;
    }
    final bytes = file.readAsBytesSync();
    file.setLastModifiedSync(DateTime.now());
    return bytes;
  }

  Future<bool> contains(String key) async => fileOf(key).existsSync();

  Future<void> put(String key, Uint8List bytes,
      {int maxBytes = defaultMaxBytes}) async {
    if (bytes.length > maxBytes) {
      developer.log(
          'skip, 单件解密附件超硬盘缓存上限不缓存, key: $key, size: ${bytes.length}, maxBytes: $maxBytes');
      return;
    }
    final file = fileOf(key);
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(bytes, flush: true);
    final entries = _entries();
    var total = 0;
    for (final e in entries) {
      total += e.size;
    }
    if (total <= maxBytes) {
      return;
    }
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    var removed = 0;
    for (final e in entries) {
      if (total <= maxBytes) {
        break;
      }
      e.file.deleteSync();
      total -= e.size;
      removed++;
    }
    developer.log(
        'done, 硬盘缓存超上限按最旧淘汰, maxBytes: $maxBytes, removed: $removed, remainBytes: $total');
  }

  Future<void> dropPrefix(String prefix) async {
    var removed = 0;
    for (final e in _entries()) {
      if (e.key.startsWith(prefix)) {
        e.file.deleteSync();
        removed++;
      }
    }
    if (removed > 0) {
      developer.log('done, 硬盘缓存按锁域清除, prefix: $prefix, removed: $removed');
    }
  }

  Future<void> wipeAll() async {
    if (root.existsSync()) {
      root.deleteSync(recursive: true);
    }
    root.createSync(recursive: true);
    developer.log('done, 硬盘解密缓存已清空, root: ${root.path}');
  }

  static Future<void> wipeAllCaches() async {
    final support = await getApplicationSupportDirectory();
    var removed = 0;
    for (final e in support.listSync()) {
      if (e is Directory &&
          e.uri.pathSegments.last.startsWith(folderPrefix)) {
        e.deleteSync(recursive: true);
        removed++;
      }
    }
    developer.log('done, 全部硬盘解密缓存已清空(退出/启动残留), dirs: $removed');
  }

  List<_Entry> _entries() {
    final out = <_Entry>[];
    if (!root.existsSync()) {
      return out;
    }
    for (final e in root.listSync(recursive: true)) {
      if (e is! File) {
        continue;
      }
      final stat = e.statSync();
      out.add(_Entry(
          e,
          e.path.substring(root.path.length + 1),
          stat.size,
          stat.modified));
    }
    return out;
  }
}

class _Entry {
  _Entry(this.file, this.key, this.size, this.modified);

  final File file;
  final String key;
  final int size;
  final DateTime modified;
}