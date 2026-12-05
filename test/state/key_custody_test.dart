import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/content_cipher.dart';
import 'package:onenote/lock/key_custody.dart';
import 'package:onenote/state/app_state.dart';

import '../fake_key_custody.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  late FakeKeyCustody custody;
  var now = 1700000000000;

  setUp(() async {
    now = 1700000000000;
    supportDir = await Directory.systemTemp.createTemp('onenote_custody_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    custody = FakeKeyCustody();
    KeyCustody.instance = custody;
    db = AppDb(NativeDatabase.memory(), clock: () => now);
    state = AppState(db);
    await state.init();
  });

  tearDown(() async {
    KeyCustody.instance = KeyCustody();
    state.dispose();
    await db.close();
    await supportDir.delete(recursive: true);
  });

  Future<AppState> restart() async {
    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    return restarted;
  }

  test('允许指纹的锁输对密码后托管密钥, 重启后取回即可解密', () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'secret 正文');
    await state.refresh();
    now += 1000;
    await state.setNotebookPassword(nb.id, 'nb-pass', bioAllowed: true);
    final scope = ContentCipher.notebookScope(nb.id);
    expect(custody.items.keys, contains('root/$scope'));

    final restarted = await restart();
    expect(restarted.vault.hasKey(scope), isFalse);
    expect(await restarted.hasContentKey(scope), isTrue);
    expect(await restarted.restoreContentKey(scope), isTrue);
    final view = await restarted.noteForView(note.id);
    expect(view!.content, 'secret 正文');
  });

  test('未允许指纹的锁不托管密钥, 重启后仍需输密码', () async {
    final nb = await db.createNotebook('work');
    await state.refresh();
    now += 1000;
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final scope = ContentCipher.notebookScope(nb.id);
    expect(custody.items, isEmpty);

    final restarted = await restart();
    expect(await restarted.hasContentKey(scope), isFalse);
    expect(await restarted.restoreContentKey(scope), isFalse);
    expect(restarted.vault.hasKey(scope), isFalse);
  });

  test('改密码替换托管密钥, 移除密码清除托管', () async {
    final nb = await db.createNotebook('work');
    await state.refresh();
    final scope = ContentCipher.notebookScope(nb.id);
    now += 1000;
    await state.setNotebookPassword(nb.id, 'nb-pass', bioAllowed: true);
    final first = custody.items['root/$scope'];
    now += 1000;
    await state.setNotebookPassword(nb.id, 'nb-pass-2', bioAllowed: true);
    final second = custody.items['root/$scope'];
    expect(first, isNotNull);
    expect(second, isNot(first));

    now += 1000;
    await state.removeNotebookPassword(nb.id);
    expect(custody.items, isEmpty);
  });

  test('笔记锁同构托管, 彻底删除笔记清除托管密钥', () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final note = await db.createNote(nb.id, title: 't', content: 'note secret');
    await state.refresh();
    now += 1000;
    await state.setNotePassword(note.id, 'note-pass', bioAllowed: true);
    final scope = ContentCipher.noteScope(note.id);
    expect(custody.items.keys, contains('root/$scope'));

    final restarted = await restart();
    expect(await restarted.restoreContentKey(scope), isTrue);
    expect((await restarted.noteForView(note.id))!.content, 'note secret');

    now += 1000;
    await state.hardDeleteNote(note.id, verified: true);
    expect(custody.items, isEmpty);
  });

  test('托管内容损坏或长度不符时取回失败回落密码', () async {
    final nb = await db.createNotebook('work');
    await state.refresh();
    final scope = ContentCipher.notebookScope(nb.id);
    now += 1000;
    await state.setNotebookPassword(nb.id, 'nb-pass', bioAllowed: true);
    final restarted = await restart();

    custody.items['root/$scope'] = 'no-separator';
    expect(await restarted.restoreContentKey(scope), isFalse);
    custody.items['root/$scope'] = 'c2FsdA==|YWJj';
    expect(await restarted.restoreContentKey(scope), isFalse);
    expect(restarted.vault.hasKey(scope), isFalse);
  });

  test('隐私空间销毁按其前缀整体清除托管密钥', () async {
    custody.items['space-1/notebook:a'] = 'salt|key';
    custody.items['space-1/note:b'] = 'salt|key';
    custody.items['root/notebook:c'] = 'salt|key';
    await KeyCustody.instance.dropSpace('space-1/');
    expect(custody.items.keys, ['root/notebook:c']);
  });
}