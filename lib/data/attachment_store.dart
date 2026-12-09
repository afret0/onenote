import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class AttachmentTooLargeException implements Exception {
  AttachmentTooLargeException(this.sizeBytes);

  final int sizeBytes;

  @override
  String toString() => 'attachment exceeds size cap: $sizeBytes bytes';
}

class AttachmentStore {
  AttachmentStore._(this.root);

  AttachmentStore.forTest(this.root);

  final Directory root;

  static final RegExp _idFileName = RegExp(r'^[0-9a-f]{64}$');

  static const maxAttachmentBytes = 20 * 1024 * 1024;
  static const gcGraceMs = 10 * 60 * 1000;
  static const scheme = 'onenote-asset';
  static const encPrefix = 'enc/';

  static const _isolateThresholdBytes = 32 * 1024;

  static bool get _useIsolate =>
      !kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST');

  static Future<String> contentIdAsync(Uint8List bytes) {
    if (!_useIsolate || bytes.length < _isolateThresholdBytes) {
      return Future.value(sha256.convert(mhtmlDedupeBytes(bytes)).toString());
    }
    return Isolate.run(
        () => sha256.convert(mhtmlDedupeBytes(bytes)).toString());
  }

  static Future<String> contentHashAsync(Uint8List bytes) {
    if (!_useIsolate || bytes.length < _isolateThresholdBytes) {
      return Future.value(sha256.convert(bytes).toString());
    }
    return Isolate.run(() => sha256.convert(bytes).toString());
  }

  static Future<Map<String, String>> contentHashesAsync(
      Map<String, Uint8List> blocks) {
    final total = blocks.values.fold<int>(0, (sum, b) => sum + b.length);
    if (!_useIsolate || total < _isolateThresholdBytes) {
      return Future.value({
        for (final e in blocks.entries)
          e.key: sha256.convert(e.value).toString(),
      });
    }
    return Isolate.run(() => {
          for (final e in blocks.entries)
            e.key: sha256.convert(e.value).toString(),
        });
  }

  static final RegExp refPattern =
      RegExp(r'onenote-asset://([0-9a-f]{64})');

  static const _mhtmlMagic = 'From: <Saved by Blink>';
  static final RegExp _mhtmlBoundary = RegExp(
      r'boundary="----MultipartBoundary--([A-Za-z0-9]+)----"');
  static final RegExp _mhtmlCid = RegExp(
      r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}@mhtml\.blink');
  static final RegExp _mhtmlDate = RegExp(r'^Date:.*$', multiLine: true);

  static Uint8List mhtmlDedupeBytes(Uint8List bytes) {
    if (bytes.length < _mhtmlMagic.length ||
        latin1.decode(bytes.sublist(0, _mhtmlMagic.length)) != _mhtmlMagic) {
      return bytes;
    }
    var text = latin1.decode(bytes).replaceFirst(_mhtmlDate, 'Date:');
    text = text.replaceAll('=\r\n', '').replaceAll('=\n', '');
    final boundary = _mhtmlBoundary.firstMatch(text);
    if (boundary != null) {
      text = text.replaceAll(boundary.group(1)!, 'MultipartBoundary');
    }
    text = text.replaceAll(_mhtmlCid, '@mhtml.blink');
    developer.log('hit, MHTML 附件去重键归一, size: ${bytes.length}');
    return Uint8List.fromList(latin1.encode(text));
  }

  static Future<AttachmentStore> open({String? spaceId}) async {
    if (kIsWeb) {
      throw UnsupportedError('attachment storage is not available on web yet');
    }
    final support = await getApplicationSupportDirectory();
    final folder = spaceId == null || spaceId.isEmpty
        ? 'attachments'
        : 'attachments_space_$spaceId';
    final root = Directory('${support.path}/$folder');
    await root.create(recursive: true);
    return AttachmentStore._(root);
  }

  static Set<String> referencedIds(String content) =>
      refPattern.allMatches(content).map((m) => m.group(1)!).toSet();

  static String imageMarkdown(String id, String name) => '![$name]($scheme://$id)';

  static String fileMarkdown(String id, String name) => '[$name]($scheme://$id)';

  File fileOf(String id) => File('${root.path}/$id');

  File keyFileOf(String key) => File('${root.path}/$key');

  Future<void> saveRaw(String key, Uint8List bytes, String name) async {
    final file = keyFileOf(key);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    if (name.isNotEmpty) {
      await File('${file.path}.name').writeAsString(name, flush: true);
    }
    developer.log('done, 命名空间附件已落盘, key: $key, size: ${bytes.length}');
  }

  Future<Uint8List?> readKey(String key) async {
    final file = keyFileOf(key);
    if (await file.exists()) {
      return file.readAsBytes();
    }
    developer.log('skip, 命名空间附件不存在, key: $key');
    return null;
  }

  Future<String?> nameOfKey(String key) async {
    final meta = File('${keyFileOf(key).path}.name');
    if (await meta.exists()) {
      return meta.readAsString();
    }
    return null;
  }

  Future<void> deleteKey(String key) async {
    final file = keyFileOf(key);
    if (await file.exists()) {
      await file.delete();
    }
    final meta = File('${file.path}.name');
    if (await meta.exists()) {
      await meta.delete();
    }
  }

  Future<void> deleteScope(String scope) async {
    final dir =
        Directory('${root.path}/$encPrefix${scope.replaceAll(':', '_')}');
    if (await dir.exists()) {
      await dir.delete(recursive: true);
      developer.log('done, 加密附件命名空间已删除, scope: $scope');
    }
  }

  Future<List<String>> listKeys() async {
    final keys = await listIds();
    final encRoot = Directory('${root.path}/enc');
    if (await encRoot.exists()) {
      await for (final scopeDir in encRoot.list()) {
        if (scopeDir is! Directory) {
          continue;
        }
        final dirName =
            scopeDir.uri.pathSegments.where((s) => s.isNotEmpty).last;
        await for (final entity in scopeDir.list()) {
          if (entity is File) {
            final name = entity.uri.pathSegments.last;
            if (_idFileName.hasMatch(name)) {
              keys.add('$encPrefix$dirName/$name');
            }
          }
        }
      }
    }
    return keys;
  }

  Future<String> save(Uint8List bytes, String name) async {
    if (bytes.length > maxAttachmentBytes) {
      final err = AttachmentTooLargeException(bytes.length);
      developer.log('fail, 附件超过大小上限, name: $name, size: ${bytes.length}, cap: $maxAttachmentBytes, err: $err');
      throw err;
    }
    final id = await contentIdAsync(bytes);
    final file = fileOf(id);
    if (await file.exists()) {
      developer.log('hit, 附件内容已存在复用去重, id: $id, name: $name, size: ${bytes.length}');
      return id;
    }
    await file.writeAsBytes(bytes, flush: true);
    await File('${root.path}/$id.name').writeAsString(name, flush: true);
    developer.log('done, 附件已落盘, id: $id, name: $name, size: ${bytes.length}');
    return id;
  }

  Future<String?> nameOf(String id) async {
    final meta = File('${root.path}/$id.name');
    if (await meta.exists()) {
      return meta.readAsString();
    }
    return null;
  }

  Future<Uint8List?> read(String id) async {
    final file = fileOf(id);
    if (await file.exists()) {
      return file.readAsBytes();
    }
    developer.log('skip, 附件文件不存在, id: $id');
    return null;
  }

  Future<void> delete(String id) async {
    final file = fileOf(id);
    if (await file.exists()) {
      await file.delete();
    }
    final meta = File('${root.path}/$id.name');
    if (await meta.exists()) {
      await meta.delete();
    }
  }

  Future<List<String>> listIds() async {
    final ids = <String>[];
    await for (final entity in root.list()) {
      if (entity is File) {
        final name = entity.uri.pathSegments.last;
        if (_idFileName.hasMatch(name)) {
          ids.add(name);
        }
      }
    }
    return ids;
  }

  Future<int> purgeUnreferenced(Set<String> referenced) async {
    var removed = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final key in await listKeys()) {
      if (referenced.contains(key)) {
        continue;
      }
      final age =
          now - (await keyFileOf(key).lastModified()).millisecondsSinceEpoch;
      if (age < gcGraceMs) {
        developer.log('skip, 孤儿附件在宽限期内不清理, key: $key, ageMs: $age, graceMs: $gcGraceMs');
        continue;
      }
      await deleteKey(key);
      removed++;
      developer.log('done, 孤儿附件已清理, key: $key, ageMs: $age');
    }
    developer.log('done, 附件清理完成, removed: $removed, referencedCount: ${referenced.length}');
    return removed;
  }
}