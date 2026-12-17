import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'blog_config.dart';

class GithubFile {
  GithubFile({required this.path, required this.sha, this.bytes});

  final String path;
  final String sha;
  final Uint8List? bytes;
}

class GithubTreeEntry {
  GithubTreeEntry({required this.path, required this.sha, required this.size});

  final String path;
  final String sha;
  final int size;
}

class GithubWorkflowRun {
  GithubWorkflowRun({
    required this.id,
    required this.status,
    required this.conclusion,
    required this.createdAt,
  });

  final int id;
  final String status;
  final String conclusion;
  final DateTime? createdAt;

  bool get completed => status == 'completed';
  bool get success => completed && conclusion == 'success';
}

class GithubStore {
  GithubStore({
    required this.repo,
    required this.token,
    http.Client? client,
    this.apiBase = 'https://api.github.com',
  }) : _client = client ?? http.Client();

  final String repo;
  final String token;
  final String apiBase;
  final http.Client _client;

  static const requestTimeout = Duration(seconds: 30);
  static const uploadTimeout = Duration(seconds: 90);
  static const treeTimeout = Duration(seconds: 60);

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $token',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'onenote-blog',
      };

  Uri _uri(String path, [Map<String, String>? query]) {
    final segments = path.split('/').where((s) => s.isNotEmpty);
    return Uri.parse(
        '$apiBase/${segments.map(Uri.encodeComponent).join('/')}')
        .replace(queryParameters: query == null || query.isEmpty ? null : query);
  }

  BlogException _httpError(http.Response res, String action) {
    var hint = '';
    if (res.statusCode == 401) {
      hint = '（令牌无效或已过期）';
    } else if (res.statusCode == 403) {
      hint = '（无权限或触发限流）';
    } else if (res.statusCode == 404) {
      hint = '（仓库/路径不存在，或令牌无此仓库权限）';
    } else if (res.statusCode == 409) {
      hint = '（文件已被他人更新，请重试）';
    } else if (res.statusCode == 422) {
      hint = '（分支不存在或参数无效）';
    }
    return BlogException('$action失败 HTTP ${res.statusCode}$hint');
  }

  Future<Map<String, dynamic>> _json(http.Response res, String action) async {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res, action);
    }
    return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
  }

  Future<GithubFile?> getFile(String path, String branch) async {
    final res = await _client
        .get(_uri('repos/$repo/contents/$path', {'ref': branch}),
            headers: _headers)
        .timeout(requestTimeout);
    if (res.statusCode == 404) {
      return null;
    }
    final json = await _json(res, '读取文件');
    final encoding = json['encoding'] as String? ?? '';
    Uint8List? bytes;
    if (encoding == 'base64') {
      bytes = base64Decode((json['content'] as String? ?? '').replaceAll('\n', ''));
    }
    return GithubFile(
        path: path, sha: json['sha'] as String? ?? '', bytes: bytes);
  }

  Future<String> putFile(String path, Uint8List bytes, String message,
      String branch, {String? sha}) async {
    final res = await _client
        .put(
          _uri('repos/$repo/contents/$path'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'message': message,
            'content': base64Encode(bytes),
            'branch': branch,
            'sha': ?sha,
          }),
        )
        .timeout(uploadTimeout);
    final json = await _json(res, '上传文件');
    return (json['commit'] as Map<String, dynamic>?)?['sha'] as String? ?? '';
  }

  Future<void> deleteFile(
      String path, String sha, String message, String branch) async {
    final res = await _client
        .delete(
          _uri('repos/$repo/contents/$path'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({'message': message, 'sha': sha, 'branch': branch}),
        )
        .timeout(requestTimeout);
    if (res.statusCode == 404) {
      return;
    }
    await _json(res, '删除文件');
  }

  Future<String> headSha(String branch) async {
    final res = await _client
        .get(_uri('repos/$repo/commits/$branch'), headers: {
          ..._headers,
          'Accept': 'application/vnd.github.sha',
        })
        .timeout(requestTimeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _httpError(res, '读取分支提交');
    }
    return utf8.decode(res.bodyBytes).trim();
  }

  Future<List<GithubTreeEntry>> tree(String ref) async {
    final res = await _client
        .get(_uri('repos/$repo/git/trees/$ref', {'recursive': '1'}),
            headers: _headers)
        .timeout(treeTimeout);
    final json = await _json(res, '读取文件树');
    if (json['truncated'] == true) {
      throw BlogException('站点文件树过大被截断，无法增量镜像');
    }
    return [
      for (final item in (json['tree'] as List? ?? []))
        if ((item as Map<String, dynamic>)['type'] == 'blob')
          GithubTreeEntry(
            path: item['path'] as String,
            sha: item['sha'] as String,
            size: (item['size'] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  Future<Uint8List> blob(String sha) async {
    final res = await _client
        .get(_uri('repos/$repo/git/blobs/$sha'), headers: _headers)
        .timeout(treeTimeout);
    final json = await _json(res, '下载文件');
    if (json['encoding'] != 'base64') {
      throw BlogException('未知的文件编码 ${json['encoding']}');
    }
    return base64Decode((json['content'] as String).replaceAll('\n', ''));
  }

  Future<List<GithubWorkflowRun>> runsForSha(String sha) async {
    final res = await _client
        .get(
            _uri('repos/$repo/actions/runs',
                {'head_sha': sha, 'per_page': '20'}),
            headers: _headers)
        .timeout(requestTimeout);
    final json = await _json(res, '查询构建状态');
    return [
      for (final item in (json['workflow_runs'] as List? ?? []))
        GithubWorkflowRun(
          id: ((item as Map<String, dynamic>)['id'] as num).toInt(),
          status: item['status'] as String? ?? '',
          conclusion: item['conclusion'] as String? ?? '',
          createdAt: DateTime.tryParse(item['created_at'] as String? ?? ''),
        ),
    ];
  }

  Future<String> putWorkflowFile(String path, String content, String message,
      String branch, {String? sha}) =>
      putFile(path, Uint8List.fromList(utf8.encode(content)), message, branch,
          sha: sha);

  void close() => _client.close();
}