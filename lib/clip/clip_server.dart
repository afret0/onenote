import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';

import '../data/attachment_store.dart';
import '../state/app_state.dart';
import 'screenshot_capture.dart';

class ClipException implements Exception {
  ClipException(this.status, this.message);

  final int status;
  final String message;

  @override
  String toString() => message;
}

class ClipServer {
  ClipServer(this.state);

  final AppState state;
  HttpServer? _server;
  bool _capturing = false;

  bool get running => _server != null;

  int? get port => _server?.port;

  Future<void> start(int port) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    server.listen(_handle, onError: (Object err) {
      developer.log('fail, 剪藏桥接连接异常, err: $err');
    });
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Access-Control-Allow-Origin', '*');
    try {
      if (request.method == 'OPTIONS') {
        response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
        response.headers.set('Access-Control-Allow-Headers', 'Content-Type, X-Clip-Token');
        response.headers.set('Access-Control-Max-Age', '86400');
        response.statusCode = HttpStatus.noContent;
      } else if (request.method == 'GET' && request.uri.path == '/ping') {
        response.write('onenote');
      } else if (request.method == 'GET' && request.uri.path == '/notebooks') {
        _requireToken(request);
        _writeJson(response, [
          for (final notebook in state.notebooks)
            {'id': notebook.id, 'name': notebook.name, 'color': notebook.color},
        ]);
      } else if (request.method == 'POST' && request.uri.path == '/clips') {
        _requireToken(request);
        final payload = await _readJson(request);
        final notebookId = payload['notebookId'];
        final title = payload['title'];
        final markdown = payload['markdown'];
        if (notebookId is! String || title is! String || markdown is! String) {
          throw ClipException(400, '请求缺少 notebookId / title / markdown 字符串字段');
        }
        final sourceUrl = payload['sourceUrl'];
        if (sourceUrl != null && sourceUrl is! String) {
          throw ClipException(400, 'sourceUrl 必须是字符串');
        }
        Uint8List? attachment;
        String? attachmentName;
        String? attachmentMime;
        final attachmentPayload = payload['attachment'];
        if (attachmentPayload != null) {
          if (attachmentPayload is! Map<String, dynamic>) {
            throw ClipException(400, 'attachment 必须是对象');
          }
          final name = attachmentPayload['name'];
          final mime = attachmentPayload['mime'];
          final data = attachmentPayload['data'];
          if (name is! String || mime is! String || data is! String) {
            throw ClipException(400, 'attachment 缺少 name/mime/data 字符串字段');
          }
          if (data.length > AttachmentStore.maxAttachmentBytes * 4 / 3 + 4) {
            throw ClipException(413, '附件超过 20MB 上限，整页可改用「剪藏正文」');
          }
          try {
            attachment = base64Decode(data);
          } on FormatException {
            throw ClipException(400, 'attachment.data 不是合法 base64');
          }
          attachmentName = name;
          attachmentMime = mime;
        }
        var body = markdown;
        if (attachment != null) {
          body = await _bodyWithAttachment(
              markdown, attachment, attachmentName ?? '', attachmentMime ?? '');
        }
        final note = await state.clipNote(
            notebookId: notebookId,
            title: title,
            markdown: body,
            sourceUrl: sourceUrl as String?);
        developer.log(
            'done, 剪藏已入库, noteId: ${note.id}, notebookId: $notebookId, title: ${note.title}, contentLength: ${note.content.length}');
        _writeJson(response,
            {'id': note.id, 'title': note.title, 'notebookId': note.notebookId});
      } else if (request.method == 'POST' &&
          request.uri.path == '/screenshot') {
        _requireToken(request);
        final payload = await _readJson(request);
        final notebookId = payload['notebookId'];
        final title = payload['title'];
        if (notebookId is! String || title is! String) {
          throw ClipException(400, '请求缺少 notebookId / title 字符串字段');
        }
        final sourceUrl = payload['sourceUrl'];
        if (sourceUrl != null && sourceUrl is! String) {
          throw ClipException(400, 'sourceUrl 必须是字符串');
        }
        if (!state.notebooks.any((n) => n.id == notebookId)) {
          throw ClipException(404, '笔记本不存在，请在插件里刷新后重选');
        }
        if (state.isNotebookLocked(notebookId)) {
          throw ClipException(403, '笔记本已上锁，请先在应用内解锁');
        }
        if (_capturing) {
          throw ClipException(409, '已有截图在进行中，请先完成或按 Esc 取消');
        }
        _capturing = true;
        developer.log('hit, 系统截图已发起, notebookId: $notebookId');
        try {
          final bytes = await ScreenshotCapture.capture();
          if (bytes == null) {
            developer.log('skip, 系统截图已取消, notebookId: $notebookId');
            _writeJson(response, {'cancelled': true});
          } else {
            final name = '截图_${DateTime.now().millisecondsSinceEpoch}.png';
            final body =
                await _bodyWithAttachment('', bytes, name, 'image/png');
            final note = await state.clipNote(
                notebookId: notebookId,
                title: title,
                markdown: body,
                sourceUrl: sourceUrl as String?);
            developer.log(
                'done, 截图剪藏已入库, noteId: ${note.id}, notebookId: $notebookId, size: ${bytes.length}');
            state.onClipSaved?.call(
                '截图已存入「${state.notebookName(notebookId)}」：${note.title}');
            _writeJson(response, {
              'id': note.id,
              'title': note.title,
              'notebookId': note.notebookId
            });
          }
        } finally {
          _capturing = false;
        }
      } else {
        throw ClipException(404, '未知路径: ${request.method} ${request.uri.path}');
      }
    } on ClipException catch (err) {
      developer.log(
          'skip, 剪藏请求被拒, path: ${request.uri.path}, status: ${err.status}, message: ${err.message}');
      response.statusCode = err.status;
      _writeJson(response, {'error': err.message});
    } catch (err) {
      developer.log('fail, 剪藏请求处理失败, path: ${request.uri.path}, err: $err');
      response.statusCode = HttpStatus.internalServerError;
      _writeJson(response, {'error': '应用内部错误，剪藏未完成'});
    }
    await response.close();
  }

  Future<String> _bodyWithAttachment(
      String markdown, Uint8List attachment, String name, String mime) async {
    final store = state.attachments;
    if (store == null) {
      throw ClipException(500, '附件存储不可用，无法保存截图/整页');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ClipException(400, '附件缺少文件名');
    }
    final String id;
    try {
      id = await store.save(attachment, trimmed);
    } on AttachmentTooLargeException {
      throw ClipException(413, '附件超过 20MB 上限，整页可改用「剪藏正文」');
    }
    final ref = mime.startsWith('image/')
        ? AttachmentStore.imageMarkdown(id, trimmed)
        : AttachmentStore.fileMarkdown(id, trimmed);
    developer.log(
        'hit, 剪藏附件已入库, name: $trimmed, mime: $mime, size: ${attachment.length}, id: $id');
    return markdown.isEmpty ? ref : '$markdown\n\n$ref';
  }

  void _requireToken(HttpRequest request) {
    final token = request.headers.value('x-clip-token') ??
        request.uri.queryParameters['token'];
    if (state.clipToken.isEmpty || token != state.clipToken) {
      throw ClipException(401, '令牌不匹配，请把设置页的配对令牌粘贴到插件设置');
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw ClipException(400, '请求体不是合法 JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw ClipException(400, '请求体必须是 JSON 对象');
    }
    return decoded;
  }

  void _writeJson(HttpResponse response, Object payload) {
    response.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    response.write(jsonEncode(payload));
  }
}