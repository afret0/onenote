import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';

void main() {
  late AppDb db;
  var now = 1700000000000;

  setUp(() {
    now = 1700000000000;
    db = AppDb(NativeDatabase.memory(), clock: () => now);
  });

  tearDown(() async {
    await db.close();
  });

  Future<(Notebook, Note)> seedNote({String content = 'hello world'}) async {
    final notebook = await db.createNotebook('work');
    final note = await db.createNote(notebook.id, title: 'first', content: content);
    return (notebook, note);
  }

  test('save with unchanged content records no version', () async {
    final (_, note) = await seedNote();
    now += 1000;
    final changed = await db.saveNote(note.id, 'first', 'hello world');
    expect(changed, isFalse);
    expect(await db.listVersions(note.id), hasLength(1));
  });

  test('save within window coalesces into latest version, keeps createAt',
      () async {
    final (_, note) = await seedNote();
    final createdAt = now;
    now += 1000;
    final changed = await db.saveNote(note.id, 'first', 'hello again');
    expect(changed, isTrue);
    final versions = await db.listVersions(note.id);
    expect(versions, hasLength(1));
    expect(versions.single.content, 'hello again');
    expect(versions.single.createAt, createdAt);
    expect((await db.getNote(note.id)).updateAt, now);
  });

  test('save at or beyond window cuts a new version', () async {
    final (_, note) = await seedNote();
    now += AppDb.versionCoalesceWindowMs - 1;
    await db.saveNote(note.id, 'first', 'edge inside');
    expect(await db.listVersions(note.id), hasLength(1));
    now += 1;
    await db.saveNote(note.id, 'first', 'edge exact');
    final versions = await db.listVersions(note.id);
    expect(versions, hasLength(2));
    expect(versions.first.content, 'edge exact');
    expect(versions.first.createAt, now);
  });

  test('title-only change also records a version', () async {
    final (_, note) = await seedNote();
    now += AppDb.versionCoalesceWindowMs;
    final changed = await db.saveNote(note.id, 'renamed', 'hello world');
    expect(changed, isTrue);
    expect(await db.listVersions(note.id), hasLength(2));
  });

  test('search matches title and content case-insensitively, excludes trash',
      () async {
    final (notebook, note) = await seedNote(content: 'Flutter Rocks');
    final other = await db.createNotebook('life');
    await db.createNote(other.id, title: 'recipe', content: 'flutter pie');
    final all = await db.searchNotes('FLUTTER', {});
    expect(all, hasLength(2));
    final scoped = await db.searchNotes('flutter', {notebook.id});
    expect(scoped, hasLength(1));
    expect(scoped.single.id, note.id);
    await db.softDeleteNote(note.id);
    expect(await db.searchNotes('flutter', {}), hasLength(1));
    expect(await db.searchNotes('', {}), isEmpty);
  });

  test('search can exclude specific notes', () async {
    final (notebook, note) = await seedNote(content: 'flutter rocks');
    final other =
        await db.createNote(notebook.id, title: 'pie', content: 'flutter pie');
    expect(await db.searchNotes('flutter', {}), hasLength(2));
    final filtered =
        await db.searchNotes('flutter', {}, excludedNotes: {note.id});
    expect(filtered.map((n) => n.id), [other.id]);
    expect(await db.searchNotes('flutter', {}, excludedNotes: {other.id}),
        hasLength(1));
  });

  test('search treats LIKE wildcards as literals', () async {
    final (notebook, _) = await seedNote(content: '100% done_a');
    await db.createNote(notebook.id, title: 'other', content: '100X doneZa');
    expect(await db.searchNotes('100%', {}), hasLength(1));
    expect(await db.searchNotes('done_a', {}), hasLength(1));
    expect(await db.searchNotes('DONE_A', {}), hasLength(1));
    expect(await db.searchNotes('100_', {}), isEmpty);
  });

  test('trash restore and hard delete remove versions', () async {
    final (_, note) = await seedNote();
    await db.saveNote(note.id, 'first', 'v2');
    await db.softDeleteNote(note.id);
    expect(await db.listNotes(), isEmpty);
    expect(await db.listTrash(), hasLength(1));
    await db.restoreNote(note.id);
    expect(await db.listNotes(), hasLength(1));
    await db.hardDeleteNote(note.id);
    expect(await db.listTrash(), isEmpty);
    expect(await db.listVersions(note.id), isEmpty);
  });

  test('notebook delete rejects non-empty including trashed notes', () async {
    final (notebook, note) = await seedNote();
    await db.softDeleteNote(note.id);
    expect(() => db.deleteNotebook(notebook.id),
        throwsA(isA<NotebookNotEmptyException>()));
    await db.hardDeleteNote(note.id);
    await db.deleteNotebook(notebook.id);
    expect(await db.listNotebooks(), isEmpty);
  });

  test('purge respects retention boundary and configured days', () async {
    final (_, note) = await seedNote();
    final createdAt = now;
    await db.softDeleteNote(note.id);
    now = createdAt + AppDb.defaultRetentionDays * AppDb.msPerDay;
    await db.purgeExpired();
    expect(await db.listTrash(), hasLength(1));
    now += 1;
    await db.purgeExpired();
    expect(await db.listTrash(), isEmpty);
    expect(await db.listVersions(note.id), isEmpty);
  });

  test('purge drops old versions but keeps fresh ones', () async {
    final (_, note) = await seedNote();
    final createdAt = now;
    now = createdAt + AppDb.defaultRetentionDays * AppDb.msPerDay + 1;
    await db.saveNote(note.id, 'first', 'fresh');
    await db.purgeExpired();
    final versions = await db.listVersions(note.id);
    expect(versions, hasLength(1));
    expect(versions.single.content, 'fresh');
  });

  test('configured retention overrides default', () async {
    final (_, note) = await seedNote();
    await db.setSetting(AppDb.trashRetentionKey, '1');
    final deletedAt = now;
    await db.softDeleteNote(note.id);
    now = deletedAt + AppDb.msPerDay + 1;
    await db.purgeExpired();
    expect(await db.listTrash(), isEmpty);
  });

  test('restoreVersion reverts content and always cuts a new version',
      () async {
    final (_, note) = await seedNote();
    final original = (await db.listVersions(note.id)).single;
    now += AppDb.versionCoalesceWindowMs;
    await db.saveNote(note.id, 'first', 'changed');
    now += 5000;
    final reverted = await db.restoreVersion(note.id, original.id);
    expect(reverted, isTrue);
    expect((await db.getNote(note.id)).content, 'hello world');
    expect(await db.listVersions(note.id), hasLength(3));
    final again = await db.restoreVersion(note.id, original.id);
    expect(again, isFalse);
    expect(await db.listVersions(note.id), hasLength(3));
  });

  test('notebook colors cycle through the palette in creation order', () async {
    final colors = <int>[];
    for (var i = 0; i < notebookPalette.length + 2; i++) {
      colors.add((await db.createNotebook('nb$i')).color);
    }
    for (var i = 0; i < colors.length; i++) {
      expect(colors[i], notebookPalette[i % notebookPalette.length]);
    }
  });

  test('setNotebookColor bumps updateAt and skips unchanged value', () async {
    final notebook = await db.createNotebook('work');
    now += 1000;
    await db.setNotebookColor(notebook.id, 0xFF00FF00);
    var row = (await db.listNotebooks()).single;
    expect(row.color, 0xFF00FF00);
    expect(row.updateAt, now);
    now += 1000;
    await db.setNotebookColor(notebook.id, 0xFF00FF00);
    row = (await db.listNotebooks()).single;
    expect(row.updateAt, now - 1000);
  });

  test('v3 migration reassigns legacy colors in createAt order', () async {
    final legacy = NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE notebooks (id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, color INTEGER NOT NULL DEFAULT 4287837674, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE notes (id TEXT NOT NULL PRIMARY KEY, '
          'notebook_id TEXT NOT NULL REFERENCES notebooks (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL, '
          'deleted_at INTEGER NULL)');
      raw.execute('CREATE TABLE note_versions (id TEXT NOT NULL PRIMARY KEY, '
          'note_id TEXT NOT NULL REFERENCES notes (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          'create_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE settings (key TEXT NOT NULL PRIMARY KEY, '
          'value TEXT NOT NULL)');
      raw.execute('INSERT INTO notebooks (id, name, color, create_at, update_at) '
          "VALUES ('c', 'late', ${0xFF9333EA}, 30, 30), "
          "('a', 'early', ${0xFF0E7490}, 10, 10), "
          "('b', 'mid', ${0xFF2563EB}, 20, 20)");
      raw.execute('PRAGMA user_version = 2');
    });
    final migrated = AppDb(legacy, clock: () => now);
    addTearDown(migrated.close);
    final rows = await migrated.listNotebooks();
    expect([for (final r in rows) r.id], ['a', 'b', 'c']);
    expect([for (final r in rows) r.color],
        [notebookPalette[0], notebookPalette[1], notebookPalette[2]]);
  });

  test('v6 migration self-heals when lock columns already exist at version 5',
      () async {
    final interrupted = NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE notebooks (id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, color INTEGER NOT NULL DEFAULT 4287837674, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL, '
          'sort_key INTEGER NULL, lock TEXT NULL)');
      raw.execute('CREATE TABLE notes (id TEXT NOT NULL PRIMARY KEY, '
          'notebook_id TEXT NOT NULL REFERENCES notebooks (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL, '
          'deleted_at INTEGER NULL, sort_key INTEGER NULL, lock TEXT NULL)');
      raw.execute('CREATE TABLE note_versions (id TEXT NOT NULL PRIMARY KEY, '
          'note_id TEXT NOT NULL REFERENCES notes (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          'create_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE settings (key TEXT NOT NULL PRIMARY KEY, '
          'value TEXT NOT NULL)');
      raw.execute('CREATE TABLE sync_state (id TEXT NOT NULL PRIMARY KEY, '
          'kind TEXT NOT NULL, base_json TEXT NOT NULL, '
          'synced_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE sync_conflicts (note_id TEXT NOT NULL '
          'PRIMARY KEY, json TEXT NOT NULL, create_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE tombstones (id TEXT NOT NULL PRIMARY KEY, '
          'kind TEXT NOT NULL, deleted_at INTEGER NOT NULL)');
      raw.execute('CREATE INDEX note_versions_note_id '
          'ON note_versions (note_id)');
      raw.execute('PRAGMA user_version = 5');
    });
    final healed = AppDb(interrupted, clock: () => now);
    addTearDown(healed.close);
    final notebook = await healed.createNotebook('work');
    final note =
        await healed.createNote(notebook.id, title: 't', content: 'body');
    expect((await healed.listNotes(notebookId: notebook.id)).single.id,
        note.id);
  });

  test('v11 迁移回填 syncModifiedAt 供段日志游标推送', () async {
    final legacy = NativeDatabase.memory(setup: (raw) {
      raw.execute('CREATE TABLE notebooks (id TEXT NOT NULL PRIMARY KEY, '
          'name TEXT NOT NULL, color INTEGER NOT NULL DEFAULT 4287837674, '
          'sort_key INTEGER NULL, lock TEXT NULL, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL, '
          "type TEXT NOT NULL DEFAULT 'normal')");
      raw.execute('CREATE TABLE notes (id TEXT NOT NULL PRIMARY KEY, '
          'notebook_id TEXT NOT NULL REFERENCES notebooks (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          "format TEXT NOT NULL DEFAULT 'markdown', "
          "asset_refs TEXT NOT NULL DEFAULT '', "
          "heading_index TEXT NOT NULL DEFAULT '', "
          'sort_key INTEGER NULL, lock TEXT NULL, '
          'create_at INTEGER NOT NULL, update_at INTEGER NOT NULL, '
          'deleted_at INTEGER NULL)');
      raw.execute('CREATE TABLE note_versions (id TEXT NOT NULL PRIMARY KEY, '
          'note_id TEXT NOT NULL REFERENCES notes (id), '
          'title TEXT NOT NULL, content TEXT NOT NULL, '
          "asset_refs TEXT NOT NULL DEFAULT '', "
          'create_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE settings (key TEXT NOT NULL PRIMARY KEY, '
          'value TEXT NOT NULL)');
      raw.execute('CREATE TABLE sync_state (id TEXT NOT NULL PRIMARY KEY, '
          'kind TEXT NOT NULL, base_json TEXT NOT NULL, '
          'synced_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE sync_conflicts (note_id TEXT NOT NULL '
          'PRIMARY KEY, json TEXT NOT NULL, create_at INTEGER NOT NULL)');
      raw.execute('CREATE TABLE tombstones (id TEXT NOT NULL PRIMARY KEY, '
          'kind TEXT NOT NULL, deleted_at INTEGER NOT NULL)');
      raw.execute("INSERT INTO notebooks (id, name, create_at, update_at) "
          "VALUES ('nb', 'work', 100, 100)");
      raw.execute("INSERT INTO notes (id, notebook_id, title, content, "
          'create_at, update_at, deleted_at) '
          "VALUES ('n1', 'nb', 'live', 'body', 200, 200, NULL), "
          "('n2', 'nb', 'trashed', 'body', 150, 150, 300)");
      raw.execute('PRAGMA user_version = 10');
    });
    final migrated = AppDb(legacy, clock: () => now);
    addTearDown(migrated.close);
    expect(await migrated.maxSyncModifiedAt(), 300);
    final changed = await migrated.notesChangedAfter(199);
    expect(changed.map((n) => n.id), containsAll(['n1', 'n2']));
    expect((await migrated.notesChangedAfter(300)).map((n) => n.id), ['n2']);
    expect(await migrated.notesChangedAfter(301), isEmpty);
    expect((await migrated.findNote('n1'))!.updateAt, 200);
  });

  test('attachment refs cover live notes, trash and history versions', () async {
    final idA = 'a' * 64;
    final idB = 'b' * 64;
    final idC = 'c' * 64;
    final (notebook, note) =
        await seedNote(content: '![img](onenote-asset://$idA)');
    now += AppDb.versionCoalesceWindowMs;
    await db.saveNote(note.id, 'first', '![img](onenote-asset://$idB)');
    final other =
        await db.createNote(notebook.id, title: 't', content: '[f](onenote-asset://$idC)');
    await db.softDeleteNote(other.id);
    final refs = await db.allAttachmentRefs();
    expect(refs, {idA, idB, idC});
  });

  Future<List<String>> notebookIds() async =>
      [for (final n in await db.listNotebooks()) n.id];

  Future<List<String>> noteIds(String notebookId) async =>
      [for (final n in await db.listNotes(notebookId: notebookId)) n.id];

  test('notebooks keep creation order until first move then swap persists',
      () async {
    final a = await db.createNotebook('a');
    now += 1000;
    final b = await db.createNotebook('b');
    now += 1000;
    final c = await db.createNotebook('c');
    expect(await notebookIds(), [a.id, b.id, c.id]);
    await db.moveNotebook(c.id, -1);
    expect(await notebookIds(), [a.id, c.id, b.id]);
    await db.moveNotebook(a.id, 1);
    expect(await notebookIds(), [c.id, a.id, b.id]);
  });

  test('new notebook appends at end once manual order is active', () async {
    final a = await db.createNotebook('a');
    now += 1000;
    final b = await db.createNotebook('b');
    await db.moveNotebook(b.id, -1);
    expect(await notebookIds(), [b.id, a.id]);
    now += 1000;
    final c = await db.createNotebook('c');
    expect(await notebookIds(), [b.id, a.id, c.id]);
  });

  test('notes keep recent-edit order until first move; edit does not repin',
      () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final one = await db.createNote(nb.id, title: 'one');
    now += 1000;
    final two = await db.createNote(nb.id, title: 'two');
    expect(await noteIds(nb.id), [two.id, one.id]);
    await db.moveNote(one.id, -1);
    expect(await noteIds(nb.id), [one.id, two.id]);
    now += 1000;
    await db.saveNote(two.id, 'two', 'edited');
    expect(await noteIds(nb.id), [one.id, two.id]);
    expect([for (final n in await db.listNotes()) n.id], [two.id, one.id]);
  });

  test('new note goes top once notebook manual order is active', () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final one = await db.createNote(nb.id, title: 'one');
    now += 1000;
    final two = await db.createNote(nb.id, title: 'two');
    await db.moveNote(one.id, -1);
    now += 1000;
    final three = await db.createNote(nb.id, title: 'three');
    expect(await noteIds(nb.id), [three.id, one.id, two.id]);
  });

  test('trashed note keeps its manual slot on restore', () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final one = await db.createNote(nb.id, title: 'one');
    now += 1000;
    final two = await db.createNote(nb.id, title: 'two');
    now += 1000;
    final three = await db.createNote(nb.id, title: 'three');
    await db.moveNote(one.id, -1);
    expect(await noteIds(nb.id), [three.id, one.id, two.id]);
    now += 1000;
    await db.softDeleteNote(one.id);
    expect(await noteIds(nb.id), [three.id, two.id]);
    await db.restoreNote(one.id);
    expect(await noteIds(nb.id), [three.id, one.id, two.id]);
  });

  test('create while all live notes trashed keeps sort keys unique', () async {
    final nb = await db.createNotebook('work');
    now += 1000;
    final one = await db.createNote(nb.id, title: 'one');
    now += 1000;
    final two = await db.createNote(nb.id, title: 'two');
    await db.moveNote(two.id, 1);
    expect(await noteIds(nb.id), [one.id, two.id]);
    now += 1000;
    await db.softDeleteNote(one.id);
    await db.softDeleteNote(two.id);
    now += 1000;
    final three = await db.createNote(nb.id, title: 'three');
    await db.restoreNote(one.id);
    await db.restoreNote(two.id);
    expect(await noteIds(nb.id), [three.id, one.id, two.id]);
  });

  test('out-of-range move is a no-op and does not activate manual order',
      () async {
    final a = await db.createNotebook('a');
    now += 1000;
    final b = await db.createNotebook('b');
    await db.moveNotebook(a.id, -1);
    expect(await notebookIds(), [a.id, b.id]);
    expect((await db.listNotebooks()).every((n) => n.sortKey == null), isTrue);
    final one = await db.createNote(a.id, title: 'one');
    await db.moveNote(one.id, -1);
    expect((await db.listNotes(notebookId: a.id)).single.sortKey, isNull);
  });
}