import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onenote/blog/github_store.dart';
import 'package:onenote/blog/site_publisher.dart';

Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

class FakeGitData {
  final remote = <String, Uint8List>{};
  final requests = <String>[];
  final blobs = <String, Uint8List>{};
  List<Map<String, dynamic>>? lastTree;
  String? lastCommitMessage;
  String? refUpdatedTo;

  http.Client client() => MockClient((request) async {
        final rest = request.url.pathSegments.sublist(3);
        requests.add('${request.method} ${rest.join('/')}');
        if (rest.first == 'git' && rest[1] == 'trees' &&
            request.method == 'GET') {
          return http.Response(
              jsonEncode({
                'tree': [
                  for (final e in remote.entries)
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
        if (rest.first == 'git' && rest[1] == 'blobs' &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final data =
              Uint8List.fromList(base64Decode(body['content'] as String));
          final sha = gitBlobSha(data);
          blobs[sha] = data;
          return http.Response(jsonEncode({'sha': sha}), 201);
        }
        if (rest.first == 'git' && rest[1] == 'trees' &&
            request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          lastTree = [
            for (final e in body['tree'] as List) e as Map<String, dynamic>,
          ];
          return http.Response(jsonEncode({'sha': 'tree-1'}), 201);
        }
        if (rest.first == 'git' && rest[1] == 'commits') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          lastCommitMessage = body['message'] as String?;
          return http.Response(jsonEncode({'sha': 'commit-1'}), 201);
        }
        if (rest.first == 'git' && rest[1] == 'refs') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          refUpdatedTo = body['sha'] as String?;
          return http.Response(jsonEncode({'object': {'sha': body['sha']}}), 200);
        }
        return http.Response('unexpected ${request.url.path}', 500);
      });
}

void main() {
  test('plan uploads only changed files and keeps custom paths', () async {
    final fake = FakeGitData();
    fake.remote['index.html'] = bytes('old');
    fake.remote['same.txt'] = bytes('same');
    fake.remote['CNAME'] = bytes('blog.afreto.top');
    fake.remote['xml/local-search.xml'] = bytes('x');
    fake.remote['ts.html'] = bytes('t');
    fake.remote['css/fluid.css'] = bytes('f');
    final store = GithubStore(
        repo: 'a/a.github.io', token: 't', client: fake.client());
    final plan = await planSitePublish(store: store, head: 'h', files: {
      'index.html': bytes('new'),
      'same.txt': bytes('same'),
      'about/index.html': bytes('about'),
    });
    expect(plan.uploads.keys.toSet(), {'index.html', 'about/index.html'});
    expect(plan.unchanged, 1);
    expect(plan.deletions, ['css/fluid.css']);
  });

  test('commit dedupes blobs, deletes via null sha, updates ref', () async {
    final fake = FakeGitData();
    fake.remote['gone.txt'] = bytes('g');
    final store = GithubStore(
        repo: 'a/a.github.io', token: 't', client: fake.client());
    final plan = SitePublishPlan(
      uploads: {
        'a.txt': bytes('dup'),
        'b.txt': bytes('dup'),
        'c.txt': bytes('other'),
      },
      deletions: ['gone.txt'],
      unchanged: 0,
    );
    final sha = await commitSitePublish(
        store: store,
        branch: 'master',
        head: 'h',
        plan: plan,
        message: 'onenote: publish');
    expect(sha, 'commit-1');
    expect(fake.blobs.length, 2);
    expect(fake.lastTree!.length, 4);
    expect(
        fake.lastTree!.where((e) => e['sha'] == null).single['path'], 'gone.txt');
    expect(fake.refUpdatedTo, 'commit-1');
    expect(fake.lastCommitMessage, 'onenote: publish');
  });

  test('empty plan commits nothing', () async {
    final fake = FakeGitData();
    final store = GithubStore(
        repo: 'a/a.github.io', token: 't', client: fake.client());
    final sha = await commitSitePublish(
        store: store,
        branch: 'master',
        head: 'h',
        plan: SitePublishPlan(uploads: {}, deletions: [], unchanged: 3),
        message: 'noop');
    expect(sha, isNull);
    expect(fake.requests, isEmpty);
  });
}