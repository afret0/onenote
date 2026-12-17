import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/blog/github_store.dart';

class FakeGithub {
  final files = <String, Map<String, Uint8List>>{};
  final heads = <String, Map<String, String>>{};
  final commits = <String, Map<String, Map<String, Uint8List>>>{};
  final trees = <String, Map<String, Uint8List>>{};
  final blobs = <String, Uint8List>{};
  final requests = <String>[];
  var _seq = 0;

  void seed(String repo, Map<String, Uint8List> content,
      {String branch = 'master', String head = 'site-1'}) {
    files[repo] = Map.of(content);
    heads.putIfAbsent(repo, () => {})[branch] = head;
    commits.putIfAbsent(repo, () => {})[head] = Map.of(content);
  }

  void drift(String repo, String path, Uint8List bytes,
      {String branch = 'master'}) {
    files[repo]![path] = bytes;
    final sha = 'drift-${++_seq}';
    commits[repo]![sha] = Map.of(files[repo]!);
    heads[repo]![branch] = sha;
  }

  Uint8List? blobOf(String sha) {
    final direct = blobs[sha];
    if (direct != null) {
      return direct;
    }
    for (final tree in [...files.values, ...commits.values.expand((m) => m.values)]) {
      for (final bytes in tree.values) {
        if (gitBlobSha(bytes) == sha) {
          return bytes;
        }
      }
    }
    return null;
  }

  http.Client client() => MockClient((request) async {
        final segments = request.url.pathSegments;
        final repo = '${segments[1]}/${segments[2]}';
        final rest = segments.sublist(3);
        requests.add('${request.method} $repo/${rest.join('/')}');
        Map<String, dynamic> body() =>
            jsonDecode(request.body) as Map<String, dynamic>;
        if (rest.first == 'commits') {
          final sha = heads[repo]?[rest[1]];
          if (sha == null) {
            return http.Response('{"message":"Not Found"}', 404);
          }
          return http.Response(sha, 200);
        }
        if (rest.first == 'git') {
          switch (rest[1]) {
            case 'trees':
              if (request.method == 'GET') {
                final tree = commits[repo]?[rest[2]] ?? trees[rest[2]];
                if (tree == null) {
                  return http.Response('{"message":"Not Found"}', 404);
                }
                return http.Response(
                    jsonEncode({
                      'truncated': false,
                      'tree': [
                        for (final e in tree.entries)
                          {
                            'path': e.key,
                            'sha': gitBlobSha(e.value),
                            'size': e.value.length,
                            'type': 'blob',
                          },
                      ],
                    }),
                    200);
              }
              final b = body();
              final base = b['base_tree'] as String?;
              final next = <String, Uint8List>{
                if (base != null) ...(commits[repo]?[base] ?? trees[base]!),
              };
              for (final entry in (b['tree'] as List).cast<Map<String, dynamic>>()) {
                final path = entry['path'] as String;
                final sha = entry['sha'] as String?;
                if (sha == null) {
                  next.remove(path);
                } else {
                  next[path] = blobOf(sha)!;
                }
              }
              final sha = 'tree-${++_seq}';
              trees[sha] = next;
              return http.Response(jsonEncode({'sha': sha}), 201);
            case 'blobs':
              if (request.method == 'POST') {
                final bytes = Uint8List.fromList(
                    base64Decode(body()['content'] as String));
                final sha = gitBlobSha(bytes);
                blobs[sha] = bytes;
                return http.Response(jsonEncode({'sha': sha}), 201);
              }
              final bytes = blobOf(rest[2]);
              if (bytes == null) {
                return http.Response('{"message":"Not Found"}', 404);
              }
              return http.Response(
                  jsonEncode(
                      {'encoding': 'base64', 'content': base64Encode(bytes)}),
                  200);
            case 'commits':
              final sha = 'commit-${++_seq}';
              commits.putIfAbsent(repo, () => {})[sha] =
                  Map.of(trees[body()['tree'] as String]!);
              return http.Response(jsonEncode({'sha': sha}), 201);
            case 'refs':
              final b = body();
              final branch = request.method == 'POST'
                  ? (b['ref'] as String).replaceFirst('refs/heads/', '')
                  : rest[3];
              final sha = b['sha'] as String;
              files[repo] = Map.of(commits[repo]![sha]!);
              heads.putIfAbsent(repo, () => {})[branch] = sha;
              return http.Response(jsonEncode({'object': {'sha': sha}}),
                  request.method == 'POST' ? 201 : 200);
          }
        }
        return http.Response(
            'unexpected ${request.method} ${request.url.path}', 500);
      });
}