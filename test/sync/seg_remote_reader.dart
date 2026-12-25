import 'dart:convert';

import 'package:onenote/sync/seg_record.dart';

import 'fake_remote_store.dart';

List<SegRecord> allRemoteRecords(FakeRemoteStore remote) {
  final records = <SegRecord>[];
  for (final entry in remote.objects.entries) {
    final key = entry.key;
    if (!key.startsWith('devices/')) {
      continue;
    }
    final body = utf8.decode(entry.value);
    if (key.endsWith('.jsonl')) {
      records.addAll(SegLayout.decodeSegment(body));
    } else if (key.contains('/baseline-')) {
      records.addAll(SegLayout.decodeBaseline(body));
    }
  }
  return records;
}

SegRecord? remoteNoteRecord(FakeRemoteStore remote, String noteId) {
  SegRecord? best;
  for (final record in allRemoteRecords(remote)) {
    if (record.table != 'note' || record.id != noteId) {
      continue;
    }
    if (best == null || record.winsOver(best)) {
      best = record;
    }
  }
  return best;
}

String? remoteNoteContent(FakeRemoteStore remote, String noteId) {
  final record = remoteNoteRecord(remote, noteId);
  if (record == null || record.deleted) {
    return null;
  }
  return record.payload['content'] as String?;
}

bool remoteNoteTombstoned(FakeRemoteStore remote, String noteId) {
  final record = remoteNoteRecord(remote, noteId);
  return record != null && record.deleted;
}

bool remoteHasLiveNote(FakeRemoteStore remote, String noteId) {
  final record = remoteNoteRecord(remote, noteId);
  return record != null && !record.deleted;
}

bool remoteHasLiveNotebook(FakeRemoteStore remote, String notebookId) {
  SegRecord? best;
  for (final record in allRemoteRecords(remote)) {
    if (record.table != 'notebook' || record.id != notebookId) {
      continue;
    }
    if (best == null || record.winsOver(best)) {
      best = record;
    }
  }
  return best != null && !best.deleted;
}

List<String> segmentKeys(FakeRemoteStore remote) => remote.objects.keys
    .where((key) => key.startsWith('devices/') && key.endsWith('.jsonl'))
    .toList()
  ..sort();