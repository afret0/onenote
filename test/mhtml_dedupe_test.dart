import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/attachment_store.dart';

Uint8List _mhtml({
  required String date,
  required String boundary,
  required String cssId,
  String body = 'hello world',
}) {
  final split = '${cssId.substring(0, 13)}=\r\n${cssId.substring(13)}';
  final lines = [
    'From: <Saved by Blink>',
    'Snapshot-Content-Location: https://example.com/',
    'Subject: =?utf-8?Q?hello=E4=B8=96=E7=95=8C?=',
    'Date: $date',
    'MIME-Version: 1.0',
    'Content-Type: multipart/related;',
    '\ttype="text/html";',
    '\tboundary="----MultipartBoundary--$boundary----"',
    '',
    '------MultipartBoundary--$boundary----',
    'Content-Type: text/html',
    'Content-ID: <frame-$cssId@mhtml.blink>',
    'Content-Transfer-Encoding: quoted-printable',
    'Content-Location: https://example.com/',
    '',
    '<link rel=3D"stylesheet" href=3D"cid:css-$split@mhtml.blink" />',
    '<p>$body</p>',
    '------MultipartBoundary--$boundary----',
    'Content-Type: text/css',
    'Content-ID: <css-$cssId@mhtml.blink>',
    'Content-Transfer-Encoding: base64',
    '',
    'aGVsbG8=',
    '------MultipartBoundary--$boundary------',
    '',
  ];
  return Uint8List.fromList(latin1.encode(lines.join('\r\n')));
}

void main() {
  test('同页两次保存仅时间戳/边界/资源UUID不同去重为一份', () async {
    final dir = Directory.systemTemp.createTempSync('onenote_mhtml_dedupe');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = AttachmentStore.forTest(dir);
    final first = _mhtml(
      date: 'Sat, 28 Nov 2026 04:29:07 GMT',
      boundary: '4QpCPHKIy8AabZ3ACAQPGe3gqxjhG6uyCzm83efDYS',
      cssId: '4444de18-df2c-44c5-872b-2ab40d146fbd',
    );
    final second = _mhtml(
      date: 'Sat, 28 Nov 2026 04:29:14 GMT',
      boundary: 'QtEyTFiP4UuCus0Xe8Rvc5rcjJk2zRovgGrYGYpJjW',
      cssId: '99e4b838-b35f-488e-8aea-808bf7a8741d',
    );
    expect(sha256.convert(first).toString(),
        isNot(sha256.convert(second).toString()));

    final idA = await store.save(first, 'page.mhtml');
    final idB = await store.save(second, 'page.mhtml');
    expect(idB, idA);
    expect(await store.listIds(), [idA]);
    expect(await store.read(idA), first);
  });

  test('正文变化仍存新附件', () async {
    final dir = Directory.systemTemp.createTempSync('onenote_mhtml_dedupe');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = AttachmentStore.forTest(dir);
    final first = _mhtml(
      date: 'Sat, 28 Nov 2026 04:29:07 GMT',
      boundary: '4QpCPHKIy8AabZ3ACAQPGe3gqxjhG6uyCzm83efDYS',
      cssId: '4444de18-df2c-44c5-872b-2ab40d146fbd',
    );
    final changed = _mhtml(
      date: 'Sat, 28 Nov 2026 04:29:07 GMT',
      boundary: '4QpCPHKIy8AabZ3ACAQPGe3gqxjhG6uyCzm83efDYS',
      cssId: '4444de18-df2c-44c5-872b-2ab40d146fbd',
      body: 'different content',
    );
    final idA = await store.save(first, 'page.mhtml');
    final idB = await store.save(changed, 'page.mhtml');
    expect(idB, isNot(idA));
    expect((await store.listIds()).length, 2);
  });

  test('非 MHTML 字节 id 仍为原样 sha256', () async {
    final dir = Directory.systemTemp.createTempSync('onenote_mhtml_dedupe');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = AttachmentStore.forTest(dir);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final id = await store.save(bytes, 'x.bin');
    expect(id, sha256.convert(bytes).toString());
  });

  test('异步哈希助手与同步计算一致', () async {
    final mhtml = _mhtml(
      date: 'Sat, 28 Nov 2026 04:29:07 GMT',
      boundary: '4QpCPHKIy8AabZ3ACAQPGe3gqxjhG6uyCzm83efDYS',
      cssId: '4444de18-df2c-44c5-872b-2ab40d146fbd',
      body: 'x' * 40000,
    );
    expect(await AttachmentStore.contentIdAsync(mhtml),
        sha256.convert(AttachmentStore.mhtmlDedupeBytes(mhtml)).toString());
    final plain = Uint8List.fromList(List.generate(40000, (i) => i % 256));
    expect(await AttachmentStore.contentHashAsync(plain),
        sha256.convert(plain).toString());
    final hashes = await AttachmentStore.contentHashesAsync(
        {'enc/a': mhtml, 'enc/b': plain});
    expect(hashes, {
      'enc/a': sha256.convert(mhtml).toString(),
      'enc/b': sha256.convert(plain).toString(),
    });
  });
}