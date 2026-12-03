import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/decrypt_cache_io.dart';

void main() {
  late Directory dir;
  late DecryptCache cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('onenote_decrypt_cache_test');
    cache = DecryptCache.forTest(dir);
  });

  tearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  Uint8List bytes(int n, int fill) =>
      Uint8List.fromList(List.generate(n, (i) => fill));

  test('写入读回与命中判定', () async {
    const key = 'enc/notebook_nb1/aaa';
    expect(await cache.contains(key), isFalse);
    await cache.put(key, bytes(64, 1));
    expect(await cache.contains(key), isTrue);
    expect(await cache.get(key), bytes(64, 1));
    expect(await cache.get('enc/notebook_nb1/bbb'), isNull);
  });

  test('单件超上限不缓存', () async {
    const key = 'enc/note_nb2/aaa';
    await cache.put(key, bytes(64, 1), maxBytes: 32);
    expect(await cache.contains(key), isFalse);
  });

  test('超上限按最旧淘汰, 命中会续期', () async {
    const a = 'enc/notebook_nb1/aaa';
    const b = 'enc/notebook_nb1/bbb';
    const c = 'enc/notebook_nb1/ccc';
    await cache.put(a, bytes(64, 1), maxBytes: 128);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await cache.put(b, bytes(64, 2), maxBytes: 128);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(await cache.get(a), bytes(64, 1));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await cache.put(c, bytes(64, 3), maxBytes: 128);
    expect(await cache.contains(a), isTrue);
    expect(await cache.contains(b), isFalse);
    expect(await cache.contains(c), isTrue);
  });

  test('按锁域前缀清除只动该域', () async {
    const a = 'enc/notebook_nb1/aaa';
    const b = 'enc/note_nb2/bbb';
    await cache.put(a, bytes(8, 1));
    await cache.put(b, bytes(8, 2));
    await cache.dropPrefix('enc/notebook_nb1/');
    expect(await cache.contains(a), isFalse);
    expect(await cache.contains(b), isTrue);
  });

  test('wipeAll 清空全部缓存', () async {
    await cache.put('enc/notebook_nb1/aaa', bytes(8, 1));
    await cache.put('enc/note_nb2/bbb', bytes(8, 2));
    await cache.wipeAll();
    expect(await cache.contains('enc/notebook_nb1/aaa'), isFalse);
    expect(await cache.contains('enc/note_nb2/bbb'), isFalse);
    await cache.put('enc/note_nb2/ccc', bytes(8, 3));
    expect(await cache.contains('enc/note_nb2/ccc'), isTrue);
  });
}