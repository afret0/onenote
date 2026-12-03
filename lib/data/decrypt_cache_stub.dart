import 'package:flutter/foundation.dart';

class DecryptCache {
  DecryptCache._();

  static const defaultMaxBytes = 1024 * 1024 * 1024;
  static const folderPrefix = 'decrypt_cache';

  static Future<DecryptCache> open({String? spaceId}) async =>
      DecryptCache._();

  Future<Uint8List?> get(String key) async => null;

  Future<bool> contains(String key) async => false;

  Future<void> put(String key, Uint8List bytes,
      {int maxBytes = defaultMaxBytes}) async {}

  Future<void> dropPrefix(String prefix) async {}

  Future<void> wipeAll() async {}

  static Future<void> wipeAllCaches() async {}
}