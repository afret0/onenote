import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/content_cipher.dart';

void main() {
  const saltB64 = 'c2FsdC1mb3ItdGVzdC0xMjM0NTY=';
  final key = ContentCipher.deriveKey('密码-pass', saltB64);

  test('deriveKey 同密码同盐确定性, 换盐换密码即不同', () {
    expect(ContentCipher.deriveKey('密码-pass', saltB64), key);
    expect(ContentCipher.deriveKey('other', saltB64), isNot(key));
    expect(
        ContentCipher.deriveKey(
            '密码-pass', base64Encode(utf8.encode('another-salt'))),
        isNot(key));
    expect(key.length, 32);
  });

  test('文本信封往返一致且带锁域标识', () {
    const plain = '# 标题\n\n正文 with markdown [x] 与链接 <https://a.b>\n';
    const scope = 'notebook:nb-1';
    final sealed = ContentCipher.encrypt(plain, scope, key);
    expect(ContentCipher.isEncrypted(sealed), isTrue);
    expect(sealed.startsWith(ContentCipher.prefix), isTrue);
    expect(ContentCipher.scopeOf(sealed), scope);
    expect(ContentCipher.decrypt(sealed, key), plain);
    expect(ContentCipher.isEncrypted(plain), isFalse);
    expect(ContentCipher.scopeOf(plain), isNull);
  });

  test('空正文信封可往返解密(空笔记上锁后仍能解锁)', () {
    const scope = 'notebook:nb-empty';
    final sealed = ContentCipher.encrypt('', scope, key);
    expect(ContentCipher.isEncrypted(sealed), isTrue);
    expect(ContentCipher.scopeOf(sealed), scope);
    expect(ContentCipher.decrypt(sealed, key), '');
    final wrong = ContentCipher.deriveKey('wrong', saltB64);
    expect(() => ContentCipher.decrypt(sealed, wrong),
        throwsA(isA<ContentCipherException>()));
  });

  test('空字节载荷可往返解密且错误密钥拒绝', () {
    final sealed = ContentCipher.encryptBytes(Uint8List(0), key);
    expect(sealed.length, 28);
    expect(ContentCipher.decryptBytes(sealed, key), isEmpty);
    final wrong = ContentCipher.deriveKey('wrong', saltB64);
    expect(() => ContentCipher.decryptBytes(sealed, wrong),
        throwsA(isA<ContentCipherException>()));
  });

  test('异步变体大小载荷往返一致且错误密钥拒绝', () async {
    const scope = 'notebook:nb-async';
    final big = '字' * 40000;
    final bigSealed = await ContentCipher.encryptAsync(big, scope, key);
    expect(ContentCipher.scopeOf(bigSealed), scope);
    expect(await ContentCipher.decryptAsync(bigSealed, key), big);
    final smallSealed =
        await ContentCipher.encryptAsync('small', 'note:n1', key);
    expect(await ContentCipher.decryptAsync(smallSealed, key), 'small');
    final bytes = Uint8List(40000);
    final sealedBytes = await ContentCipher.encryptBytesAsync(bytes, key);
    expect(await ContentCipher.decryptBytesAsync(sealedBytes, key), bytes);
    final smallBytes = await ContentCipher.encryptBytesAsync(
        Uint8List.fromList([1, 2, 3]), key);
    expect(await ContentCipher.decryptBytesAsync(smallBytes, key), [1, 2, 3]);
    final wrong = ContentCipher.deriveKey('wrong', saltB64);
    expect(() async => await ContentCipher.decryptAsync(bigSealed, wrong),
        throwsA(isA<ContentCipherException>()));
    expect(
        () async => await ContentCipher.decryptBytesAsync(sealedBytes, wrong),
        throwsA(isA<ContentCipherException>()));
  });

  test('同一明文两次加密信封不同(随机 nonce)', () {
    final a = ContentCipher.encrypt('same', 'note:n1', key);
    final b = ContentCipher.encrypt('same', 'note:n1', key);
    expect(a, isNot(b));
    expect(ContentCipher.decrypt(a, key), 'same');
    expect(ContentCipher.decrypt(b, key), 'same');
  });

  test('错误密钥与篡改密文都拒绝', () {
    final sealed = ContentCipher.encrypt('secret', 'note:n1', key);
    final wrong = ContentCipher.deriveKey('wrong', saltB64);
    expect(() => ContentCipher.decrypt(sealed, wrong),
        throwsA(isA<ContentCipherException>()));
    final parts = sealed.split(':');
    final body = base64Decode(parts.last);
    body[body.length ~/ 2] ^= 0xFF;
    final tampered =
        '${parts.sublist(0, parts.length - 1).join(':')}:${base64Encode(body)}';
    expect(() => ContentCipher.decrypt(tampered, key),
        throwsA(isA<ContentCipherException>()));
  });

  test('字节加解密往返与错误密钥拒绝', () {
    final plain = Uint8List.fromList(List.generate(1024, (i) => i % 256));
    final sealed = ContentCipher.encryptBytes(plain, key);
    expect(ContentCipher.decryptBytes(sealed, key), plain);
    final wrong = ContentCipher.deriveKey('wrong', saltB64);
    expect(() => ContentCipher.decryptBytes(sealed, wrong),
        throwsA(isA<ContentCipherException>()));
  });

  test('scopeDir 把冒号换成下划线', () {
    expect(ContentCipher.scopeDir('notebook:abc'), 'notebook_abc');
    expect(ContentCipher.scopeDir('note:xyz'), 'note_xyz');
    expect(ContentCipher.notebookScope('abc'), 'notebook:abc');
    expect(ContentCipher.noteScope('xyz'), 'note:xyz');
  });
}