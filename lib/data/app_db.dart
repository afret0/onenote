import 'dart:convert';
import 'dart:developer' as developer;

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'attachment_store.dart';
import 'content_cipher.dart';
import 'markdown_headings.dart';

part 'app_db.g.dart';

class Notebooks extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get color => integer().withDefault(const Constant(0xFF9333EA))();
  IntColumn get sortKey => integer().nullable()();
  TextColumn get lock => text().nullable()();
  IntColumn get createAt => integer()();
  IntColumn get updateAt => integer()();
  IntColumn get syncModifiedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

const notebookPalette = [
  0xFF9333EA,
  0xFF9FC438,
  0xFF2A2B3D,
  0xFFFFB93F,
  0xFF3AB2DA,
  0xFFB89076,
  0xFF4E8179,
  0xFFF495A1,
  0xFF5E8F6C,
  0xFFAC568A,
  0xFF81B446,
  0xFFDB2777,
  0xFF018C89,
  0xFFE7D5BB,
  0xFF2563EB,
  0xFFCA8A04,
  0xFF6B5E8B,
  0xFFF5D75B,
  0xFF5470BD,
  0xFFF8D6A1,
  0xFFA5DAEB,
  0xFFFFA66A,
  0xFF0D9488,
  0xFFEA580C,
  0xFF126352,
  0xFFFD742D,
  0xFF01795D,
  0xFFFF5A21,
  0xFF6FDBA1,
  0xFF5F383C,
  0xFF16A34A,
  0xFFDC2626,
  0xFF0A3E68,
  0xFFFDFAE9,
];

class Notes extends Table {
  TextColumn get id => text()();
  TextColumn get notebookId => text().references(Notebooks, #id)();
  TextColumn get title => text()();
  TextColumn get content => text()();
  TextColumn get format => text().withDefault(const Constant('markdown'))();
  TextColumn get assetRefs => text().withDefault(const Constant(''))();
  TextColumn get headingIndex => text().withDefault(const Constant(''))();
  IntColumn get sortKey => integer().nullable()();
  TextColumn get lock => text().nullable()();
  IntColumn get createAt => integer()();
  IntColumn get updateAt => integer()();
  IntColumn get syncModifiedAt => integer().withDefault(const Constant(0))();
  IntColumn get deletedAt => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class NoteVersions extends Table {
  TextColumn get id => text()();
  TextColumn get noteId => text().references(Notes, #id)();
  TextColumn get title => text()();
  TextColumn get content => text()();
  TextColumn get assetRefs => text().withDefault(const Constant(''))();
  IntColumn get createAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

class SyncState extends Table {
  TextColumn get id => text()();
  TextColumn get kind => text()();
  TextColumn get baseJson => text()();
  IntColumn get syncedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

class SyncConflicts extends Table {
  TextColumn get noteId => text()();
  TextColumn get json => text()();
  IntColumn get createAt => integer()();

  @override
  Set<Column> get primaryKey => {noteId};
}

class Tombstones extends Table {
  TextColumn get id => text()();
  TextColumn get kind => text()();
  IntColumn get deletedAt => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

int _compareSortKey(int? a, int? b) {
  if (a == null && b == null) {
    return 0;
  }
  if (a == null) {
    return 1;
  }
  if (b == null) {
    return -1;
  }
  return a.compareTo(b);
}

class NotebookNotEmptyException implements Exception {
  NotebookNotEmptyException(this.noteCount);

  final int noteCount;

  @override
  String toString() => 'notebook still has $noteCount notes';
}

@DriftDatabase(tables: [
  Notebooks,
  Notes,
  NoteVersions,
  Settings,
  SyncState,
  SyncConflicts,
  Tombstones,
])
class AppDb extends _$AppDb {
  AppDb(super.executor, {int Function()? clock})
      : clock = clock ?? _systemClock;

  final int Function() clock;

  static int _systemClock() => DateTime.now().millisecondsSinceEpoch;

  static const _uuid = Uuid();
  static const defaultRetentionDays = 90;
  static const trashRetentionKey = 'trashRetentionDays';
  static const versionRetentionKey = 'versionRetentionDays';
  static const searchScopeKey = 'searchScope';
  static const paneWidthSidebarKey = 'paneWidth:sidebar';
  static const paneWidthListKey = 'paneWidth:list';
  static const noteColumnWidthKey = 'noteColumnWidth';
  static const assetWidthPrefix = 'assetWidth:';
  static const pdfCollapsedPrefix = 'pdfCollapsed:';
  static const mdCollapsedPrefix = 'mdCollapsed:';
  static const uiFontKey = 'uiFont';
  static const localFontsKey = 'localFonts';
  static const uiFontScaleKey = 'uiFontScale';
  static const noteFontSizeKey = 'noteFontSize';
  static const lastOpenNotePrefix = 'lastOpenNote:';
  static const allNotesScopeKey = 'all';
  static const trashScopeKey = 'trash';
  static const lastViewScopeKey = 'lastViewScope';
  static const lastViewNoteKey = 'lastViewNote';
  static const narrowStartupKey = 'narrowStartup';
  static const themeModeKey = 'themeMode';
  static const sidebarHiddenKey = 'sidebarHidden';
  static const searchExcludeNotesPrefix = 'searchExcludeNotes:';
  static const searchScopeUpdateAtKey = 'searchScopeUpdateAt';
  static const searchExcludeUpdateAtPrefix = 'searchExcludeUpdateAt:';
  static const bgThemeKey = 'bgTheme';
  static const bgScopeKey = 'bgScope';
  static const bgShapesKey = 'bgShapes';
  static const bgRandomThemeKey = 'bgRandomTheme';
  static const defaultNoteFormatKey = 'defaultNoteFormat';
  static const noteFormatMarkdown = 'markdown';
  static const noteFormatRichtext = 'richtext';
  static const clipEnabledKey = 'clipEnabled';
  static const clipPortKey = 'clipPort';
  static const clipTokenKey = 'clipToken';
  static const msPerDay = 86400000;
  static const versionCoalesceWindowMs = 10 * 60 * 1000;
  static const syncProtocolKey = 'syncProtocol';
  static const syncWebdavUrlKey = 'syncWebdavUrl';
  static const syncWebdavUserKey = 'syncWebdavUser';
  static const syncWebdavPassKey = 'syncWebdavPass';
  static const syncWebdavPathKey = 'syncWebdavPath';
  static const syncOssEndpointKey = 'syncOssEndpoint';
  static const syncOssBucketKey = 'syncOssBucket';
  static const syncOssAkKey = 'syncOssAk';
  static const syncOssSkKey = 'syncOssSk';
  static const syncOssPrefixKey = 'syncOssPrefix';
  static const syncPollMinutesKey = 'syncPollMinutes';
  static const syncLossProtectKey = 'syncLossProtect';
  static const syncDeviceIdKey = 'syncDeviceId';
  static const syncDeviceNameKey = 'syncDeviceName';
  static const syncManifestCacheKey = 'syncManifestCache';
  static const syncManifestEtagKey = 'syncManifestEtag';
  static const syncLastAtKey = 'syncLastAt';
  static const syncProtocolOff = 'off';
  static const syncProtocolWebdav = 'webdav';
  static const syncProtocolOss = 'oss';
  static const syncKindNote = 'note';
  static const syncKindNotebook = 'notebook';
  static const tombstoneRetentionDays = 90;
  static const syncSegMigratedKey = 'syncSegMigrated';
  static const syncUploadCursorMsKey = 'syncSegUploadCursorMs';
  static const syncLastCompactAtKey = 'syncSegLastCompactAt';
  static const syncDeviceSeqPrefix = 'syncSegDeviceSeq:';
  static const syncDeviceSeenPrefix = 'syncSegDeviceSeen:';
  static const syncBlobOrphanPrefix = 'syncSegBlobOrphan:';
  static const syncLegacyImportedKey = 'syncSegLegacyImported';
  static const syncSegRetentionDays = 90;
  static const syncPushBatchLimit = 500;
  static const syncCompactIntervalMs = 24 * 3600 * 1000;
  static const syncKindAppLock = 'appLock';
  static const syncKindPrivacy = 'privacy';
  static const syncKindSearchScope = 'searchScope';
  static const syncKindSearchExclude = 'searchExclude';
  static const syncRequestTimeout = Duration(seconds: 15);
  static const syncPollMinutesMax = 1440;
  static const appLockKey = 'appLock';
  static const privacySpaceKey = 'privacySpace';
  static const appBackgroundLockKey = 'appBackgroundLock';
  static const appBlurLockKey = 'appBlurLock';
  static const lockLeaseMinutesKey = 'lockLeaseMinutes';
  static const lockBioKey = 'lockBio';
  static const lockBioSpaceKey = 'lockBioSpace';
  static const trustSystemLockKey = 'trustSystemLock';
  static const lockFailCountKey = 'lockFailCount';
  static const lockCooldownUntilKey = 'lockCooldownUntil';
  static const spaceIdKey = 'spaceId';
  static const spaceParentKey = 'spaceParent';
  static const lockFailMax = 5;
  static const lockCooldownMs = 60000;

  static QueryExecutor openExecutor({String name = 'onenote'}) => driftDatabase(
        name: name,
        native: DriftNativeOptions(
          databaseDirectory: () async =>
              defaultTargetPlatform == TargetPlatform.macOS
                  ? getApplicationSupportDirectory()
                  : getApplicationDocumentsDirectory(),
          setup: (db) {
            db.execute('PRAGMA busy_timeout=5000');
            db.execute('PRAGMA journal_mode=WAL');
          },
        ),
        web: DriftWebOptions(
          sqlite3Wasm: Uri.parse('sqlite3.wasm'),
          driftWorker: Uri.parse('drift_worker.js'),
        ),
      );

  static String spaceDbName(String spaceId) => 'onenote_space_$spaceId';

  @override
  int get schemaVersion => 11;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.addColumn(notebooks, notebooks.color);
            final rows = await customSelect(
                    'SELECT id FROM notebooks ORDER BY create_at ASC')
                .get();
            for (var i = 0; i < rows.length; i++) {
              await (update(notebooks)
                    ..where((t) => t.id.equals(rows[i].read<String>('id'))))
                  .write(NotebooksCompanion(
                      color: Value(notebookPalette[i % notebookPalette.length])));
            }
          }
          if (from < 3) {
            final rows = await customSelect(
                    'SELECT id FROM notebooks ORDER BY create_at ASC')
                .get();
            for (var i = 0; i < rows.length; i++) {
              await (update(notebooks)
                    ..where((t) => t.id.equals(rows[i].read<String>('id'))))
                  .write(NotebooksCompanion(
                      color: Value(notebookPalette[i % notebookPalette.length])));
            }
            developer.log(
                'done, v3 迁移按新色板重排笔记本颜色, notebookCount: ${rows.length}');
          }
          if (from < 4) {
            await _addColumnIfAbsent(m, notebooks, notebooks.sortKey);
            await _addColumnIfAbsent(m, notes, notes.sortKey);
          }
          if (from < 5) {
            await m.createTable(syncState);
            await m.createTable(syncConflicts);
            await m.createTable(tombstones);
            await customStatement(
                'CREATE INDEX IF NOT EXISTS note_versions_note_id '
                'ON note_versions (note_id)');
          }
          if (from < 6) {
            await _addColumnIfAbsent(m, notebooks, notebooks.lock);
            await _addColumnIfAbsent(m, notes, notes.lock);
          }
          if (from < 7) {
            await _addColumnIfAbsent(m, notes, notes.format);
          }
          if (from < 8) {
            await _addColumnIfAbsent(m, notes, notes.assetRefs);
            await _addColumnIfAbsent(m, noteVersions, noteVersions.assetRefs);
          }
          if (from < 9) {
            await _addColumnIfAbsent(m, notes, notes.headingIndex);
            var filled = 0;
            for (final row in await select(notes).get()) {
              if (ContentCipher.isEncrypted(row.content)) {
                continue;
              }
              final text = markdownHeadingSearchText(row.content);
              if (text.isEmpty) {
                continue;
              }
              await (update(notes)..where((t) => t.id.equals(row.id)))
                  .write(NotesCompanion(headingIndex: Value(text)));
              filled++;
            }
            developer.log('done, v9 迁移回填明文笔记标题索引, filled: $filled');
          }
          if (from < 10) {
            final cols =
                await customSelect('PRAGMA table_info(notebooks)').get();
            if (!cols.any((r) => r.data['name'] == 'type')) {
              await customStatement(
                  "ALTER TABLE notebooks ADD COLUMN type TEXT NOT NULL DEFAULT 'normal'");
            }
          }
          if (from < 11) {
            await _addColumnIfAbsent(m, notes, notes.syncModifiedAt);
            await _addColumnIfAbsent(m, notebooks, notebooks.syncModifiedAt);
            await customStatement(
                'UPDATE notes SET sync_modified_at = MAX(update_at, COALESCE(deleted_at, 0))');
            await customStatement(
                'UPDATE notebooks SET sync_modified_at = update_at');
            developer.log('done, v11 迁移回填同步游标列 syncModifiedAt');
          }
        },
      );

  Future<void> _addColumnIfAbsent(
      Migrator m, TableInfo table, GeneratedColumn column) async {
    final rows = await customSelect(
            'PRAGMA table_info(${table.aliasedName})')
        .get();
    final exists = rows.any((r) => r.data['name'] == column.name);
    if (exists) {
      developer.log(
          'skip, 迁移加列跳过, 列已存在(历史迁移中断留下的中间态), table: ${table.aliasedName}, column: ${column.name}');
      return;
    }
    await m.addColumn(table, column);
  }

  Future<Notebook> createNotebook(String name) async {
    final now = clock();
    final id = _uuid.v4();
    final existing = await listNotebooks();
    final color = notebookPalette[existing.length % notebookPalette.length];
    int? sortKey;
    if (existing.any((n) => n.sortKey != null)) {
      sortKey = existing
              .map((n) => n.sortKey)
              .whereType<int>()
              .reduce((a, b) => a > b ? a : b) +
          1;
    }
    await into(notebooks).insert(NotebooksCompanion.insert(
        id: id,
        name: name,
        color: Value(color),
        sortKey: Value(sortKey),
        createAt: now,
        updateAt: now,
        syncModifiedAt: Value(now)));
    developer.log(
        'done, 笔记本已创建, notebookId: $id, name: $name, color: $color, sortKey: $sortKey');
    return (select(notebooks)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> renameNotebook(String id, String name) async {
    await (update(notebooks)..where((t) => t.id.equals(id))).write(
        NotebooksCompanion(
            name: Value(name),
            updateAt: Value(clock()),
            syncModifiedAt: Value(clock())));
  }

  Future<void> setNotebookColor(String id, int color) async {
    final row =
        await (select(notebooks)..where((t) => t.id.equals(id))).getSingle();
    if (row.color == color) {
      developer.log('skip, 笔记本颜色未变更不写入, notebookId: $id');
      return;
    }
    await (update(notebooks)..where((t) => t.id.equals(id))).write(
        NotebooksCompanion(
            color: Value(color),
            updateAt: Value(clock()),
            syncModifiedAt: Value(clock())));
    developer.log(
        'done, 笔记本颜色已更新, notebookId: $id, old: ${row.color}, new: $color');
  }

  Future<Notebook?> findNotebook(String id) =>
      (select(notebooks)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<void> setNotebookLock(String id, String? lockJson) async {
    await (update(notebooks)..where((t) => t.id.equals(id))).write(
        NotebooksCompanion(
            lock: Value(lockJson),
            updateAt: Value(clock()),
            syncModifiedAt: Value(clock())));
    developer.log(
        'done, 笔记本密码已更新, notebookId: $id, locked: ${lockJson != null}');
  }

  Future<void> setNoteLock(String id, String? lockJson) async {
    await (update(notes)..where((t) => t.id.equals(id))).write(
        NotesCompanion(
            lock: Value(lockJson),
            updateAt: Value(clock()),
            syncModifiedAt: Value(clock())));
    developer.log('done, 笔记密码已更新, noteId: $id, locked: ${lockJson != null}');
  }

  Future<void> deleteNotebook(String id) async {
    final countExp = notes.id.count();
    final query = selectOnly(notes)
      ..addColumns([countExp])
      ..where(notes.notebookId.equals(id));
    final count = await query.map((row) => row.read(countExp)!).getSingle();
    if (count > 0) {
      final err = NotebookNotEmptyException(count);
      developer.log(
          'fail, 笔记本非空禁止删除, notebookId: $id, noteCount: $count, err: $err');
      throw err;
    }
    await (delete(notebooks)..where((t) => t.id.equals(id))).go();
    await addTombstone(id, syncKindNotebook);
    developer.log('done, 笔记本已删除, notebookId: $id');
  }

  Future<List<Notebook>> listNotebooks() async {
    final rows = await (select(notebooks)
          ..orderBy([(t) => OrderingTerm.asc(t.createAt)]))
        .get();
    if (rows.any((n) => n.sortKey != null)) {
      rows.sort((a, b) {
        final byKey = _compareSortKey(a.sortKey, b.sortKey);
        return byKey != 0 ? byKey : a.createAt.compareTo(b.createAt);
      });
    }
    return rows;
  }

  Future<void> moveNotebook(String id, int delta) async {
    final rows = await listNotebooks();
    final index = rows.indexWhere((n) => n.id == id);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= rows.length) {
      developer.log(
          'skip, 笔记本移动越界, notebookId: $id, index: $index, delta: $delta, total: ${rows.length}');
      return;
    }
    await transaction(() async {
      final now = clock();
      if (rows.any((n) => n.sortKey == null)) {
        for (var i = 0; i < rows.length; i++) {
          await (update(notebooks)..where((t) => t.id.equals(rows[i].id)))
              .write(NotebooksCompanion(
                  sortKey: Value(i), syncModifiedAt: Value(now)));
        }
      }
      final aKey = rows[index].sortKey ?? index;
      final bKey = rows[target].sortKey ?? target;
      await (update(notebooks)..where((t) => t.id.equals(rows[index].id)))
          .write(NotebooksCompanion(
              sortKey: Value(bKey), syncModifiedAt: Value(now)));
      await (update(notebooks)..where((t) => t.id.equals(rows[target].id)))
          .write(NotebooksCompanion(
              sortKey: Value(aKey), syncModifiedAt: Value(now)));
    });
    developer.log('done, 笔记本已移动, notebookId: $id, from: $index, to: $target');
  }

  static Set<String> assetKeysOf(String content, String assetRefs) {
    if (assetRefs.isNotEmpty) {
      return assetRefs.split(',').where((k) => k.isNotEmpty).toSet();
    }
    if (ContentCipher.isEncrypted(content)) {
      return {};
    }
    return AttachmentStore.referencedIds(content);
  }

  static String encodeAssetKeys(Iterable<String> keys) =>
      (keys.toList()..sort()).join(',');

  Future<Note> createNote(String notebookId,
      {String title = '',
      String content = '',
      String format = noteFormatMarkdown}) async {
    final now = clock();
    final id = _uuid.v4();
    final refs = ContentCipher.isEncrypted(content)
        ? ''
        : encodeAssetKeys(AttachmentStore.referencedIds(content));
    final siblings = await (select(notes)
          ..where((t) => t.notebookId.equals(notebookId)))
        .get();
    int? sortKey;
    if (siblings.any((n) => n.sortKey != null)) {
      sortKey = siblings
              .map((n) => n.sortKey)
              .whereType<int>()
              .reduce((a, b) => a < b ? a : b) -
          1;
    }
    final headingIndex = ContentCipher.isEncrypted(content)
        ? ''
        : await markdownHeadingSearchTextAsync(content);
    await into(notes).insert(NotesCompanion.insert(
        id: id,
        notebookId: notebookId,
        title: title,
        content: content,
        format: Value(format),
        assetRefs: Value(refs),
        headingIndex: Value(headingIndex),
        sortKey: Value(sortKey),
        createAt: now,
        updateAt: now,
        syncModifiedAt: Value(now)));
    await _insertVersion(id, title, content, now, assetRefs: refs);
    developer.log(
        'done, 笔记已创建, noteId: $id, notebookId: $notebookId, sortKey: $sortKey, format: $format');
    return getNote(id);
  }

  Future<void> setNoteFormat(String id, String format) async {
    final note = await getNote(id);
    if (note.format == format) {
      developer.log('skip, 笔记格式未变化, noteId: $id, format: $format');
      return;
    }
    await (update(notes)..where((t) => t.id.equals(id))).write(NotesCompanion(
        format: Value(format),
        updateAt: Value(clock()),
        syncModifiedAt: Value(clock())));
    developer.log(
        'done, 笔记格式已切换, noteId: $id, ${note.format} -> $format');
  }

  Future<Note> getNote(String id) =>
      (select(notes)..where((t) => t.id.equals(id))).getSingle();

  Future<Note?> findNote(String id) =>
      (select(notes)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<bool> saveNote(String id, String title, String content,
      {bool coalesce = true, String? assetRefs}) async {
    final current = await getNote(id);
    if (current.title == title && current.content == content) {
      developer.log('skip, 内容未变更不记版本, noteId: $id');
      return false;
    }
    final refs = assetRefs ??
        (ContentCipher.isEncrypted(content)
            ? current.assetRefs
            : encodeAssetKeys(AttachmentStore.referencedIds(content)));
    final now = clock();
    final headingIndex = ContentCipher.isEncrypted(content)
        ? null
        : await markdownHeadingSearchTextAsync(content);
    await (update(notes)..where((t) => t.id.equals(id))).write(NotesCompanion(
        title: Value(title),
        content: Value(content),
        assetRefs: Value(refs),
        headingIndex: headingIndex == null
            ? const Value.absent()
            : Value(headingIndex),
        updateAt: Value(now),
        syncModifiedAt: Value(now)));
    final latest = await (select(noteVersions)
          ..where((t) => t.noteId.equals(id))
          ..orderBy([(t) => OrderingTerm.desc(t.createAt)])
          ..limit(1))
        .getSingleOrNull();
    final latestAge = latest == null ? null : now - latest.createAt;
    if (coalesce &&
        latest != null &&
        now - latest.createAt < versionCoalesceWindowMs) {
      await (update(noteVersions)..where((t) => t.id.equals(latest.id)))
          .write(NoteVersionsCompanion(
              title: Value(title),
              content: Value(content),
              assetRefs: Value(refs)));
      developer.log(
          'hit, 窗口内改动并入上一版不新增, noteId: $id, versionId: ${latest.id}, 距上一版ms: $latestAge, 窗口ms: $versionCoalesceWindowMs');
      return true;
    }
    final versionId =
        await _insertVersion(id, title, content, now, assetRefs: refs);
    developer.log(
        'done, 笔记已保存并记新版, noteId: $id, versionId: $versionId, coalesce: $coalesce, 距上一版ms: $latestAge, 窗口ms: $versionCoalesceWindowMs');
    return true;
  }

  Future<String> _insertVersion(
      String noteId, String title, String content, int at,
      {String assetRefs = ''}) async {
    final id = _uuid.v4();
    await into(noteVersions).insert(NoteVersionsCompanion.insert(
        id: id,
        noteId: noteId,
        title: title,
        content: content,
        assetRefs: Value(assetRefs),
        createAt: at));
    return id;
  }

  Future<void> rewriteNoteContent(
      String id, String content, String assetRefs) async {
    final headingIndex = ContentCipher.isEncrypted(content)
        ? null
        : await markdownHeadingSearchTextAsync(content);
    await (update(notes)..where((t) => t.id.equals(id))).write(NotesCompanion(
        content: Value(content),
        assetRefs: Value(assetRefs),
        syncModifiedAt: Value(clock()),
        headingIndex: headingIndex == null
            ? const Value.absent()
            : Value(headingIndex)));
    developer.log('done, 笔记内容表示已重写(加密/解密不记版本), noteId: $id, encrypted: ${ContentCipher.isEncrypted(content)}');
  }

  Future<void> markNoteSyncModified(String id) async {
    await (update(notes)..where((t) => t.id.equals(id)))
        .write(NotesCompanion(syncModifiedAt: Value(clock())));
  }

  Future<void> markNotebookSyncModified(String id) async {
    await (update(notebooks)..where((t) => t.id.equals(id)))
        .write(NotebooksCompanion(syncModifiedAt: Value(clock())));
  }

  Future<void> rewriteVersionContent(
      String id, String content, String assetRefs) async {
    await (update(noteVersions)..where((t) => t.id.equals(id)))
        .write(NoteVersionsCompanion(
            content: Value(content), assetRefs: Value(assetRefs)));
  }

  Future<List<NoteVersion>> allVersions() => select(noteVersions).get();

  Future<void> setNoteHeadingIndex(String id, String text) async {
    await (update(notes)..where((t) => t.id.equals(id)))
        .write(NotesCompanion(headingIndex: Value(text)));
  }

  Future<List<Note>> listEncryptedNotes() => (select(notes)
        ..where((t) => t.deletedAt.isNull())
        ..where((t) => t.content.like('enc:v1:%')))
      .get();

  Future<void> softDeleteNote(String id) async {
    final now = clock();
    await (update(notes)..where((t) => t.id.equals(id))).write(NotesCompanion(
        deletedAt: Value(now), syncModifiedAt: Value(now)));
    developer.log('done, 笔记已移入回收站, noteId: $id');
  }

  Future<void> restoreNote(String id) async {
    await (update(notes)..where((t) => t.id.equals(id))).write(NotesCompanion(
        deletedAt: const Value(null), syncModifiedAt: Value(clock())));
    developer.log('done, 笔记已从回收站恢复, noteId: $id');
  }

  Future<void> hardDeleteNote(String id) async {
    await transaction(() async {
      final versions =
          await (delete(noteVersions)..where((t) => t.noteId.equals(id))).go();
      await (delete(notes)..where((t) => t.id.equals(id))).go();
      await (delete(syncConflicts)..where((t) => t.noteId.equals(id))).go();
      developer.log('done, 笔记已彻底删除, noteId: $id, deletedVersions: $versions');
    });
    await removeSyncState(id);
  }

  Future<void> addTombstone(String id, String kind) =>
      addTombstoneAt(id, kind, clock());

  Future<void> addTombstoneAt(String id, String kind, int deletedAt) async {
    await into(tombstones).insertOnConflictUpdate(TombstonesCompanion.insert(
        id: id, kind: kind, deletedAt: deletedAt));
    developer.log('done, 已记墓碑, id: $id, kind: $kind, deletedAt: $deletedAt');
  }

  Future<List<Tombstone>> listTombstones() => select(tombstones).get();

  Future<void> removeTombstone(String id) async {
    await (delete(tombstones)..where((t) => t.id.equals(id))).go();
    developer.log('done, 墓碑已移除(实体复活), id: $id');
  }

  Future<String> deviceId() async {
    final saved = await getSetting(syncDeviceIdKey);
    if (saved != null && saved.isNotEmpty) {
      return saved;
    }
    final id = _uuid.v4();
    await setSetting(syncDeviceIdKey, id);
    developer.log('done, 已生成本机同步设备 id, deviceId: $id');
    return id;
  }

  Future<Map<String, SyncStateData>> syncStateMap() async => {
        for (final row in await select(syncState).get()) row.id: row,
      };

  Future<SyncStateData?> syncStateOf(String id) =>
      (select(syncState)..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<int> clearSyncStates() => delete(syncState).go();

  Future<List<SyncStateData>> syncStatesOfKinds(List<String> kinds) =>
      (select(syncState)..where((t) => t.kind.isIn(kinds))).get();

  Future<void> setSyncState(
      String id, String kind, Map<String, dynamic> baseJson) async {
    await into(syncState).insertOnConflictUpdate(SyncStateCompanion.insert(
        id: id,
        kind: kind,
        baseJson: jsonEncode(baseJson),
        syncedAt: clock()));
  }

  Future<void> removeSyncState(String id) async {
    await (delete(syncState)..where((t) => t.id.equals(id))).go();
  }

  Future<({String title, String content})?> syncBaseContent(String id) async {
    final row = await (select(syncState)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    if (row == null || row.kind != syncKindNote) {
      return null;
    }
    final parsed = jsonDecode(row.baseJson) as Map<String, dynamic>;
    return (
      title: parsed['title'] as String? ?? '',
      content: parsed['content'] as String? ?? '',
    );
  }

  Future<Map<String, dynamic>?> getConflict(String noteId) async {
    final row = await (select(syncConflicts)
          ..where((t) => t.noteId.equals(noteId)))
        .getSingleOrNull();
    return row == null
        ? null
        : jsonDecode(row.json) as Map<String, dynamic>;
  }

  Future<Set<String>> conflictNoteIds() async =>
      (await select(syncConflicts).get()).map((r) => r.noteId).toSet();

  Future<void> setConflict(String noteId, Map<String, dynamic> payload) async {
    await into(syncConflicts).insertOnConflictUpdate(
        SyncConflictsCompanion.insert(
            noteId: noteId, json: jsonEncode(payload), createAt: clock()));
    developer.log('hit, 已记录同步冲突等待裁决, noteId: $noteId');
  }

  Future<void> removeConflict(String noteId) async {
    await (delete(syncConflicts)..where((t) => t.noteId.equals(noteId))).go();
    developer.log('done, 同步冲突已裁决移除, noteId: $noteId');
  }

  Future<void> applyRemoteNote(
      String id,
      String notebookId,
      String title,
      String content,
      int? sortKey,
      int createAt,
      int updateAt,
      int? deletedAt,
      {String? lock,
      String format = noteFormatMarkdown,
      String assetRefs = ''}) async {
    await transaction(() async {
      await into(notes).insertOnConflictUpdate(NotesCompanion.insert(
          id: id,
          notebookId: notebookId,
          title: title,
          content: content,
          format: Value(format),
          assetRefs: Value(assetRefs),
          sortKey: Value(sortKey),
          lock: Value(lock),
          createAt: createAt,
          updateAt: updateAt,
          syncModifiedAt: const Value(0),
          deletedAt: Value(deletedAt)));
      await _insertVersion(id, title, content, updateAt, assetRefs: assetRefs);
    });
    developer.log(
        'done, 远端笔记已应用本地, noteId: $id, updateAt: $updateAt, trashed: ${deletedAt != null}');
  }

  Future<void> applyRemoteNotebook(String id, String name, int color,
      int? sortKey, int createAt, int updateAt,
      {String? lock}) async {
    await into(notebooks).insertOnConflictUpdate(NotebooksCompanion.insert(
        id: id,
        name: name,
        color: Value(color),
        sortKey: Value(sortKey),
        lock: Value(lock),
        createAt: createAt,
        updateAt: updateAt,
        syncModifiedAt: const Value(0)));
    developer.log('done, 远端笔记本已应用本地, notebookId: $id, name: $name');
  }

  Future<void> applyRemoteHardDeleteNote(String id) async {
    await transaction(() async {
      final versions =
          await (delete(noteVersions)..where((t) => t.noteId.equals(id))).go();
      await (delete(notes)..where((t) => t.id.equals(id))).go();
      await (delete(syncConflicts)..where((t) => t.noteId.equals(id))).go();
      developer.log(
          'done, 远端删除已应用本地, noteId: $id, deletedVersions: $versions');
    });
    await removeSyncState(id);
  }

  Future<void> applyRemoteHardDeleteNotebook(String id) async {
    var cascaded = 0;
    await transaction(() async {
      final rows = await (selectOnly(notes)
            ..addColumns([notes.id])
            ..where(notes.notebookId.equals(id)))
          .get();
      for (final row in rows) {
        final noteId = row.read(notes.id)!;
        await (delete(noteVersions)..where((t) => t.noteId.equals(noteId)))
            .go();
        await (delete(syncConflicts)..where((t) => t.noteId.equals(noteId)))
            .go();
        await removeSyncState('$syncKindNote/$noteId');
      }
      cascaded = rows.length;
      if (cascaded > 0) {
        await (delete(notes)..where((t) => t.notebookId.equals(id))).go();
      }
      await (delete(notebooks)..where((t) => t.id.equals(id))).go();
    });
    await clearLastOpenNote(id);
    await removeSyncState(id);
    developer.log(
        'done, 远端删除笔记本已应用本地, notebookId: $id, cascadedNotes: $cascaded');
  }

  Future<void> wipeForRebuild() async {
    await transaction(() async {
      await delete(noteVersions).go();
      await delete(notes).go();
      await delete(notebooks).go();
      await delete(syncState).go();
      await delete(syncConflicts).go();
      await delete(tombstones).go();
      await (delete(settings)
            ..where((t) => t.key.like('$lastOpenNotePrefix%')))
          .go();
      await deleteSetting(lastViewNoteKey);
    });
    developer.log('done, 以远端为准重建: 本地笔记数据已清空');
  }

  Future<List<Note>> listNotes({String? notebookId}) async {
    final query = select(notes)
      ..where((t) => t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.updateAt)]);
    if (notebookId != null) {
      query.where((t) => t.notebookId.equals(notebookId));
    }
    final rows = await query.get();
    if (notebookId != null && rows.any((n) => n.sortKey != null)) {
      rows.sort((a, b) {
        final byKey = _compareSortKey(a.sortKey, b.sortKey);
        return byKey != 0 ? byKey : b.updateAt.compareTo(a.updateAt);
      });
    }
    return rows;
  }

  Future<void> moveNote(String id, int delta) async {
    final note = await getNote(id);
    final rows = await listNotes(notebookId: note.notebookId);
    final index = rows.indexWhere((n) => n.id == id);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= rows.length) {
      developer.log(
          'skip, 笔记移动越界, noteId: $id, index: $index, delta: $delta, total: ${rows.length}');
      return;
    }
    final now = clock();
    await transaction(() async {
      if (rows.any((n) => n.sortKey == null)) {
        for (var i = 0; i < rows.length; i++) {
          await (update(notes)..where((t) => t.id.equals(rows[i].id)))
              .write(NotesCompanion(
                  sortKey: Value(i), syncModifiedAt: Value(now)));
        }
        final trashed = await (select(notes)
              ..where((t) =>
                  t.notebookId.equals(note.notebookId) &
                  t.deletedAt.isNotNull())
              ..orderBy([(t) => OrderingTerm.desc(t.deletedAt)]))
            .get();
        for (var i = 0; i < trashed.length; i++) {
          await (update(notes)..where((t) => t.id.equals(trashed[i].id)))
              .write(NotesCompanion(
                  sortKey: Value(rows.length + i), syncModifiedAt: Value(now)));
        }
      }
      final aKey = rows[index].sortKey ?? index;
      final bKey = rows[target].sortKey ?? target;
      await (update(notes)..where((t) => t.id.equals(rows[index].id)))
          .write(NotesCompanion(
              sortKey: Value(bKey), syncModifiedAt: Value(now)));
      await (update(notes)..where((t) => t.id.equals(rows[target].id)))
          .write(NotesCompanion(
              sortKey: Value(aKey), syncModifiedAt: Value(now)));
    });
    developer.log(
        'done, 笔记已移动, noteId: $id, notebookId: ${note.notebookId}, from: $index, to: $target');
  }

  Future<void> reorderNote(String id, int newIndex) async {
    final note = await getNote(id);
    final rows = await listNotes(notebookId: note.notebookId);
    final index = rows.indexWhere((n) => n.id == id);
    if (index < 0) {
      developer.log('skip, 笔记不在列表中无法排序, noteId: $id');
      return;
    }
    final target = newIndex.clamp(0, rows.length - 1);
    if (target == index) {
      developer.log(
          'skip, 笔记排序位置未变, noteId: $id, index: $index, newIndex: $newIndex');
      return;
    }
    final ordered = [...rows];
    final moved = ordered.removeAt(index);
    ordered.insert(target, moved);
    final backfill = rows.any((n) => n.sortKey == null);
    final trashed = backfill
        ? await (select(notes)
              ..where((t) =>
                  t.notebookId.equals(note.notebookId) &
                  t.deletedAt.isNotNull())
              ..orderBy([(t) => OrderingTerm.desc(t.deletedAt)]))
            .get()
        : const <Note>[];
    final now = clock();
    await transaction(() async {
      for (var i = 0; i < ordered.length; i++) {
        if (ordered[i].sortKey != i) {
          await (update(notes)..where((t) => t.id.equals(ordered[i].id)))
              .write(NotesCompanion(
                  sortKey: Value(i), syncModifiedAt: Value(now)));
        }
      }
      for (var i = 0; i < trashed.length; i++) {
        await (update(notes)..where((t) => t.id.equals(trashed[i].id)))
            .write(NotesCompanion(
                sortKey: Value(rows.length + i), syncModifiedAt: Value(now)));
      }
    });
    developer.log(
        'done, 笔记已拖动排序, noteId: $id, notebookId: ${note.notebookId}, from: $index, to: $target, backfill: $backfill');
  }

  Future<void> assignNotesToNotebook(List<String> ids, String notebookId) async {
    if (ids.isEmpty) {
      return;
    }
    final siblings = await (select(notes)
          ..where((t) => t.notebookId.equals(notebookId)))
        .get();
    final manual = siblings.any((n) => n.sortKey != null);
    final minKey = manual
        ? siblings
            .map((n) => n.sortKey)
            .whereType<int>()
            .reduce((a, b) => a < b ? a : b)
        : 0;
    final now = clock();
    await transaction(() async {
      for (var i = 0; i < ids.length; i++) {
        await (update(notes)..where((t) => t.id.equals(ids[i])))
            .write(NotesCompanion(
                notebookId: Value(notebookId),
                sortKey: Value(manual ? minKey - ids.length + i : null),
                updateAt: Value(now),
                syncModifiedAt: Value(now)));
      }
    });
    developer.log(
        'done, 笔记归属已变更, count: ${ids.length}, notebookId: $notebookId, manual: $manual, noteIds: $ids');
  }

  Future<List<Note>> listAllNotes() => select(notes).get();

  Future<List<Note>> notesChangedAfter(int afterMs) =>
      (select(notes)
            ..where((t) => t.syncModifiedAt.isBiggerOrEqualValue(afterMs)))
          .get();

  Future<List<Notebook>> notebooksChangedAfter(int afterMs) =>
      (select(notebooks)
            ..where((t) => t.syncModifiedAt.isBiggerOrEqualValue(afterMs)))
          .get();

  Future<int> maxSyncModifiedAt() async {
    var max = 0;
    for (final query in [
      'SELECT MAX(sync_modified_at) AS m FROM notes',
      'SELECT MAX(sync_modified_at) AS m FROM notebooks',
      'SELECT MAX(deleted_at) AS m FROM tombstones',
    ]) {
      final row = await customSelect(query).getSingleOrNull();
      final value = row?.read<int?>('m') ?? 0;
      if (value > max) {
        max = value;
      }
    }
    return max;
  }

  Future<List<Note>> listTrash() => (select(notes)
        ..where((t) => t.deletedAt.isNotNull())
        ..orderBy([(t) => OrderingTerm.desc(t.deletedAt)]))
      .get();

  Future<List<Note>> searchNotes(String query, Set<String> scope,
      {Set<String> excludedNotes = const {}}) async {
    if (query.isEmpty) {
      return [];
    }
    final escaped = query
        .replaceAll('\\', '\\\\')
        .replaceAll('%', '\\%')
        .replaceAll('_', '\\_');
    final pattern = '%$escaped%';
    final selection = select(notes)
      ..where((t) => t.deletedAt.isNull())
      ..where((t) =>
          t.title.like(pattern, escapeChar: '\\') |
          t.content.like(pattern, escapeChar: '\\') |
          t.headingIndex.like(pattern, escapeChar: '\\'))
      ..orderBy([(t) => OrderingTerm.desc(t.updateAt)]);
    if (scope.isNotEmpty) {
      selection.where((t) => t.notebookId.isIn(scope));
    }
    if (excludedNotes.isNotEmpty) {
      selection.where((t) => t.id.isNotIn(excludedNotes));
    }
    return selection.get();
  }

  Future<Set<String>> allAttachmentRefs() async {
    final refs = <String>{};
    final noteRows = await (selectOnly(notes)
          ..addColumns([notes.content, notes.assetRefs]))
        .get();
    for (final row in noteRows) {
      refs.addAll(assetKeysOf(
          row.read(notes.content)!, row.read(notes.assetRefs) ?? ''));
    }
    final versionRows = await (selectOnly(noteVersions)
          ..addColumns([noteVersions.content, noteVersions.assetRefs]))
        .get();
    for (final row in versionRows) {
      refs.addAll(assetKeysOf(row.read(noteVersions.content)!,
          row.read(noteVersions.assetRefs) ?? ''));
    }
    return refs;
  }

  Future<List<NoteVersion>> listVersions(String noteId) =>
      (select(noteVersions)
            ..where((t) => t.noteId.equals(noteId))
            ..orderBy([(t) => OrderingTerm.desc(t.createAt)]))
          .get();

  Future<NoteVersion> getVersion(String id) =>
      (select(noteVersions)..where((t) => t.id.equals(id))).getSingle();

  Future<bool> restoreVersion(String noteId, String versionId) async {
    final version = await getVersion(versionId);
    developer.log(
        'hit, 恢复历史版本, noteId: $noteId, versionId: $versionId, versionCreateAt: ${version.createAt}');
    return saveNote(noteId, version.title, version.content,
        coalesce: false,
        assetRefs: version.assetRefs.isEmpty ? null : version.assetRefs);
  }

  Future<String?> getSetting(String key) async =>
      (await (select(settings)..where((t) => t.key.equals(key)))
          .getSingleOrNull())
      ?.value;

  Future<void> setSetting(String key, String value) => into(settings)
      .insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));

  Future<void> deleteSetting(String key) =>
      (delete(settings)..where((t) => t.key.equals(key))).go();

  Future<Map<String, String>> settingsWithPrefix(String prefix) async {
    final rows = await (select(settings)
          ..where((t) => t.key.like('$prefix%')))
        .get();
    return {for (final row in rows) row.key: row.value};
  }

  Future<Map<String, String>> allSettings() async {
    final rows = await select(settings).get();
    return {for (final row in rows) row.key: row.value};
  }

  Future<void> wipeSpaceData() async {
    await transaction(() async {
      await delete(noteVersions).go();
      await delete(syncConflicts).go();
      await delete(syncState).go();
      await delete(tombstones).go();
      await delete(notes).go();
      await delete(notebooks).go();
      await delete(settings).go();
    });
    developer.log('done, 空间数据库已清空');
  }

  Future<void> setLastOpenNote(String scopeKey, String noteId) =>
      setSetting('$lastOpenNotePrefix$scopeKey', noteId);

  Future<void> clearLastOpenNote(String scopeKey) => (delete(settings)
        ..where((t) => t.key.equals('$lastOpenNotePrefix$scopeKey')))
      .go();

  Future<Map<String, String>> listLastOpenNotes() async {
    final rows = await (select(settings)
          ..where((t) => t.key.like('$lastOpenNotePrefix%')))
        .get();
    return {
      for (final row in rows)
        row.key.substring(lastOpenNotePrefix.length): row.value
    };
  }

  Future<int> retentionDays(String key) async =>
      int.tryParse(await getSetting(key) ?? '') ?? defaultRetentionDays;

  Future<void> purgeExpired() async {
    final now = clock();
    final trashDays = await retentionDays(trashRetentionKey);
    final versionDays = await retentionDays(versionRetentionKey);
    final trashCutoff = now - trashDays * msPerDay;
    final versionCutoff = now - versionDays * msPerDay;
    await transaction(() async {
      final expired = await (select(notes)
            ..where((t) => t.deletedAt.isSmallerThanValue(trashCutoff)))
          .get();
      for (final note in expired) {
        await hardDeleteNote(note.id);
        await addTombstone(note.id, syncKindNote);
      }
      final versions = await (delete(noteVersions)
            ..where((t) => t.createAt.isSmallerThanValue(versionCutoff)))
          .go();
      final tombstoneCutoff = now - tombstoneRetentionDays * msPerDay;
      final staleTombstones = await (delete(tombstones)
            ..where((t) => t.deletedAt.isSmallerThanValue(tombstoneCutoff)))
          .go();
      developer.log(
          'done, 过期清理完成, purgedNotes: ${expired.length}, purgedVersions: $versions, staleTombstones: $staleTombstones, trashDays: $trashDays, versionDays: $versionDays, tombstoneDays: $tombstoneRetentionDays');
    });
  }
}