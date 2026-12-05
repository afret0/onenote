import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/data/attachment_store.dart';
import 'package:onenote/data/content_cipher.dart';
import 'package:onenote/data/password_lock.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/state/content_vault.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  late AppDb db;
  late AppState state;
  var now = 1700000000000;

  setUp(() async {
    now = 1700000000000;
    supportDir = await Directory.systemTemp.createTemp('onenote_vault_test');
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

  test('笔记本上锁加密正文与历史版本, 标题保持明文, 重启后无密钥', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 'visible-title', 'secret body 内容');
    now += 1000;
    await db.saveNote(note.id, 'visible-title', 'secret body v2');
    await state.refresh();

    await state.setNotebookPassword(nb.id, 'nb-pass');
    final stored = await db.getNote(note.id);
    expect(ContentCipher.isEncrypted(stored.content), isTrue);
    expect(ContentCipher.scopeOf(stored.content), 'notebook:${nb.id}');
    expect(stored.title, 'visible-title');
    final versions = await db.listVersions(note.id);
    expect(versions, isNotEmpty);
    for (final v in versions) {
      expect(ContentCipher.isEncrypted(v.content), isTrue);
    }

    final view = await state.noteForView(note.id);
    expect(view!.content, 'secret body v2');

    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    final cold = await restarted.noteForView(note.id);
    expect(ContentCipher.isEncrypted(cold!.content), isTrue);
    expect(restarted.canViewNoteContent(cold), isFalse);

    final lock = restarted.notebookLock(nb.id)!;
    await restarted.rememberContentKey('notebook:${nb.id}', 'nb-pass', lock);
    expect((await restarted.noteForView(note.id))!.content, 'secret body v2');
  });

  test('自带锁的笔记不被笔记本锁覆盖, 两级锁各自独立', () async {
    final nb = await db.createNotebook('work');
    final own = await seed(nb, 'own-lock', 'own secret');
    final plain = await seed(nb, 'plain', 'member secret');
    await state.refresh();

    await state.setNotePassword(own.id, 'note-pass');
    await state.setNotebookPassword(nb.id, 'nb-pass');

    final ownRow = await db.getNote(own.id);
    final plainRow = await db.getNote(plain.id);
    expect(ContentCipher.scopeOf(ownRow.content), 'note:${own.id}');
    expect(ContentCipher.scopeOf(plainRow.content), 'notebook:${nb.id}');
    expect(state.vault.plainOf(ownRow.content), 'own secret');
    expect(state.vault.plainOf(plainRow.content), 'member secret');
  });

  test('移除密码解密回明文, 改密码重加密且新旧密钥都可解', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 't', 'roundtrip 内容');
    await state.refresh();

    await state.setNotebookPassword(nb.id, 'old-pass');
    final scope = 'notebook:${nb.id}';
    final oldKey = state.vault.plainOf((await db.getNote(note.id)).content);
    expect(oldKey, 'roundtrip 内容');

    await state.setNotebookPassword(nb.id, 'new-pass');
    final resealed = await db.getNote(note.id);
    expect(ContentCipher.isEncrypted(resealed.content), isTrue);
    expect(state.vault.plainOf(resealed.content), 'roundtrip 内容');
    final newLock = state.notebookLock(nb.id)!;
    expect(newLock.verify('new-pass'), isTrue);
    expect(newLock.verify('old-pass'), isFalse);

    await state.removeNotebookPassword(nb.id);
    final unsealed = await db.getNote(note.id);
    expect(unsealed.content, 'roundtrip 内容');
    expect(state.vault.hasKey(scope), isFalse);
  });

  test('共享附件按锁域各存一份, 解锁丢弃加密份, 重上锁重新加密', () async {
    final openNb = await db.createNotebook('open');
    final lockNb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final store = state.attachments!;
    final sha = await store.save(bytes, 'pic.png');
    final ref = AttachmentStore.imageMarkdown(sha, 'pic.png');
    final a = await seed(openNb, 'a', ref);
    final b = await seed(lockNb, 'b', ref);
    await state.refresh();

    await state.setNotebookPassword(lockNb.id, 'nb-pass');
    final encKey =
        '${AttachmentStore.encPrefix}notebook_${lockNb.id}/$sha';
    expect(await store.keyFileOf(encKey).exists(), isTrue);
    expect(await store.fileOf(sha).exists(), isTrue,
        reason: '开放笔记本仍引用明文份');
    final scoped = state.attachmentsFor(b.id)!;
    expect(await scoped.read(sha), bytes);
    expect(await scoped.nameOf(sha), 'pic.png');
    expect((await state.attachmentsFor(a.id)!.read(sha)), bytes);

    await state.removeNotebookPassword(lockNb.id);
    expect(await store.keyFileOf(encKey).exists(), isFalse);
    expect(await store.fileOf(sha).exists(), isTrue);
    expect((await db.getNote(b.id)).content, ref);

    await state.setNotebookPassword(lockNb.id, 'nb-pass-2');
    expect(await store.keyFileOf(encKey).exists(), isTrue);
    expect(await state.attachmentsFor(b.id)!.read(sha), bytes);
  });

  test('上锁后正文不可搜标题可搜, 解锁后正文可搜', () async {
    final nb = await db.createNotebook('work');
    await seed(nb, 'alpha-title', 'zebra-content 秘密');
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    expect((await state.search('zebra')).map((n) => n.title), ['alpha-title']);

    await state.lockApp();
    expect((await state.search('zebra')).map((n) => n.title), isEmpty);
    expect((await state.search('alpha')).map((n) => n.title), ['alpha-title']);

    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    expect(await restarted.search('zebra'), isEmpty);
    final lock = restarted.notebookLock(nb.id)!;
    await restarted.rememberContentKey('notebook:${nb.id}', 'nb-pass', lock);
    restarted.grantNotebookUnlock(nb.id);
    expect((await restarted.search('zebra')).map((n) => n.title),
        ['alpha-title']);
  });

  test('单篇上锁笔记在开放笔记本内标题可搜正文不可搜', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 'beta-title', 'quark-content');
    await seed(nb, 'gamma-title', 'quark-content');
    await state.refresh();
    await state.setNotePassword(note.id, 'note-pass');
    expect((await state.search('quark')).map((n) => n.title),
        containsAll(['beta-title', 'gamma-title']));

    await state.lockApp();
    final hits = await state.search('quark');
    expect(hits.map((n) => n.title), ['gamma-title']);
    expect((await state.search('beta')).map((n) => n.title), ['beta-title']);

    state.grantNoteUnlock(note.id);
    expect((await state.search('quark')).map((n) => n.title),
        containsAll(['beta-title', 'gamma-title']));
    await state.lockApp();
  });

  test('notebookId 参数限定单本搜索且不受 searchScope 影响', () async {
    final work = await db.createNotebook('work');
    final life = await db.createNotebook('life');
    await seed(work, 'w', 'shared-word');
    await seed(life, 'l', 'shared-word');
    await state.refresh();
    await state.setSearchScope({life.id});

    expect((await state.search('shared')).map((n) => n.title), ['l']);
    expect(
        (await state.search('shared', notebookId: work.id))
            .map((n) => n.title),
        ['w']);
    expect(await state.search('shared', notebookId: 'missing'), isEmpty);
  });

  test('无密钥保存不得以明文覆盖密文', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 't', 'sealed secret');
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');

    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    await restarted.saveNote(note.id, 't', 'plain overwrite');
    final stored = await db.getNote(note.id);
    expect(ContentCipher.isEncrypted(stored.content), isTrue);
    expect(state.vault.plainOf(stored.content), 'sealed secret');
  });

  test('有密钥编辑保存重新加密并加密新附件', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 't', 'first');
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');

    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final sha = await state.attachments!.save(bytes, 'new.bin');
    final ref = AttachmentStore.fileMarkdown(sha, 'new.bin');
    now += 1000;
    await state.saveNote(note.id, 't', 'second\n$ref');

    final stored = await db.getNote(note.id);
    expect(ContentCipher.isEncrypted(stored.content), isTrue);
    expect(state.vault.plainOf(stored.content), 'second\n$ref');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    expect(await state.attachments!.keyFileOf(encKey).exists(), isTrue);
    expect(await state.attachmentsFor(note.id)!.read(sha), bytes);
    expect(stored.assetRefs, contains(encKey));
  });

  test('解密结果入内存缓存, 加密份删除后仍秒读', () async {
    final nb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await state.attachments!.save(bytes, 'pic.png');
    final note = await seed(
        nb, 'n', AttachmentStore.imageMarkdown(sha, 'pic.png'));
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    final scoped = state.attachmentsFor(note.id)!;
    expect(await scoped.read(sha), bytes);
    expect(state.vault.isAssetCached(encKey), isTrue);
    await state.attachments!.keyFileOf(encKey).delete();
    expect(await scoped.read(sha), bytes);
  });

  test('打开加密笔记后台预解密附件', () async {
    final nb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await state.attachments!.save(bytes, 'pic.png');
    final note = await seed(
        nb, 'n', AttachmentStore.imageMarkdown(sha, 'pic.png'));
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    expect(state.vault.isAssetCached(encKey), isFalse);
    await state.noteForView(note.id);
    for (var i = 0;
        i < 100 && !state.vault.isAssetCached(encKey);
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(state.vault.isAssetCached(encKey), isTrue);
    await state.attachments!.keyFileOf(encKey).delete();
    expect(await state.attachmentsFor(note.id)!.read(sha), bytes);
  });

  test('缓存超上限按最旧淘汰', () async {
    final nb = await db.createNotebook('lock');
    final store = state.attachments!;
    final a = await store.save(Uint8List.fromList(List.generate(64, (i) => i)), 'a.png');
    final b = await store.save(Uint8List.fromList(List.generate(64, (i) => i + 1)), 'b.png');
    final note = await seed(nb, 'n',
        '${AttachmentStore.imageMarkdown(a, 'a.png')}\n${AttachmentStore.imageMarkdown(b, 'b.png')}');
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final small = ContentVault(db,
        attachments: () => store, plainAssetCacheMaxBytes: 100);
    await small.remember('notebook:${nb.id}', 'nb-pass',
        PasswordLock.parse((await db.findNotebook(nb.id))!.lock!)!);
    final scoped = ScopedAttachments(small, note.id, store);
    await scoped.read(a);
    await scoped.read(b);
    expect(small.isAssetCached('${AttachmentStore.encPrefix}notebook_${nb.id}/$a'), isFalse);
    expect(small.isAssetCached('${AttachmentStore.encPrefix}notebook_${nb.id}/$b'), isTrue);
  });

  test('内存淘汰后硬盘缓存接管, 加密份删除仍秒读', () async {
    final nb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await state.attachments!.save(bytes, 'pic.png');
    final note = await seed(
        nb, 'n', AttachmentStore.imageMarkdown(sha, 'pic.png'));
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    final cache = state.decryptCache!;
    final tiny = ContentVault(db,
        attachments: () => state.attachments,
        diskCache: () => cache,
        plainAssetCacheMaxBytes: 1);
    await tiny.remember('notebook:${nb.id}', 'nb-pass',
        PasswordLock.parse((await db.findNotebook(nb.id))!.lock!)!);
    final scoped = ScopedAttachments(tiny, note.id, state.attachments!);
    expect(await scoped.read(sha), bytes);
    expect(tiny.isAssetCached(encKey), isFalse);
    expect(await cache.contains(encKey), isTrue);
    await state.attachments!.keyFileOf(encKey).delete();
    expect(await scoped.read(sha), bytes);
  });

  test('移除密码清除硬盘缓存', () async {
    final nb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await state.attachments!.save(bytes, 'pic.png');
    final note = await seed(
        nb, 'n', AttachmentStore.imageMarkdown(sha, 'pic.png'));
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    expect(await state.attachmentsFor(note.id)!.read(sha), bytes);
    expect(await state.decryptCache!.contains(encKey), isTrue);
    await state.removeNotebookPassword(nb.id);
    expect(await state.decryptCache!.contains(encKey), isFalse);
  });

  test('预解密优先提升硬盘缓存, 加密份缺失仍可预热', () async {
    final nb = await db.createNotebook('lock');
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final sha = await state.attachments!.save(bytes, 'pic.png');
    final note = await seed(
        nb, 'n', AttachmentStore.imageMarkdown(sha, 'pic.png'));
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    final encKey = '${AttachmentStore.encPrefix}notebook_${nb.id}/$sha';
    expect(await state.attachmentsFor(note.id)!.read(sha), bytes);
    await state.attachments!.keyFileOf(encKey).delete();
    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    await restarted.refresh();
    await restarted.vault.remember('notebook:${nb.id}', 'nb-pass',
        PasswordLock.parse((await db.findNotebook(nb.id))!.lock!)!);
    await restarted.noteForView(note.id);
    for (var i = 0;
        i < 100 && !restarted.vault.isAssetCached(encKey);
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(restarted.vault.isAssetCached(encKey), isTrue);
    expect(await restarted.attachmentsFor(note.id)!.read(sha), bytes);
  });

  test('回收站笔记随锁域加密, 解锁后可见', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 'trashed', 'trash secret');
    await state.refresh();
    await state.trashNote(note.id);
    await state.setNotebookPassword(nb.id, 'nb-pass');

    final stored = await db.getNote(note.id);
    expect(ContentCipher.isEncrypted(stored.content), isTrue);
    expect(state.vault.plainOf(stored.content), 'trash secret');
  });

  test('锁定笔记不解锁也能搜到 H1–H3 标题, 正文与 H4 搜不到', () async {
    final nb = await db.createNotebook('work');
    const body =
        '# alpha-head\n## beta-head\n### gamma-head\n#### delta-head\n\nepsilon-body 秘密\n';
    final note = await seed(nb, 'plain-title', body);
    await state.refresh();
    await state.setNotePassword(note.id, 'note-pass');
    await state.lockApp();

    expect((await state.search('alpha')).map((n) => n.id), [note.id]);
    expect((await state.search('beta')).map((n) => n.id), [note.id]);
    expect((await state.search('gamma')).map((n) => n.id), [note.id]);
    expect(await state.search('delta'), isEmpty);
    expect(await state.search('epsilon'), isEmpty);

    final restarted = AppState(db);
    addTearDown(restarted.dispose);
    await restarted.init();
    expect((await restarted.search('gamma')).map((n) => n.id), [note.id]);
    expect(await restarted.search('epsilon'), isEmpty);

    final lock = restarted.noteLock(note.id)!;
    await restarted.rememberContentKey('note:${note.id}', 'note-pass', lock);
    restarted.grantNoteUnlock(note.id);
    expect((await restarted.search('epsilon')).map((n) => n.id), [note.id]);
  });

  test('老密文笔记首次解锁补齐标题索引, 重新上锁后标题仍可搜', () async {
    final nb = await db.createNotebook('work');
    final note = await seed(nb, 't', '## zeta-head\n\nomega-body');
    await state.refresh();
    await state.setNotebookPassword(nb.id, 'nb-pass');
    await db.setNoteHeadingIndex(note.id, '');
    await state.lockApp();
    expect(await state.search('zeta'), isEmpty);

    final lock = state.notebookLock(nb.id)!;
    await state.rememberContentKey('notebook:${nb.id}', 'nb-pass', lock);
    expect((await db.getNote(note.id)).headingIndex, contains('zeta-head'));

    await state.lockApp();
    expect((await state.search('zeta')).map((n) => n.id), [note.id]);
    expect(await state.search('omega'), isEmpty);
  });
}