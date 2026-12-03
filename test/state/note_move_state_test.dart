import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/data/content_cipher.dart';
import 'package:onenote/state/app_state.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  var now = 1700000000000;

  setUp(() async {
    now = 1700000000000;
    supportDir = await Directory.systemTemp.createTemp('onenote_move_test');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    db = AppDb(NativeDatabase.memory(), clock: () => now);
    state = AppState(db);
    await state.init();
  });

  tearDown(() async {
    state.dispose();
    await db.close();
    await supportDir.delete(recursive: true);
  });

  Future<Note> seed(Notebook notebook, String title, String content) async {
    now += 1000;
    return db.createNote(notebook.id, title: title, content: content);
  }

  test('批量移动保持相对顺序插到手动排序目标顶部, 改时间不记版本', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '锅先生游记', 'v1');
    final a2 = await seed(a, 'buffer', 'v2');
    final a3 = await seed(a, '色卡', 'v3');
    final b1 = await seed(b, 'b1', 'old1');
    await seed(b, 'b2', 'old2');
    await db.moveNote(b1.id, -1);
    await state.refresh();
    final versionsBefore = (await db.listVersions(a1.id)).length;
    final updateBefore = a1.updateAt;
    now += 1000;

    final moved = await state.moveNotesToNotebook([a1.id, a3.id], b.id);
    expect(moved, 2);

    final rows = await db.listNotes(notebookId: b.id);
    expect(rows.map((n) => n.title).toList(), ['锅先生游记', '色卡', 'b1', 'b2']);
    expect(rows.first.sortKey, lessThan(rows[2].sortKey!));
    final movedRow = await db.getNote(a1.id);
    expect(movedRow.notebookId, b.id);
    expect(movedRow.updateAt, now);
    expect(movedRow.updateAt, greaterThan(updateBefore));
    expect((await db.listVersions(a1.id)).length, versionsBefore);
    expect((await db.getNote(a2.id)).notebookId, a.id);
  });

  test('时间序目标保持 sortKey 为空且按更新时间置顶', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '锅先生游记', 'v1');
    await seed(b, 'b1', 'old1');
    await state.refresh();
    now += 1000;

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    final rows = await db.listNotes(notebookId: b.id);
    expect(rows.first.id, a1.id);
    expect(rows.every((n) => n.sortKey == null), isTrue);
  });

  test('同本/回收站/上锁笔记/不存在的目标都被拦截', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, 'same', 'v1');
    final trashed = await seed(a, 'trashed', 'v2');
    final locked = await seed(a, 'locked', 'v3');
    await db.softDeleteNote(trashed.id);
    await state.refresh();
    await state.setNotePassword(locked.id, 'pw');
    await state.lockApp();

    expect(await state.moveNotesToNotebook([a1.id], a.id), 0);
    expect(await state.moveNotesToNotebook([trashed.id], b.id), 0);
    expect(await state.moveNotesToNotebook([locked.id], b.id), 0);
    expect(await state.moveNotesToNotebook([a1.id], 'missing'), 0);
    expect((await db.getNote(a1.id)).notebookId, a.id);
    expect((await db.getNote(locked.id)).notebookId, a.id);
  });

  test('加密源笔记本移到明文笔记本: 正文与版本解密, 其它笔记保持密文', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '锅先生游记', 'secret v1');
    final a2 = await seed(a, 'buffer', 'stay sealed');
    now += 1000;
    await db.saveNote(a1.id, '锅先生游记', 'secret v2');
    await state.refresh();
    await state.setNotebookPassword(a.id, 'nb-pass');

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    final moved = await db.getNote(a1.id);
    expect(moved.notebookId, b.id);
    expect(moved.content, 'secret v2');
    for (final v in await db.listVersions(a1.id)) {
      expect(ContentCipher.isEncrypted(v.content), isFalse);
    }
    final stayed = await db.getNote(a2.id);
    expect(ContentCipher.scopeOf(stayed.content), 'notebook:${a.id}');
  });

  test('明文笔记移到加密笔记本: 正文与版本按目标域密封', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '色卡', 'palettes');
    now += 1000;
    await db.saveNote(a1.id, '色卡', 'palettes v2');
    await state.refresh();
    await state.setNotebookPassword(b.id, 'target-pass');

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    final moved = await db.getNote(a1.id);
    expect(ContentCipher.scopeOf(moved.content), 'notebook:${b.id}');
    for (final v in await db.listVersions(a1.id)) {
      expect(ContentCipher.scopeOf(v.content), 'notebook:${b.id}');
    }
    expect((await state.noteForView(a1.id))!.content, 'palettes v2');
  });

  test('有租约但无密钥的加密笔记不能移动保持原样', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '锅先生游记', 'secret');
    await state.refresh();
    await state.setNotebookPassword(a.id, 'nb-pass');

    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    restarted.grantNotebookUnlock(a.id);
    expect(restarted.isNoteLocked(a1.id), isFalse);

    expect(await restarted.moveNotesToNotebook([a1.id], b.id), 0);
    final stored = await db.getNote(a1.id);
    expect(stored.notebookId, a.id);
    expect(ContentCipher.scopeOf(stored.content), 'notebook:${a.id}');
  });

  test('自带锁笔记解锁后移动: 正文保持 note 域密文', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, 'own-lock', 'own secret');
    await state.refresh();
    await state.setNotePassword(a1.id, 'note-pass');

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    final moved = await db.getNote(a1.id);
    expect(moved.notebookId, b.id);
    expect(ContentCipher.scopeOf(moved.content), 'note:${a1.id}');
    expect((await state.noteForView(a1.id))!.content, 'own secret');
  });

  test('移动清理源笔记本的搜索排除清单', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final a1 = await seed(a, '锅先生游记', 'v1');
    await seed(a, 'buffer', 'v2');
    await state.refresh();
    await state.setNoteExcludedFromSearch(a.id, a1.id, true);
    expect(state.isNoteExcludedFromSearch(a.id, a1.id), isTrue);

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    expect(state.isNoteExcludedFromSearch(a.id, a1.id), isFalse);
  });

  test('加密附件随移动还原明文副本, 移入加密本生成目标域副本', () async {
    final a = await db.createNotebook('afreto');
    final b = await db.createNotebook('四时风物');
    final store = state.attachments!;
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await store.save(bytes, 'pic.png');
    final a1 = await seed(
        a, '锅先生游记', 'look ${AttachmentStore.imageMarkdown(sha, 'pic.png')}');
    await state.refresh();
    await state.setNotebookPassword(a.id, 'nb-pass');
    expect(await store.read(sha), isNull);
    expect(
        await store.readKey(
            '${AttachmentStore.encPrefix}notebook_${a.id}/$sha'),
        isNotNull);

    expect(await state.moveNotesToNotebook([a1.id], b.id), 1);
    expect(await store.read(sha), bytes);
    final moved = await db.getNote(a1.id);
    expect(moved.assetRefs, contains(sha));
    expect(moved.assetRefs, isNot(startsWith(AttachmentStore.encPrefix)));

    await state.setNotebookPassword(b.id, 'target-pass');
    final a2 = await seed(a, 'buffer', 'plain');
    await state.refresh();
    state.grantNotebookUnlock(a.id);
    expect(await state.moveNotesToNotebook([a2.id], b.id), 1);
    final sealed = await db.getNote(a2.id);
    expect(ContentCipher.scopeOf(sealed.content), 'notebook:${b.id}');
  });
}