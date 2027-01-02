import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

import '../data/app_db.dart';
import '../data/app_log.dart';
import '../data/attachment_store.dart';
import '../data/content_cipher.dart';
import '../data/password_lock.dart';
import '../state/content_vault.dart';
import 'diff3.dart';
import 'manifest_engine.dart';
import 'remote_store.dart';
import 'seg_record.dart';
import 'sync_manifest.dart';

export 'manifest_engine.dart' show SyncOutcome;

class SyncEngine extends ChangeNotifier {
  SyncEngine(this.db,
      {AttachmentStore? Function()? attachments,
      this.storeOverride,
      this.vault})
      : _attachments = attachments ?? (() => null),
        legacy = SyncManifestEngine(db,
            attachments: attachments, storeOverride: storeOverride, vault: vault) {
    SyncManifestEngine.storeOverrideForTest = storeOverrideForTest;
  }

  final AppDb db;
  final AttachmentStore? Function() _attachments;
  final RemoteStore? storeOverride;
  static RemoteStore? storeOverrideForTest;
  final ContentVault? vault;
  Future<void> Function()? onMaintenance;
  final SyncManifestEngine legacy;

  static const manifestFile = SyncManifestEngine.manifestFile;

  bool get syncing => _ownSyncing || legacy.syncing;
  bool _ownSyncing = false;
  String? lastError;
  int? lastSyncAt;
  int remoteNoteCount = 0;
  int remoteNotebookCount = 0;
  int get pollMinutes => legacy.pollMinutes;
  bool get lossProtect => legacy.lossProtect;
  Set<String> conflictIds = {};

  RemoteStore? _store;
  String? _storeFingerprint;
  Future<SyncOutcome>? _inFlight;
  Future<SyncOutcome>? _followUp;
  bool _followUpRequested = false;
  int _backoffUntilMs = 0;
  bool _disposed = false;
  _CycleStats _stats = _CycleStats();

  static const Duration failureBackoff = Duration(seconds: 30);

  bool get inFailureBackoff => db.clock() < _backoffUntilMs;

  Future<void> init() async {
    legacy.onOutcome = _absorbLegacyOutcome;
    legacy.onChanged = _safeNotify;
    await legacy.init();
    conflictIds = await db.conflictNoteIds();
    lastSyncAt = legacy.lastSyncAt;
    remoteNoteCount = legacy.remoteNoteCount;
    remoteNotebookCount = legacy.remoteNotebookCount;
    _store = await buildStore();
    _storeFingerprint = await legacy.storeFingerprint();
    developer.log(
        'done, 段日志同步引擎就绪, pollMinutes: $pollMinutes, conflicts: ${conflictIds.length}');
  }

  void _absorbLegacyOutcome(SyncOutcome outcome) {
    lastSyncAt = legacy.lastSyncAt;
    remoteNoteCount = legacy.remoteNoteCount;
    remoteNotebookCount = legacy.remoteNotebookCount;
    conflictIds = legacy.conflictIds;
    lastError = outcome.error;
    if (outcome.error != null) {
      _backoffUntilMs = db.clock() + failureBackoff.inMilliseconds;
    }
    _safeNotify();
  }

  Future<RemoteStore?> buildStore() {
    SyncManifestEngine.storeOverrideForTest = storeOverrideForTest;
    return legacy.buildStore();
  }

  Future<void> provisionPrivacySpace(PrivacySpaceRef ref) =>
      legacy.provisionPrivacySpace(ref);

  Future<void> destroyPrivacySpaceData(String spaceId) async {
    await _destroySegSpaceData(spaceId);
    await legacy.destroyPrivacySpaceData(spaceId);
  }

  Future<void> _destroySegSpaceData(String spaceId) async {
    final store = await legacy.storeForSpace(spaceId);
    if (store == null) {
      return;
    }
    final keys = await store.listKeys('');
    for (final key in keys) {
      await store.remove(key);
    }
    developer.log('done, 远端隐私空间段日志已清理, spaceId: $spaceId, keys: ${keys.length}');
  }

  Future<void> syncLockMarkers() async {
    if (_disposed) {
      return;
    }
    final migrated = await db.getSetting(AppDb.syncSegMigratedKey) == '1';
    final store = _store ?? await buildStore();
    if (store == null) {
      await legacy.syncLockMarkers();
      _absorbLegacyOutcome(const SyncOutcome(ran: true));
      return;
    }
    try {
      final deviceId = await db.deviceId();
      final ids = await store.listDevices();
      if (ids.isEmpty) {
        await legacy.syncLockMarkers();
        _absorbLegacyOutcome(const SyncOutcome(ran: true));
        return;
      }
      PasswordLock? bestApp;
      PrivacySpaceRef? bestPrivacy;
      for (final id in ids) {
        final head = await _remoteHead(store, id);
        final ver = head?.headVer ?? 0;
        final seenKey =
            '${AppDb.syncDeviceSeenPrefix}$id:${AppDb.syncKindAppLock}';
        if (ver <= (int.tryParse(await db.getSetting(seenKey) ?? '') ?? 0)) {
          continue;
        }
        final records =
            await _deviceRecords(store, id, head!, fromVersion: ver);
        for (final record in records.reversed) {
          if (record.table == AppDb.syncKindAppLock &&
              record.id == 'app' &&
              bestApp == null) {
            bestApp = PasswordLock.fromJson(record.payload);
          }
          if (record.table == AppDb.syncKindPrivacy &&
              record.id == 'privacy' &&
              bestPrivacy == null) {
            bestPrivacy = PrivacySpaceRef.fromJson(record.payload);
          }
        }
        await db.setSetting(seenKey, '$ver');
      }
      final localApp = PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
      final localPrivacy =
          PrivacySpaceRef.parse(await db.getSetting(AppDb.privacySpaceKey));
      final mergedApp = legacy.newerLock(localApp, bestApp);
      final mergedPrivacy = legacy.newerPrivacy(localPrivacy, bestPrivacy);
      await legacy.adoptLockMarkers(mergedApp ?? localApp,
          mergedPrivacy ?? localPrivacy);
      if (migrated) {
        await _push();
      } else {
        unawaited(requestSync('lockMarkers'));
      }
      developer.log('done, 锁屏前段日志密码标记已对齐远端, device: $deviceId');
    } catch (err) {
      developer.log('skip, 锁屏前拉取密码标记失败回退本地离线解锁, err: $err');
    }
  }

  Future<void> reloadConfig() async {
    await legacy.reloadConfig();
    _store = await buildStore();
    _storeFingerprint = await legacy.storeFingerprint();
    conflictIds = legacy.conflictIds;
    _safeNotify();
  }

  Future<SyncOutcome> requestSync(String reason, {bool force = false}) {
    if (_disposed) {
      return Future.value(const SyncOutcome(ran: false));
    }
    if (!force && inFailureBackoff) {
      developer.log(
          'skip, 同步失败退避期内写操作只落本地不发起同步, reason: $reason, remainingMs: ${_backoffUntilMs - db.clock()}');
      return Future.value(const SyncOutcome(ran: false));
    }
    if (_inFlight != null) {
      developer.log('hit, 同步进行中合并为一次补跑, reason: $reason');
      _followUpRequested = true;
      return _followUp ??= _runFollowUp();
    }
    return _startRound(reason);
  }

  Future<SyncOutcome> _startRound(String reason) {
    final future = _run(reason);
    _inFlight = future;
    unawaited(future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    }));
    return future;
  }

  Future<SyncOutcome> _runFollowUp() async {
    while (_inFlight != null) {
      try {
        await _inFlight;
      } catch (_) {
        // 本轮结果由 outcome 携带, 等待方只需它结束
      }
      if (_disposed) {
        _followUp = null;
        _followUpRequested = false;
        return const SyncOutcome(ran: false);
      }
    }
    _followUp = null;
    final requested = _followUpRequested;
    _followUpRequested = false;
    if (!requested || _disposed) {
      return const SyncOutcome(ran: false);
    }
    if (inFailureBackoff) {
      developer.log(
          'skip, 补跑落入失败退避期取消, remainingMs: ${_backoffUntilMs - db.clock()}');
      return const SyncOutcome(ran: false);
    }
    return _startRound('coalesced');
  }

  void _ensureAlive() {
    if (_disposed) {
      throw const SyncAbort();
    }
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<SyncOutcome> _run(String reason) async {
    var outcome = const SyncOutcome(ran: true);
    var started = false;
    try {
      _ensureAlive();
      if (_store == null) {
        developer.log('skip, 未配置同步远端不执行, reason: $reason');
        return const SyncOutcome(ran: false);
      }
      final fingerprint = await legacy.storeFingerprint();
      _ensureAlive();
      if (fingerprint != _storeFingerprint) {
        _store = await buildStore();
        _storeFingerprint = fingerprint;
      }
      final store = _store;
      if (store == null) {
        developer.log('skip, 同步配置已失效不执行, reason: $reason');
        return const SyncOutcome(ran: false);
      }
      _ownSyncing = true;
      started = true;
      lastError = null;
      _stats = _CycleStats();
      _safeNotify();
      developer.log('recv, 段日志同步开始, reason: $reason, remote: ${store.describe}');
      if (!reason.startsWith('afterWrite:')) {
        await db.purgeExpired();
        final attachments = _attachments();
        if (attachments != null) {
          await attachments.purgeUnreferenced(await db.allAttachmentRefs());
        }
        final maintenance = onMaintenance;
        if (maintenance != null) {
          await maintenance();
        }
        _ensureAlive();
      }
      await migrateIfNeeded(store);
      _ensureAlive();
      await _syncOnce(store);
      _ensureAlive();
      lastSyncAt = db.clock();
      _backoffUntilMs = 0;
      await db.setSetting(AppDb.syncLastAtKey, '$lastSyncAt');
      outcome = SyncOutcome(
        ran: true,
        changedLocal: _stats.changedLocal,
        uploadedNotes: _stats.uploadedNotes,
        downloadedNotes: _stats.downloadedNotes,
        uploadedAssets: _stats.uploadedAssets,
        downloadedAssets: _stats.downloadedAssets,
        conflicts: (await db.conflictNoteIds()).length,
      );
      developer.log(
          'done, 段日志同步完成, reason: $reason, changedLocal: ${outcome.changedLocal}, uploadedNotes: ${outcome.uploadedNotes}, downloadedNotes: ${outcome.downloadedNotes}, uploadedAssets: ${outcome.uploadedAssets}, downloadedAssets: ${outcome.downloadedAssets}, conflicts: ${outcome.conflicts}');
    } on SyncAbort {
      developer.log('skip, 引擎已释放中止本轮同步, reason: $reason');
      outcome = const SyncOutcome(ran: false);
    } catch (err) {
      lastError = '$err';
      _backoffUntilMs = db.clock() + failureBackoff.inMilliseconds;
      outcome = SyncOutcome(ran: true, error: '$err');
      developer.log(
          'fail, 同步失败本地数据保持不动进入退避, reason: $reason, backoffMs: ${failureBackoff.inMilliseconds}, err: $err');
      AppLog.write('fail, 同步失败本地数据保持不动, reason: $reason, err: $err');
    } finally {
      if (started) {
        _ownSyncing = false;
        if (!_disposed) {
          try {
            conflictIds = await db.conflictNoteIds();
          } catch (err) {
            developer.log('skip, 收尾读取冲突失败忽略, err: $err');
          }
        }
        _safeNotify();
      }
    }
    return outcome;
  }

  Future<void> _syncOnce(RemoteStore store) async {
    await _pull(store);
    _ensureAlive();
    await _push(store: store);
    await _compactIfDue(store);
    final notes = await db.listAllNotes();
    remoteNoteCount = notes.where((n) => n.deletedAt == null).length;
    remoteNotebookCount = (await db.listNotebooks()).length;
  }

  Future<SegHead?> _remoteHead(RemoteStore store, String device) async {
    final read = await store.read(SegLayout.headKey(device));
    if (read.missing || read.object == null) {
      return null;
    }
    return SegLayout.decodeHead(utf8.decode(read.object!.bytes));
  }

  Future<List<SegRecord>> _deviceRecords(RemoteStore store, String device,
      SegHead head,
      {int fromVersion = 0}) async {
    final records = <SegRecord>[];
    if (head.baselineSeq > 0 && fromVersion <= head.baselineSeq) {
      final base = await store
          .read(SegLayout.baselineKey(device, head.baselineSeq));
      if (base.missing || base.object == null) {
        if (lossProtect) {
          throw StateError('远端基线缺失, device: $device, seq: ${head.baselineSeq}');
        }
        developer.log(
            'skip, 保护关闭基线缺失按可用数据继续, device: $device, seq: ${head.baselineSeq}');
      } else {
        records.addAll(SegLayout.decodeBaseline(utf8.decode(base.object!.bytes)));
      }
    }
    for (var seq = head.baselineSeq + 1; seq <= head.latestSeq; seq++) {
      final read = await store.read(SegLayout.segmentKey(device, seq));
      if (read.missing || read.object == null) {
        if (lossProtect) {
          throw StateError('远端段缺失, device: $device, seq: $seq');
        }
        developer.log('skip, 保护关闭段缺失按可用数据继续, device: $device, seq: $seq');
        continue;
      }
      records.addAll(SegLayout.decodeSegment(utf8.decode(read.object!.bytes)));
    }
    if (fromVersion > 0) {
      records.removeWhere((r) =>
          r.table == SegLayout.metaTable && r.updatedAt <= fromVersion);
    }
    return records;
  }

  Future<void> _pull(RemoteStore store) async {
    final deviceId = await db.deviceId();
    final ids = await store.listDevices();
    final incoming = <SegRecord>[];
    final advanced = <String, int>{};
    var anyHead = false;
    if (ids.contains(deviceId)) {
      anyHead = await _remoteHead(store, deviceId) != null;
    }
    for (final id in ids) {
      if (id == deviceId) {
        continue;
      }
      _ensureAlive();
      final head = await _remoteHead(store, id);
      if (head == null) {
        continue;
      }
      anyHead = true;
      final consumedKey = '${AppDb.syncDeviceSeqPrefix}$id';
      final consumed =
          int.tryParse(await db.getSetting(consumedKey) ?? '') ?? 0;
      if (consumed >= head.latestSeq) {
        continue;
      }
      if (head.baselineSeq > consumed) {
        developer.log(
            'skip, 设备离线超出保留窗口转重建, device: $id, consumed: $consumed, baselineSeq: ${head.baselineSeq}, retentionDays: ${AppDb.syncSegRetentionDays}');
        await _bootstrap(store, trigger: '离线超窗');
        return;
      }
      for (var seq = consumed + 1; seq <= head.latestSeq; seq++) {
        _ensureAlive();
        final read = await store.read(SegLayout.segmentKey(id, seq));
        if (read.missing || read.object == null) {
          developer.log('skip, 段已被压实清理转重建, device: $id, seq: $seq');
          await _bootstrap(store, trigger: '段404');
          return;
        }
        incoming.addAll(SegLayout.decodeSegment(utf8.decode(read.object!.bytes)));
        advanced[consumedKey] = seq;
      }
    }
    if (incoming.isNotEmpty) {
      await _applyRecords(incoming);
      for (final entry in advanced.entries) {
        await db.setSetting(entry.key, '${entry.value}');
      }
    }
    await _importLegacyOnce(store);
    if (!anyHead) {
      await _repushIfRemoteEmpty(store);
    }
  }

  Future<void> _importLegacyOnce(RemoteStore store) async {
    if (await db.getSetting(AppDb.syncLegacyImportedKey) == '1') {
      return;
    }
    final read = await store.read(manifestFile);
    if (read.missing || read.object == null) {
      await db.setSetting(AppDb.syncLegacyImportedKey, '1');
      return;
    }
    final manifest = SyncManifest.decode(utf8.decode(read.object!.bytes));
    if (manifest.isEmpty) {
      await db.setSetting(AppDb.syncLegacyImportedKey, '1');
      return;
    }
    final records = <SegRecord>[];
    for (final entry in manifest.notebooks.values) {
      records.add(SegRecord(
        table: AppDb.syncKindNotebook,
        id: entry.id,
        deleted: false,
        updatedAt: entry.updateAt,
        deviceId: entry.deviceId.isEmpty ? 'legacy' : entry.deviceId,
        payload: entry.toJson(),
      ));
    }
    for (final entry in manifest.notes.values) {
      final content = await legacy.readContent(store, entry.id);
      if (content == null) {
        developer.log('skip, 旧 manifest 正文缺失该笔记不导入, noteId: ${entry.id}');
        continue;
      }
      records.add(SegRecord(
        table: AppDb.syncKindNote,
        id: entry.id,
        deleted: false,
        updatedAt: entry.updateAt,
        deviceId: entry.deviceId.isEmpty ? 'legacy' : entry.deviceId,
        payload: {...entry.toJson(), 'content': content},
      ));
    }
    for (final tomb in manifest.tombstones.values) {
      records.add(SegRecord(
        table: tomb.kind,
        id: tomb.id,
        deleted: true,
        updatedAt: tomb.deletedAt,
        deviceId: 'legacy',
        payload: const {},
      ));
    }
    records.addAll(_metaRecordsFromManifest(manifest));
    await _uploadBlobs(records);
    await _applyRecords(records);
    await db.setSetting(AppDb.syncLegacyImportedKey, '1');
    developer.log('done, 旧 manifest 数据已一次性导入段日志, records: ${records.length}');
  }

  List<SegRecord> _metaRecordsFromManifest(SyncManifest manifest) {
    final records = <SegRecord>[];
    if (manifest.appLock != null) {
      records.add(SegRecord(
        table: AppDb.syncKindAppLock,
        id: 'app',
        deleted: false,
        updatedAt: (manifest.appLock!['updateAt'] as num?)?.toInt() ?? 0,
        deviceId: 'legacy',
        payload: manifest.appLock!,
      ));
    }
    if (manifest.privacy != null) {
      final lock = manifest.privacy!['lock'] as Map?;
      records.add(SegRecord(
        table: AppDb.syncKindPrivacy,
        id: 'privacy',
        deleted: false,
        updatedAt: ((lock?['updateAt'] as num?)?.toInt()) ?? 0,
        deviceId: 'legacy',
        payload: manifest.privacy!,
      ));
    }
    if (manifest.searchScope != null) {
      records.add(SegRecord(
        table: AppDb.syncKindSearchScope,
        id: 'scope',
        deleted: false,
        updatedAt: manifest.searchScopeUpdateAt,
        deviceId: 'legacy',
        payload: {'ids': manifest.searchScope!.toList()..sort()},
      ));
    }
    for (final entry in manifest.searchNoteExclusions.values) {
      records.add(SegRecord(
        table: AppDb.syncKindSearchExclude,
        id: entry.notebookId,
        deleted: false,
        updatedAt: entry.updateAt,
        deviceId: 'legacy',
        payload: {'ids': entry.excludedNotes.toList()..sort()},
      ));
    }
    return records;
  }

  Future<List<SegRecord>> _localSnapshot(String deviceId) async {
    final deviceName = await legacy.deviceName();
    final records = <SegRecord>[];
    for (final notebook in await db.listNotebooks()) {
      records.add(legacy.notebookRecord(notebook, deviceId, deviceName));
    }
    for (final note in await db.listAllNotes()) {
      records.add(await legacy.noteRecord(note, deviceId, deviceName));
    }
    for (final tomb in await db.listTombstones()) {
      records.add(SegRecord(
        table: tomb.kind,
        id: tomb.id,
        deleted: true,
        updatedAt: tomb.deletedAt,
        deviceId: deviceId,
        payload: const {},
      ));
    }
    records.addAll(await legacy.metaRecords(deviceId));
    return records;
  }

  Future<void> migrateIfNeeded(RemoteStore store) async {
    if (await db.getSetting(AppDb.syncSegMigratedKey) == '1') {
      return;
    }
    final deviceId = await db.deviceId();
    final snapshot = await _localSnapshot(deviceId);
    final head = await _remoteHead(store, deviceId);
    if (head != null) {
      final consumedKey = '${AppDb.syncDeviceSeqPrefix}$deviceId';
      if (await db.getSetting(consumedKey) == null) {
        await db.setSetting(consumedKey, '${head.latestSeq}');
        developer.log(
            'done, 远端已有本设备段日志按已消费对齐, device: $deviceId, latestSeq: ${head.latestSeq}');
      }
    } else if (snapshot.isNotEmpty) {
      await _writeBaseline(store, deviceId, snapshot, 1);
      developer.log(
          'done, 存量本地数据已迁成段日志基线, device: $deviceId, records: ${snapshot.length}');
    }
    final cursorMs = await db.maxSyncModifiedAt();
    await db.setSetting(AppDb.syncUploadCursorMsKey, '$cursorMs');
    await db.clearSyncStates();
    for (final record in snapshot) {
      await db.setSyncState(record.key, record.table, record.toJson());
    }
    await db.setSetting(AppDb.syncSegMigratedKey, '1');
  }

  Future<void> _writeBaseline(RemoteStore store, String deviceId,
      List<SegRecord> snapshot, int seq) async {
    final now = db.clock();
    await _uploadBlobs(snapshot);
    await store.write(
        SegLayout.baselineKey(deviceId, seq),
        Uint8List.fromList(
            utf8.encode(SegLayout.encodeBaseline(snapshot, now))));
    await store.write(
        SegLayout.headKey(deviceId),
        Uint8List.fromList(utf8.encode(SegLayout.encodeHead(SegHead(
            latestSeq: seq, baselineSeq: seq, compactAt: now, headVer: seq)))));
  }

  Future<void> _repushIfRemoteEmpty(RemoteStore store) async {
    final ids = await store.listDevices();
    for (final id in ids) {
      if (await _remoteHead(store, id) != null) {
        return;
      }
    }
    final deviceId = await db.deviceId();
    final snapshot = await _localSnapshot(deviceId);
    if (snapshot.isEmpty) {
      return;
    }
    developer.log(
        'skip, 远端无任何设备 head 但本地有数据, 保护本地并反向重建远端基线, records: ${snapshot.length}');
    await _writeBaseline(store, deviceId, snapshot, 1);
    final cursorMs = await db.maxSyncModifiedAt();
    await db.setSetting(AppDb.syncUploadCursorMsKey, '$cursorMs');
    _stats.changedLocal = true;
  }

  Future<int> _push({RemoteStore? store}) async {
    store ??= _store;
    if (store == null || await db.getSetting(AppDb.syncSegMigratedKey) != '1') {
      return 0;
    }
    final deviceId = await db.deviceId();
    var cursorMs =
        int.tryParse(await db.getSetting(AppDb.syncUploadCursorMsKey) ?? '') ?? 0;
    var total = 0;
    SegHead? head;
    while (true) {
      _ensureAlive();
      final items = await _collectChanges(cursorMs, deviceId);
      if (items.isEmpty) {
        break;
      }
      final batch = [for (final item in items) item.record];
      head ??= await _remoteHead(store, deviceId) ?? const SegHead(latestSeq: 0);
      final seq = head.latestSeq + 1;
      await _uploadBlobs(batch);
      await store.write(SegLayout.segmentKey(deviceId, seq),
          Uint8List.fromList(utf8.encode(SegLayout.encodeSegment(batch))));
      head = SegHead(
        latestSeq: seq,
        baselineSeq: head.baselineSeq,
        compactAt: head.compactAt,
        headVer: seq,
      );
      await store.write(SegLayout.headKey(deviceId),
          Uint8List.fromList(utf8.encode(SegLayout.encodeHead(head))));
      for (final record in batch) {
        await db.setSyncState(record.key, record.table, record.toJson());
        if (record.table == AppDb.syncKindNote && !record.deleted) {
          _stats.uploadedNotes++;
          developer.log(
              'done, 笔记已推送, noteId: ${record.id}, seq: $seq, contentBytes: ${utf8.encode(record.payload['content'] as String? ?? '').length}');
        }
      }
      final last = items.last;
      cursorMs = last.modifiedAt;
      await db.setSetting(AppDb.syncUploadCursorMsKey, '$cursorMs');
      total += batch.length;
      if (items.length < AppDb.syncPushBatchLimit) {
        break;
      }
    }
    return total;
  }

  Future<List<_PushItem>> _collectChanges(int cursorMs, String deviceId) async {
    final deviceName = await legacy.deviceName();
    final conflicts = await db.conflictNoteIds();
    final candidates = <_PushItem>[];
    for (final notebook
        in await db.notebooksChangedAfter(cursorMs)) {
      candidates.add(_PushItem(
          legacy.notebookRecord(notebook, deviceId, deviceName),
          notebook.syncModifiedAt));
    }
    for (final note
        in await db.notesChangedAfter(cursorMs)) {
      if (conflicts.contains(note.id)) {
        developer.log('skip, 笔记存在未裁决冲突不推送, noteId: ${note.id}');
        continue;
      }
      candidates.add(_PushItem(
          await legacy.noteRecord(note, deviceId, deviceName),
          note.syncModifiedAt));
    }
    for (final tomb in await db.listTombstones()) {
      if (tomb.deletedAt >= cursorMs) {
        candidates.add(_PushItem(
            SegRecord(
              table: tomb.kind,
              id: tomb.id,
              deleted: true,
              updatedAt: tomb.deletedAt,
              deviceId: deviceId,
              payload: const {},
            ),
            tomb.deletedAt));
      }
    }
    final metaRecords = await legacy.metaRecords(deviceId);
    final metaKeys = <String>{};
    for (final record in metaRecords) {
      metaKeys.add(record.key);
      final pruned = await _prunedMeta(record);
      candidates.add(_PushItem(pruned,
          pruned.updatedAt > cursorMs ? pruned.updatedAt : cursorMs + 1));
    }
    final metaKinds = [
      AppDb.syncKindAppLock,
      AppDb.syncKindPrivacy,
      AppDb.syncKindSearchScope,
      AppDb.syncKindSearchExclude,
    ];
    for (final state in await db.syncStatesOfKinds(metaKinds)) {
      if (metaKeys.contains(state.id)) {
        continue;
      }
      final at = db.clock() > cursorMs ? db.clock() : cursorMs + 1;
      candidates.add(_PushItem(
          SegRecord(
            table: state.kind,
            id: state.id.split('/').last,
            deleted: true,
            updatedAt: at,
            deviceId: deviceId,
            payload: const {},
          ),
          at));
      developer.log('done, 本地设置已删除随同步传播, key: ${state.id}');
    }
    final changed = <_PushItem>[];
    for (final item in candidates) {
      _ensureAlive();
      final record = item.record;
      if (record.table == AppDb.syncKindNote) {
        final pushed = await legacy.pushableNoteRecord(record);
        if (pushed == null) {
          continue;
        }
        if (await _matchesState(pushed)) {
          continue;
        }
        changed.add(_PushItem(pushed, item.modifiedAt));
        continue;
      }
      if (await _matchesState(record)) {
        continue;
      }
      changed.add(item);
    }
    changed.sort((a, b) {
      final byMs = a.modifiedAt.compareTo(b.modifiedAt);
      return byMs != 0 ? byMs : a.record.key.compareTo(b.record.key);
    });
    return changed.take(AppDb.syncPushBatchLimit).toList();
  }

  Future<SegRecord> _prunedMeta(SegRecord record) async {
    if (record.table != AppDb.syncKindSearchExclude &&
        record.table != AppDb.syncKindSearchScope) {
      return record;
    }
    final ids = [
      for (final id in (record.payload['ids'] as List? ?? const []))
        id as String,
    ];
    final deadNotes = <String>{
      for (final tomb in await db.listTombstones())
        if (tomb.kind == AppDb.syncKindNote) tomb.id,
    };
    final kept = <String>[];
    for (final id in ids) {
      if (record.table == AppDb.syncKindSearchExclude) {
        if (deadNotes.contains(id)) {
          continue;
        }
      } else {
        if (deadNotes.contains(id) || await db.findNotebook(id) == null) {
          continue;
        }
      }
      kept.add(id);
    }
    if (kept.length == ids.length) {
      return record;
    }
    final ts = db.clock() > record.updatedAt ? db.clock() : record.updatedAt + 1;
    if (record.table == AppDb.syncKindSearchExclude) {
      if (kept.isEmpty) {
        await db.deleteSetting(
            '${AppDb.searchExcludeNotesPrefix}${record.id}');
      } else {
        await db.setSetting(
            '${AppDb.searchExcludeNotesPrefix}${record.id}', kept.join(','));
      }
      await db.setSetting(
          '${AppDb.searchExcludeUpdateAtPrefix}${record.id}', '$ts');
    } else {
      await db.setSetting(AppDb.searchScopeKey, kept.join(','));
      await db.setSetting(AppDb.searchScopeUpdateAtKey, '$ts');
    }
    developer.log(
        'done, 搜索选择清理已删对象, kind: ${record.table}, id: ${record.id}, removed: ${ids.length - kept.length}, updateAt: ${record.updatedAt} -> $ts');
    return SegRecord(
      table: record.table,
      id: record.id,
      deleted: false,
      updatedAt: ts,
      deviceId: record.deviceId,
      payload: {'ids': kept},
    );
  }

  Future<void> _clearSearchSelectionSettings() async {
    final settings = await db.allSettings();
    for (final key in settings.keys) {
      if (key == AppDb.searchScopeKey ||
          key == AppDb.searchScopeUpdateAtKey ||
          key.startsWith(AppDb.searchExcludeNotesPrefix) ||
          key.startsWith(AppDb.searchExcludeUpdateAtPrefix)) {
        await db.deleteSetting(key);
      }
    }
  }

  Future<bool> _matchesState(SegRecord record) async {
    final state = await db.syncStateOf(record.key);
    if (state == null) {
      return false;
    }
    final base = SegRecord.fromJson(
        (jsonDecode(state.baseJson) as Map).cast<String, dynamic>());
    return sameSegPayload(record, base);
  }

  Future<bool> _keptRecordWon(SegRecord record) async {
    if (record.table == AppDb.syncKindNote) {
      final note = await db.findNote(record.id);
      return note != null &&
          note.updateAt == record.updatedAt &&
          note.content == record.payload['content'];
    }
    if (record.table == AppDb.syncKindNotebook) {
      final notebook = await db.findNotebook(record.id);
      return notebook != null &&
          sameSegPayload(record,
              legacy.notebookRecord(notebook, '', await legacy.deviceName()));
    }
    return record.table == AppDb.syncKindAppLock ||
        record.table == AppDb.syncKindPrivacy ||
        record.table == AppDb.syncKindSearchScope ||
        record.table == AppDb.syncKindSearchExclude;
  }

  Future<void> _uploadBlobs(List<SegRecord> batch) async {
    final store = _store;
    final attachments = _attachments();
    if (store == null || attachments == null) {
      return;
    }
    final ids = <String>{};
    for (final record in batch) {
      if (record.table != AppDb.syncKindNote || record.deleted) {
        continue;
      }
      for (final id in (record.payload['assets'] as List? ?? const [])) {
        ids.add(id as String);
      }
    }
    for (final id in ids) {
      _ensureAlive();
      final file = attachments.keyFileOf(id);
      if (!await file.exists()) {
        developer.log('skip, 本地附件缺失无法上传, assetId: $id');
        continue;
      }
      final isEnc = id.startsWith(AttachmentStore.encPrefix);
      final exists = await store.read(SegLayout.blobKey(id));
      final bytes = await attachments.readKey(id);
      if (bytes == null) {
        developer.log('skip, 本地附件缺失无法上传, assetId: $id');
        continue;
      }
      if (!exists.missing) {
        if (!isEnc || listEquals(exists.object?.bytes, bytes)) {
          continue;
        }
      }
      if (isEnc && !await legacy.canUploadEncryptedAsset(id)) {
        continue;
      }
      await store.write(SegLayout.blobKey(id), bytes);
      final name = await attachments.nameOfKey(id);
      if (name != null && name.isNotEmpty) {
        await store.write('${SegLayout.blobKey(id)}.name',
            Uint8List.fromList(utf8.encode(name)));
      }
      _stats.uploadedAssets++;
      developer.log('done, 附件已上传, assetId: $id, size: ${bytes.length}');
    }
  }

  Future<void> _downloadAssets(List<String> ids) async {
    final store = _store;
    final attachments = _attachments();
    if (store == null || attachments == null || ids.isEmpty) {
      return;
    }
    for (final id in ids) {
      if (await attachments.keyFileOf(id).exists()) {
        continue;
      }
      final read = await store.read(SegLayout.blobKey(id));
      if (read.missing || read.object == null) {
        developer.log('fail, 远端附件文件缺失跳过, assetId: $id');
        continue;
      }
      final nameRead = await store.read('${SegLayout.blobKey(id)}.name');
      final name = nameRead.missing || nameRead.object == null
          ? id
          : utf8.decode(nameRead.object!.bytes);
      if (id.startsWith(AttachmentStore.encPrefix)) {
        await attachments.saveRaw(id, read.object!.bytes, name);
      } else {
        await attachments.save(read.object!.bytes, name);
      }
      _stats.downloadedAssets++;
      developer.log(
          'done, 附件已下载, assetId: $id, size: ${read.object!.bytes.length}');
    }
  }

  List<SegRecord> _ordered(List<SegRecord> records) {
    final liveNotebooks = <SegRecord>[];
    final liveNotes = <SegRecord>[];
    final deadNotes = <SegRecord>[];
    final deadNotebooks = <SegRecord>[];
    final rest = <SegRecord>[];
    for (final record in records) {
      if (record.table == AppDb.syncKindNotebook) {
        (record.deleted ? deadNotebooks : liveNotebooks).add(record);
      } else if (record.table == AppDb.syncKindNote) {
        (record.deleted ? deadNotes : liveNotes).add(record);
      } else {
        rest.add(record);
      }
    }
    return [
      ...liveNotebooks,
      ...liveNotes,
      ...deadNotes,
      ...deadNotebooks,
      ...rest,
    ];
  }

  Future<void> _applyRecords(List<SegRecord> records) async {
    for (final record in _ordered(records)) {
      _ensureAlive();
      switch (record.table) {
        case AppDb.syncKindNotebook:
          await _applyNotebook(record);
        case AppDb.syncKindNote:
          await _applyNote(record);
        case AppDb.syncKindAppLock:
          await _applyAppLock(record);
        case AppDb.syncKindPrivacy:
          await _applyPrivacy(record);
        case AppDb.syncKindSearchScope:
          await _applySearchScope(record);
        case AppDb.syncKindSearchExclude:
          await _applySearchExclude(record);
        case SegLayout.metaTable:
          break;
        default:
          developer.log('skip, 未知段记录类型忽略, table: ${record.table}, id: ${record.id}');
      }
    }
  }

  Future<void> _applyNotebook(SegRecord record) async {
    final local = await db.findNotebook(record.id);
    final localTomb = await _tombstoneOf(record.id);
    if (record.deleted) {
      if (local != null) {
        final notesInside = (await db.listAllNotes())
            .where((n) => n.notebookId == record.id && n.deletedAt == null)
            .length;
        if (local.updateAt > record.updatedAt || notesInside > 0) {
          developer.log(
              'hit, 远端已删笔记本但本地有改动或非空按本地优先保留, notebookId: ${record.id}, notesInside: $notesInside');
          await db.setSyncState(record.key, record.table, record.toJson());
          return;
        }
        await db.applyRemoteHardDeleteNotebook(record.id);
      }
      if (localTomb == null || localTomb.deletedAt < record.updatedAt) {
        await db.addTombstoneAt(record.id, record.table, record.updatedAt);
      }
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      return;
    }
    if (localTomb != null && localTomb.deletedAt >= record.updatedAt) {
      return;
    }
    if (local != null) {
      final localRecord = SegRecord(
        table: AppDb.syncKindNotebook,
        id: local.id,
        deleted: false,
        updatedAt: local.updateAt,
        deviceId: '',
        payload: {
          'id': local.id,
          'name': local.name,
          'color': local.color,
          if (local.sortKey != null) 'sortKey': local.sortKey,
          if (local.lock != null) 'lock': local.lock,
          'createAt': local.createAt,
          'updateAt': local.updateAt,
        },
      );
      if (sameSegPayload(record, localRecord)) {
        await db.setSyncState(record.key, record.table, record.toJson());
        return;
      }
      if (!record.winsOver(localRecord)) {
        return;
      }
    }
    await db.applyRemoteNotebook(
        record.id,
        record.payload['name'] as String? ?? '',
        (record.payload['color'] as num?)?.toInt() ?? 0,
        (record.payload['sortKey'] as num?)?.toInt(),
        (record.payload['createAt'] as num?)?.toInt() ?? 0,
        record.updatedAt,
        lock: record.payload['lock'] as String?);
    if (localTomb != null) {
      await db.removeTombstone(record.id);
    }
    await db.setSyncState(record.key, record.table, record.toJson());
    _stats.changedLocal = true;
  }

  Future<Tombstone?> _tombstoneOf(String id) async {
    for (final tomb in await db.listTombstones()) {
      if (tomb.id == id) {
        return tomb;
      }
    }
    return null;
  }

  Future<void> _applyNote(SegRecord record) async {
    if (!record.deleted) {
      final notebookId = record.payload['notebookId'] as String? ?? '';
      if (await db.findNotebook(notebookId) == null) {
        developer.log(
            'skip, 笔记本记录缺失跳过孤儿笔记, noteId: ${record.id}, notebookId: $notebookId');
        return;
      }
    }
    final local = await db.findNote(record.id);
    final localTomb = await _tombstoneOf(record.id);
    if (record.deleted) {
      if (local != null) {
        final state = await db.syncStateOf(record.key);
        final baseAt = state == null
            ? null
            : ((jsonDecode(state.baseJson) as Map)['updatedAt'] as num?)
                ?.toInt();
        if (baseAt == null || local.updateAt > baseAt) {
          developer.log(
              'hit, 远端已删但本地基线后有改动按本地优先复活, noteId: ${record.id}, localUpdateAt: ${local.updateAt}, remoteDeletedAt: ${record.updatedAt}');
          return;
        }
        await db.applyRemoteHardDeleteNote(record.id);
      }
      if (localTomb == null || localTomb.deletedAt < record.updatedAt) {
        await db.addTombstoneAt(record.id, record.table, record.updatedAt);
      }
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      return;
    }
    if (localTomb != null && localTomb.deletedAt >= record.updatedAt) {
      return;
    }
    final remoteContent = record.payload['content'] as String? ?? '';
    final assets =
        [for (final id in (record.payload['assets'] as List? ?? const [])) id as String];
    final state = await db.syncStateOf(record.key);
    final base = state == null
        ? null
        : SegRecord.fromJson(
            (jsonDecode(state.baseJson) as Map).cast<String, dynamic>());
    if (local == null) {
      await _downloadAssets(assets);
      await db.applyRemoteNote(
          record.id,
          record.payload['notebookId'] as String? ?? '',
          record.payload['title'] as String? ?? '',
          remoteContent,
          (record.payload['sortKey'] as num?)?.toInt(),
          (record.payload['createAt'] as num?)?.toInt() ?? 0,
          record.updatedAt,
          (record.payload['deletedAt'] as num?)?.toInt(),
          lock: record.payload['lock'] as String?,
          format: record.payload['format'] as String? ?? 'markdown',
          assetRefs: AppDb.encodeAssetKeys(assets));
      if (localTomb != null) {
        await db.removeTombstone(record.id);
      }
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      _stats.downloadedNotes++;
      return;
    }
    final localRecord = await legacy.noteRecord(
        local, '', await legacy.deviceName());
    final localContent = localRecord.payload['content'] as String? ?? '';
    final baseContent = base?.payload['content'] as String?;
    if (localContent == remoteContent &&
        _metaEqual(localRecord.payload, record.payload)) {
      await db.setSyncState(record.key, record.table, record.toJson());
      return;
    }
    final localChanged = base == null ||
        localContent != baseContent ||
        !_metaEqual(localRecord.payload, base.payload);
    final remoteChanged = base == null ||
        remoteContent != baseContent ||
        !_metaEqual(record.payload, base.payload);
    if (localChanged && !remoteChanged) {
      return;
    }
    if (!localChanged) {
      if (!record.winsOver(localRecord)) {
        developer.log(
            'skip, 远端笔记记录更旧不覆盖本地也不吸收进基线, noteId: ${record.id}, remoteUpdateAt: ${record.updatedAt}, localUpdateAt: ${localRecord.updatedAt}');
        return;
      }
      await _downloadAssets(assets);
      await db.applyRemoteNote(
          record.id,
          record.payload['notebookId'] as String? ?? '',
          record.payload['title'] as String? ?? '',
          remoteContent,
          (record.payload['sortKey'] as num?)?.toInt(),
          (record.payload['createAt'] as num?)?.toInt() ?? 0,
          record.updatedAt,
          (record.payload['deletedAt'] as num?)?.toInt(),
          lock: record.payload['lock'] as String?,
          format: record.payload['format'] as String? ?? 'markdown',
          assetRefs: AppDb.encodeAssetKeys(assets));
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      _stats.downloadedNotes++;
      developer.log('done, 笔记拉取远端更新, noteId: ${record.id}');
      return;
    }
    await _mergeNote(record, local, localRecord, base, remoteContent, assets);
  }

  bool _metaEqual(Map<String, dynamic> a, Map<String, dynamic> b) {
    Map<String, dynamic> strip(Map<String, dynamic> json) =>
        Map<String, dynamic>.from(json)..remove('content');
    return canonicalJson(stripVolatilePayload(strip(a))) ==
        canonicalJson(stripVolatilePayload(strip(b)));
  }

  Future<void> _mergeNote(SegRecord record, Note local, SegRecord localRecord,
      SegRecord? base, String remoteContent, List<String> assets) async {
    var baseText = base?.payload['content'] as String? ?? '';
    var localText = local.content;
    var remoteText = remoteContent;
    String? mergeScope;
    if (ContentCipher.isEncrypted(baseText) ||
        ContentCipher.isEncrypted(localText) ||
        ContentCipher.isEncrypted(remoteText)) {
      final basePlain = await vault?.plainOfAsync(baseText);
      final localPlain = await vault?.plainOfAsync(localText);
      final remotePlain = await vault?.plainOfAsync(remoteText);
      if (basePlain == null || localPlain == null || remotePlain == null) {
        await db.setConflict(record.id, {
          'remoteMeta': record.payload,
          'remoteContent': remoteContent,
          'localUpdateAt': local.updateAt,
          'segments': [
            {'conflict': true, 'local': localText, 'remote': remoteText},
          ],
        });
        await _downloadAssets(assets);
        _stats.changedLocal = true;
        developer.log('hit, 加密笔记缺密钥无法合并保留两份待解锁裁决, noteId: ${record.id}');
        return;
      }
      baseText = basePlain;
      localText = localPlain;
      remoteText = remotePlain;
      mergeScope = ContentCipher.scopeOf(local.content) ??
          ContentCipher.scopeOf(remoteContent);
    }
    final merge = await diff3MergeAsync(baseText, localText, remoteText);
    final resolved = record.winsOver(localRecord) ? record : localRecord;
    if (!merge.hasConflict) {
      var merged = merge.autoMerged;
      var mergedRefs =
          AppDb.encodeAssetKeys(AttachmentStore.referencedIds(merged));
      if (mergeScope != null &&
          vault != null &&
          await vault!.canSealScope(mergeScope)) {
        await vault!.ensureEncryptedAssets(
            mergeScope, AttachmentStore.referencedIds(merged));
        merged = await vault!.sealContentAsync(merged, mergeScope);
        mergedRefs = vault!.assetKeysFor(mergeScope, merge.autoMerged);
      } else if (mergeScope != null) {
        developer.log(
            'skip, 缓存密钥盐与当前锁不匹配不做合并密封, noteId: ${record.id}, scope: $mergeScope');
      }
      await _downloadAssets(assets);
      final mergedUpdateAt = db.clock();
      await db.applyRemoteNote(
          record.id,
          resolved.payload['notebookId'] as String? ?? local.notebookId,
          resolved.payload['title'] as String? ?? local.title,
          merged,
          (resolved.payload['sortKey'] as num?)?.toInt(),
          local.createAt,
          mergedUpdateAt,
          (resolved.payload['deletedAt'] as num?)?.toInt(),
          lock: resolved.payload['lock'] as String?,
          format: resolved.payload['format'] as String? ?? 'markdown',
          assetRefs: mergedRefs);
      await db.markNoteSyncModified(record.id);
      await db.removeSyncState(record.key);
      _stats.changedLocal = true;
      developer.log(
          'done, 笔记双端改动 diff3 自动合并成功待推送, noteId: ${record.id}, mergedLength: ${merged.length}');
      return;
    }
    await db.setConflict(record.id, {
      'remoteMeta': record.payload,
      'remoteContent': remoteContent,
      'localUpdateAt': local.updateAt,
      'segments': [
        for (final segment in merge.segments)
          segment.isConflict
              ? {
                  'conflict': true,
                  'local': segment.local,
                  'remote': segment.remote,
                }
              : {'conflict': false, 'text': segment.text},
      ],
    });
    await _downloadAssets(assets);
    _stats.changedLocal = true;
    developer.log(
        'hit, 笔记双端改动存在冲突块进入裁决面板, noteId: ${record.id}, conflictCount: ${merge.conflictCount}');
  }

  Future<void> _applyAppLock(SegRecord record) async {
    if (record.id != 'app') {
      return;
    }
    final remote = PasswordLock.fromJson(record.payload);
    final local = PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
    final privacy =
        PrivacySpaceRef.parse(await db.getSetting(AppDb.privacySpaceKey));
    final winner = legacy.newerLock(local, remote);
    await legacy.adoptLockMarkers(winner ?? local, privacy);
    await db.setSyncState(record.key, record.table, record.toJson());
    _stats.changedLocal = true;
  }

  Future<void> _applyPrivacy(SegRecord record) async {
    if (record.id != 'privacy') {
      return;
    }
    final remote = PrivacySpaceRef.fromJson(record.payload);
    final local =
        PrivacySpaceRef.parse(await db.getSetting(AppDb.privacySpaceKey));
    final appLock = PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
    final winner = legacy.newerPrivacy(local, remote);
    await legacy.adoptLockMarkers(appLock, winner ?? local);
    await db.setSyncState(record.key, record.table, record.toJson());
    _stats.changedLocal = true;
  }

  Future<void> _applySearchScope(SegRecord record) async {
    if (record.id != 'scope') {
      return;
    }
    if (record.deleted) {
      await db.deleteSetting(AppDb.searchScopeKey);
      await db.deleteSetting(AppDb.searchScopeUpdateAtKey);
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      return;
    }
    final localTs = int.tryParse(
            await db.getSetting(AppDb.searchScopeUpdateAtKey) ?? '') ??
        0;
    if (localTs > record.updatedAt) {
      return;
    }
    final ids = [
      for (final id in (record.payload['ids'] as List? ?? const []))
        id as String,
    ]..sort();
    final desired = ids.join(',');
    final current = await db.getSetting(AppDb.searchScopeKey);
    if (localTs == record.updatedAt && current == desired) {
      await db.setSyncState(record.key, record.table, record.toJson());
      return;
    }
    await db.setSetting(AppDb.searchScopeKey, desired);
    await db.setSetting(AppDb.searchScopeUpdateAtKey, '${record.updatedAt}');
    await db.setSyncState(record.key, record.table, record.toJson());
    _stats.changedLocal = true;
    developer.log('done, 搜索范围已随远端更新, count: ${ids.length}');
  }

  Future<void> _applySearchExclude(SegRecord record) async {
    if (record.deleted) {
      await db.deleteSetting(
          '${AppDb.searchExcludeNotesPrefix}${record.id}');
      await db.deleteSetting(
          '${AppDb.searchExcludeUpdateAtPrefix}${record.id}');
      await db.setSyncState(record.key, record.table, record.toJson());
      _stats.changedLocal = true;
      return;
    }
    final localTs = int.tryParse(await db.getSetting(
            '${AppDb.searchExcludeUpdateAtPrefix}${record.id}') ??
        '') ??
        0;
    final localRaw = await db
        .getSetting('${AppDb.searchExcludeNotesPrefix}${record.id}');
    if (localTs > record.updatedAt) {
      return;
    }
    final state = await db.syncStateOf(record.key);
    final ids = [
      for (final id in (record.payload['ids'] as List? ?? const []))
        id as String,
    ];
    final deadNotes = <String>{
      for (final tomb in await db.listTombstones())
        if (tomb.kind == AppDb.syncKindNote) tomb.id,
    };
    final pruned = ids.where((id) => !deadNotes.contains(id)).toList()..sort();
    if (localTs == record.updatedAt &&
        localRaw == pruned.join(',') &&
        state != null) {
      return;
    }
    if (pruned.isEmpty) {
      await db.deleteSetting('${AppDb.searchExcludeNotesPrefix}${record.id}');
    } else {
      await db.setSetting(
          '${AppDb.searchExcludeNotesPrefix}${record.id}', pruned.join(','));
    }
    await db.setSetting('${AppDb.searchExcludeUpdateAtPrefix}${record.id}',
        '${record.updatedAt}');
    await db.setSyncState(record.key, record.table, record.toJson());
    _stats.changedLocal = true;
  }

  Future<void> _bootstrap(RemoteStore store, {required String trigger}) async {
    final deviceId = await db.deviceId();
    final deviceName = await legacy.deviceName();
    final pending = await _localSnapshot(deviceId);
    final ids = await store.listDevices();
    final heads = <String, SegHead>{};
    for (final id in ids) {
      final head = await _remoteHead(store, id);
      if (head != null) {
        heads[id] = head;
      }
    }
    if (heads.isEmpty) {
      developer.log(
          'skip, 远端无任何设备 head 不重建以保护本地数据, trigger: $trigger, remoteIds: ${ids.length}');
      await _push(store: store);
      return;
    }
    final gathered = <String, List<SegRecord>>{};
    var remoteCount = 0;
    for (final entry in heads.entries) {
      _ensureAlive();
      final records = await _deviceRecords(store, entry.key, entry.value);
      gathered[entry.key] = records;
      remoteCount += records.length;
    }
    if (lossProtect && remoteCount == 0) {
      developer.log(
          'skip, 远端 head 在但记录为空保护开启不重建保留本地, trigger: $trigger, heads: ${heads.length}, localPending: ${pending.length}');
      return;
    }
    final conflicts = await db.conflictNoteIds();
    await db.wipeForRebuild();
    await _clearSearchSelectionSettings();
    var rebuilt = 0;
    final all = [for (final entry in heads.entries) ...gathered[entry.key]!];
    await _applyRecords(all);
    for (final entry in heads.entries) {
      await db.setSetting(
          '${AppDb.syncDeviceSeqPrefix}${entry.key}', '${entry.value.latestSeq}');
      rebuilt += gathered[entry.key]!.length;
    }
    final conflictsNow = await db.conflictNoteIds();
    final kept = <SegRecord>[];
    for (final record in pending) {
      if (conflicts.contains(record.id) || conflictsNow.contains(record.id)) {
        continue;
      }
      if (!record.deleted && await _matchesState(record)) {
        continue;
      }
      kept.add(record);
    }
    for (final record in kept) {
      final prior = await db.syncStateOf(record.key);
      await _applyRecords([record]);
      if (record.deleted || !await _keptRecordWon(record)) {
        continue;
      }
      if (prior == null) {
        await db.removeSyncState(record.key);
      } else {
        await db.setSyncState(record.key, record.table,
            (jsonDecode(prior.baseJson) as Map).cast<String, dynamic>());
      }
      if (record.table == AppDb.syncKindNote) {
        await db.markNoteSyncModified(record.id);
      } else if (record.table == AppDb.syncKindNotebook) {
        await db.markNotebookSyncModified(record.id);
      }
    }
    await _importLegacyOnce(store);
    await _push(store: store);
    developer.log(
        'done, 基线重建完成, 触发: $trigger, rebuilt: $rebuilt, pendingKept: ${kept.length}, deviceName: $deviceName');
  }

  Future<void> _compactIfDue(RemoteStore store) async {
    final last =
        int.tryParse(await db.getSetting(AppDb.syncLastCompactAtKey) ?? '') ?? 0;
    final now = db.clock();
    if (now - last < AppDb.syncCompactIntervalMs) {
      return;
    }
    final deviceId = await db.deviceId();
    final head = await _remoteHead(store, deviceId);
    if (head != null && head.latestSeq > head.baselineSeq) {
      final cutoff = now - AppDb.syncSegRetentionDays * AppDb.msPerDay;
      final snapshot = (await _localSnapshot(deviceId))
          .where((r) =>
              r.deviceId == deviceId && (!r.deleted || r.updatedAt >= cutoff))
          .toList();
      final seq = head.latestSeq;
      await store.write(
          SegLayout.baselineKey(deviceId, seq),
          Uint8List.fromList(
              utf8.encode(SegLayout.encodeBaseline(snapshot, now))));
      await store.write(
          SegLayout.headKey(deviceId),
          Uint8List.fromList(utf8.encode(SegLayout.encodeHead(SegHead(
              latestSeq: seq, baselineSeq: seq, compactAt: now, headVer: seq)))));
      for (var s = head.baselineSeq + 1; s <= seq; s++) {
        await store.remove(SegLayout.segmentKey(deviceId, s));
      }
      developer.log(
          'done, 压实完成, snapshot: ${snapshot.length}, prunedSegs: ${seq - head.baselineSeq}, retentionDays: ${AppDb.syncSegRetentionDays}');
    }
    await db.setSetting(AppDb.syncLastCompactAtKey, '$now');
    try {
      await _collectBlobs(store, now);
    } catch (err) {
      developer.log('fail, blob 清理失败, err: $err');
    }
  }

  Future<void> _collectBlobs(RemoteStore store, int now) async {
    final blobs = await store.listBlobs();
    if (blobs.isEmpty) {
      return;
    }
    final cutoff = now - AppDb.syncSegRetentionDays * AppDb.msPerDay;
    final live = <String>{};
    final latestRef = <String, int>{};
    for (final note in await db.listAllNotes()) {
      for (final id in AppDb.assetKeysOf(note.content, note.assetRefs)) {
        if (note.deletedAt == null) {
          live.add(id);
        }
        if (note.updateAt > (latestRef[id] ?? 0)) {
          latestRef[id] = note.updateAt;
        }
      }
    }
    var deleted = 0;
    var grace = 0;
    for (final id in blobs) {
      if (id.endsWith('.name')) {
        continue;
      }
      final metaKey = '${AppDb.syncBlobOrphanPrefix}$id';
      if (live.contains(id)) {
        if ((await db.getSetting(metaKey) ?? '').isNotEmpty) {
          await db.deleteSetting(metaKey);
        }
        continue;
      }
      final ref = latestRef[id];
      if (ref != null && ref >= cutoff) {
        grace++;
        continue;
      }
      if (ref == null) {
        final firstSeen = int.tryParse(await db.getSetting(metaKey) ?? '');
        if (firstSeen == null) {
          await db.setSetting(metaKey, '$now');
          grace++;
          continue;
        }
        if (firstSeen >= cutoff) {
          grace++;
          continue;
        }
      }
      await store.remove(SegLayout.blobKey(id));
      await store.remove('${SegLayout.blobKey(id)}.name');
      await db.deleteSetting(metaKey);
      deleted++;
    }
    if (deleted > 0 || grace > 0) {
      developer.log(
          'done, blob 清理, deleted: $deleted, grace: $grace, retentionDays: ${AppDb.syncSegRetentionDays}');
    }
  }

  Future<bool> refreshStaleNoteBody(String noteId) async {
    final store = _store;
    final v = vault;
    if (store == null || v == null) {
      return false;
    }
    if (await db.getSetting(AppDb.syncSegMigratedKey) != '1') {
      return legacy.refreshStaleNoteBody(noteId);
    }
    try {
      final note = await db.findNote(noteId);
      if (note == null || !ContentCipher.isEncrypted(note.content)) {
        return false;
      }
      final scope = ContentCipher.scopeOf(note.content);
      if (scope == null || !v.hasKey(scope)) {
        return false;
      }
      final before = note.content;
      await _pull(store);
      final refreshed = await db.findNote(noteId);
      if (refreshed == null || refreshed.content == before) {
        return false;
      }
      if (await v.plainOfAsync(refreshed.content) == null) {
        developer.log('skip, 回源后密文仍解不开, noteId: $noteId');
        return false;
      }
      developer.log('done, 本地密文为旧盐版本已回源刷新, noteId: $noteId');
      return true;
    } catch (e) {
      developer.log('fail, 回源刷新密文失败, noteId: $noteId, err: $e');
      return false;
    }
  }

  Future<Uint8List?> refetchEncryptedAsset(String assetKey) async {
    final store = _store;
    final attachments = _attachments();
    if (store == null ||
        attachments == null ||
        !assetKey.startsWith(AttachmentStore.encPrefix)) {
      return null;
    }
    try {
      final read = await store.read(SegLayout.blobKey(assetKey));
      if (read.missing || read.object == null) {
        return null;
      }
      final bytes = read.object!.bytes;
      final local = await attachments.readKey(assetKey);
      if (local != null && listEquals(local, bytes)) {
        return null;
      }
      final name = await attachments.nameOfKey(assetKey) ?? assetKey;
      await attachments.saveRaw(assetKey, bytes, name);
      developer.log(
          'hit, 加密附件已回源覆盖本地旧盐密文, assetKey: $assetKey, size: ${bytes.length}');
      return bytes;
    } catch (e) {
      developer.log('fail, 回源刷新加密附件失败, assetKey: $assetKey, err: $e');
      return null;
    }
  }

  Future<String?> _plainForMerge(String text) async {
    if (!ContentCipher.isEncrypted(text)) {
      return text;
    }
    return vault?.plainOfAsync(text);
  }

  Future<void> resolveConflict(String noteId, List<bool> pickLocal) async {
    final payload = await db.getConflict(noteId);
    if (payload == null) {
      developer.log('skip, 冲突已不存在无需裁决, noteId: $noteId');
      return;
    }
    final segments = <Diff3Segment>[];
    for (final raw in (payload['segments'] as List)) {
      final segment = raw as Map<String, dynamic>;
      if (segment['conflict'] == true) {
        final localPlain =
            await _plainForMerge(segment['local'] as String? ?? '');
        final remotePlain =
            await _plainForMerge(segment['remote'] as String? ?? '');
        if (localPlain == null || remotePlain == null) {
          developer.log('skip, 加密冲突块缺密钥拒绝裁决保留待解锁, noteId: $noteId');
          return;
        }
        segments.add(Diff3Segment.conflict(localPlain, remotePlain));
      } else {
        final stablePlain =
            await _plainForMerge(segment['text'] as String? ?? '');
        if (stablePlain == null) {
          developer.log('skip, 加密冲突块缺密钥拒绝裁决保留待解锁, noteId: $noteId');
          return;
        }
        segments.add(Diff3Segment.stable(stablePlain));
      }
    }
    final merged = Diff3Result(segments).mergedWith(pickLocal);
    final remoteMeta =
        (payload['remoteMeta'] as Map).cast<String, dynamic>();
    final remoteAssets = [
      for (final item in (remoteMeta['assets'] as List? ?? [])) item as String,
    ];
    if (remoteAssets.isNotEmpty) {
      await _downloadAssets(remoteAssets);
    }
    final note = await db.getNote(noteId);
    var stored = merged;
    String? storedRefs;
    final noteLock = PasswordLock.parse(note.lock);
    String? scope;
    if (noteLock != null && noteLock.active) {
      scope = ContentCipher.noteScope(noteId);
    } else {
      final notebook = await db.findNotebook(note.notebookId);
      final notebookLock = PasswordLock.parse(notebook?.lock);
      if (notebookLock != null && notebookLock.active) {
        scope = ContentCipher.notebookScope(note.notebookId);
      }
    }
    if (scope != null &&
        (vault == null || !await vault!.canSealScope(scope))) {
      developer.log('skip, 缓存密钥盐与当前锁不匹配拒绝裁决, noteId: $noteId, scope: $scope');
      return;
    }
    if (scope != null && vault != null && vault!.hasKey(scope)) {
      await vault!
          .ensureEncryptedAssets(scope, AttachmentStore.referencedIds(merged));
      stored = await vault!.sealContentAsync(merged, scope);
      storedRefs = vault!.assetKeysFor(scope, merged);
    }
    await db.saveNote(noteId, note.title, stored,
        coalesce: false, assetRefs: storedRefs);
    await db.removeSyncState('${AppDb.syncKindNote}/$noteId');
    await db.removeConflict(noteId);
    conflictIds = await db.conflictNoteIds();
    _safeNotify();
    developer.log(
        'done, 冲突已按块裁决合并, noteId: $noteId, blocks: ${pickLocal.length}, mergedLength: ${merged.length}');
    await requestSync('conflictResolved');
  }

  Future<SyncOutcome> rebuildFromRemote() async {
    final store = _store ?? await buildStore();
    if (store == null) {
      developer.log('fail, 未配置同步远端无法重建');
      return const SyncOutcome(ran: false, error: '未配置同步远端');
    }
    developer.log('recv, 手动触发以远端为准重建段日志');
    _ownSyncing = true;
    lastError = null;
    _safeNotify();
    try {
      final ids = await store.listDevices();
      final heads = <String, SegHead>{};
      for (final id in ids) {
        final head = await _remoteHead(store, id);
        if (head != null) {
          heads[id] = head;
        }
      }
      if (heads.isEmpty) {
        if (lossProtect) {
          developer.log('fail, 远端无任何设备 head 保护开启拒绝重建');
          return const SyncOutcome(
              ran: true, error: '远端数据为空，已开启远端丢失保护，拒绝清空本地重建');
        }
        developer.log('done, 保护关闭远端为空按远端为准清空本地');
        await db.wipeForRebuild();
        final attachments = _attachments();
        if (attachments != null) {
          await attachments.purgeUnreferenced({});
        }
        await db.clearSyncStates();
        await db.setSetting(AppDb.syncUploadCursorMsKey, '0');
            return const SyncOutcome(ran: true, changedLocal: true);
      }
      final gathered = <String, List<SegRecord>>{};
      var remoteCount = 0;
      var noteCount = 0;
      for (final entry in heads.entries) {
        _ensureAlive();
        final records = await _deviceRecords(store, entry.key, entry.value);
        gathered[entry.key] = records;
        remoteCount += records.length;
        noteCount += records
            .where((r) => r.table == AppDb.syncKindNote && !r.deleted)
            .length;
      }
      if (lossProtect && remoteCount == 0) {
        developer.log('fail, 远端记录为空保护开启拒绝重建');
        return const SyncOutcome(
            ran: true, error: '远端数据为空，已开启远端丢失保护，拒绝清空本地重建');
      }
      await db.wipeForRebuild();
      await _clearSearchSelectionSettings();
      final attachments = _attachments();
      if (attachments != null) {
        await attachments.purgeUnreferenced({});
      }
      final all = [for (final entry in heads.entries) ...gathered[entry.key]!];
      await _applyRecords(all);
      for (final entry in heads.entries) {
        await db.setSetting('${AppDb.syncDeviceSeqPrefix}${entry.key}',
            '${entry.value.latestSeq}');
      }
      await db.setSetting(AppDb.syncUploadCursorMsKey, '0');
        await db.setSetting(AppDb.syncSegMigratedKey, '1');
      await db.setSetting(AppDb.syncLegacyImportedKey, '1');
      lastSyncAt = db.clock();
      await db.setSetting(AppDb.syncLastAtKey, '$lastSyncAt');
      developer.log('done, 以远端为准重建段日志完成, notes: $noteCount');
      return SyncOutcome(
          ran: true, changedLocal: true, downloadedNotes: noteCount);
    } on SyncAbort {
      return const SyncOutcome(ran: false);
    } catch (err) {
      lastError = '$err';
      developer.log('fail, 以远端为准重建失败, err: $err');
      AppLog.write('fail, 以远端为准重建失败, err: $err');
      return SyncOutcome(ran: true, error: '$err');
    } finally {
      _ownSyncing = false;
      if (!_disposed) {
        conflictIds = await db.conflictNoteIds();
      }
      _safeNotify();
    }
  }

  Future<bool> remoteHasData() async {
    final store = _store ?? await buildStore();
    if (store == null) {
      return false;
    }
    if (await db.getSetting(AppDb.syncSegMigratedKey) != '1') {
      final read = await store.read(manifestFile);
      return !read.missing;
    }
    for (final id in await store.listDevices()) {
      if (await _remoteHead(store, id) != null) {
        return true;
      }
    }
    final read = await store.read(manifestFile);
    return !read.missing;
  }

  @override
  void dispose() {
    _disposed = true;
    legacy.onOutcome = null;
    legacy.onChanged = null;
    legacy.dispose();
    super.dispose();
  }
}

class _PushItem {
  _PushItem(this.record, this.modifiedAt);

  final SegRecord record;
  final int modifiedAt;
}

class _CycleStats {
  bool changedLocal = false;
  int uploadedNotes = 0;
  int downloadedNotes = 0;
  int uploadedAssets = 0;
  int downloadedAssets = 0;
}