import 'dart:typed_data';

import 'package:mime/mime.dart';

import '../data/attachment_store.dart';

class BlogAssetRef {
  BlogAssetRef({required this.sha, required this.ext, required this.sitePath});

  final String sha;
  final String ext;
  final String sitePath;

  String get repoPath => sitePath.startsWith('/')
      ? sitePath.substring(1)
      : sitePath;
}

class BlogRewriteResult {
  BlogRewriteResult({required this.markdown, required this.assets});

  final String markdown;
  final Map<String, BlogAssetRef> assets;
}

String blogAssetExtension(String? name, Uint8List bytes) {
  final fromName = RegExp(r'\.([A-Za-z0-9]{1,5})$').firstMatch(name ?? '');
  if (fromName != null) {
    return '.${fromName.group(1)!.toLowerCase()}';
  }
  final mime = lookupMimeType('', headerBytes: bytes);
  final ext = mime == null ? null : extensionFromMime(mime);
  return ext == null ? '.bin' : '.$ext';
}

String _htmlAttr(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String blogFormatDate(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

int? blogParseDate(String raw) {
  final m = RegExp(
          r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{1,2})(?::(\d{1,2}))?)?$')
      .firstMatch(raw.trim());
  if (m == null) {
    return null;
  }
  final d = DateTime(
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.parse(m.group(3)!),
    int.parse(m.group(4) ?? '0'),
    int.parse(m.group(5) ?? '0'),
    int.parse(m.group(6) ?? '0'),
  );
  if (d.month != int.parse(m.group(2)!) || d.day != int.parse(m.group(3)!)) {
    return null;
  }
  return d.millisecondsSinceEpoch;
}

final RegExp _assetSyntax = RegExp(
    '(!?)\\[([^\\]]*)\\]\\(${AttachmentStore.scheme}://([0-9a-f]{64})\\)');
final RegExp _inlineCode = RegExp(r'(`+)([^`]|[^`][\s\S]*?[^`])\1(?!`)');

String _rewriteLine(String line, String Function(Match) replace) {
  final buffer = StringBuffer();
  var last = 0;
  for (final code in _inlineCode.allMatches(line)) {
    buffer.write(line
        .substring(last, code.start)
        .replaceAllMapped(_assetSyntax, replace));
    buffer.write(code.group(0));
    last = code.end;
  }
  buffer.write(line.substring(last).replaceAllMapped(_assetSyntax, replace));
  return buffer.toString();
}

String blogImgSitePath(String sha, String ext) => '/img/$sha$ext';

BlogRewriteResult blogRewriteAssetRefs({
  required String content,
  required Map<String, double> assetWidths,
  required String? Function(String sha) nameOf,
  required Uint8List? Function(String sha) bytesOf,
  String Function(String sha, String ext) imgPathOf = blogImgSitePath,
}) {
  final assets = <String, BlogAssetRef>{};
  final lines = content.split('\n');
  String? fenceChar;
  var fenceLen = 0;
  final out = <String>[];
  for (final line in lines) {
    final fence = RegExp(r'^ {0,3}(`{3,}|~{3,})').firstMatch(line);
    if (fenceChar != null) {
      out.add(line);
      if (fence != null &&
          fence.group(1)![0] == fenceChar &&
          fence.group(1)!.length >= fenceLen &&
          line.trim() == fence.group(1)) {
        fenceChar = null;
      }
      continue;
    }
    if (fence != null) {
      fenceChar = fence.group(1)![0];
      fenceLen = fence.group(1)!.length;
      out.add(line);
      continue;
    }
    out.add(_rewriteLine(line, (match) {
      final isImage = match.group(1) == '!';
      final alt = match.group(2) ?? '';
      final sha = match.group(3)!;
      final ext = blogAssetExtension(nameOf(sha), bytesOf(sha) ?? Uint8List(0));
      final sitePath = imgPathOf(sha, ext);
      assets[sha] = BlogAssetRef(sha: sha, ext: ext, sitePath: sitePath);
      final width = assetWidths[sha];
      if (isImage && width != null && width >= 1) {
        return '<img src="$sitePath" alt="${_htmlAttr(alt)}" '
            'width="${width.round()}">';
      }
      return '${match.group(1)}[$alt]($sitePath)';
    }));
  }
  return BlogRewriteResult(markdown: out.join('\n'), assets: assets);
}