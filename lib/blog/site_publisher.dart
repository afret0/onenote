import 'dart:typed_data';

import 'github_store.dart';

const Set<String> siteKeepPaths = {
  'CNAME',
  'LICENSE',
  'README.md',
  'ts.html',
};

const List<String> siteKeepPrefixes = ['xml/'];

bool sitePathKept(String path) =>
    siteKeepPaths.contains(path) ||
    siteKeepPrefixes.any(path.startsWith);

class SitePublishPlan {
  SitePublishPlan({
    required this.uploads,
    required this.deletions,
    required this.unchanged,
  });

  final Map<String, Uint8List> uploads;
  final List<String> deletions;
  final int unchanged;

  bool get isEmpty => uploads.isEmpty && deletions.isEmpty;
}

Future<SitePublishPlan> planSitePublish({
  required GithubStore store,
  required String head,
  required Map<String, Uint8List> files,
}) async {
  final tree = head.isEmpty ? <GithubTreeEntry>[] : await store.tree(head);
  final remote = {for (final e in tree) e.path: e.sha};
  final uploads = <String, Uint8List>{};
  var unchanged = 0;
  for (final entry in files.entries) {
    if (remote[entry.key] == gitBlobSha(entry.value)) {
      unchanged++;
    } else {
      uploads[entry.key] = entry.value;
    }
  }
  final deletions = [
    for (final path in remote.keys)
      if (!files.containsKey(path) && !sitePathKept(path)) path,
  ]..sort();
  return SitePublishPlan(
      uploads: uploads, deletions: deletions, unchanged: unchanged);
}

Future<String?> commitSitePublish({
  required GithubStore store,
  required String branch,
  required String head,
  required SitePublishPlan plan,
  required String message,
}) async {
  if (plan.isEmpty) {
    return null;
  }
  final blobCache = <String, String>{};
  final entries = <Map<String, dynamic>>[];
  final paths = plan.uploads.keys.toList()..sort();
  for (final path in paths) {
    final bytes = plan.uploads[path]!;
    final localSha = gitBlobSha(bytes);
    final sha = blobCache[localSha] ?? await store.createBlob(bytes);
    blobCache[localSha] = sha;
    entries.add({'path': path, 'mode': '100644', 'type': 'blob', 'sha': sha});
  }
  for (final path in plan.deletions) {
    entries.add({'path': path, 'mode': '100644', 'type': 'blob', 'sha': null});
  }
  final treeSha = await store.createTree(head, entries);
  final commitSha = await store.createCommit(message, treeSha, head);
  if (head.isEmpty) {
    await store.createRef(branch, commitSha);
  } else {
    await store.updateRef(branch, commitSha);
  }
  return commitSha;
}