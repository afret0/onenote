import 'dart:typed_data';

import 'package:mime/mime.dart';

import '../data/attachment_store.dart';
import 'blog_config.dart';

class BlogImageExport {
  BlogImageExport({
    required this.sha,
    required this.repoPath,
    required this.sitePath,
  });

  final String sha;
  final String repoPath;
  final String sitePath;
}

class BlogExportResult {
  BlogExportResult({required this.markdown, required this.assets});

  final String markdown;
  final List<BlogImageExport> assets;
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

String _yamlQuote(String value) =>
    '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', ' ')}"';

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

BlogExportResult blogExportMarkdown({
  required String content,
  required BlogPostMeta meta,
  required BlogConfig config,
  required Map<String, double> assetWidths,
  required String? Function(String sha) nameOf,
  required Uint8List? Function(String sha) bytesOf,
}) {
  final assets = <String, BlogImageExport>{};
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
      final sitePath = config.imgSitePath(sha, ext);
      assets[sha] = BlogImageExport(
        sha: sha,
        repoPath: '${config.effectiveImgDir}/$sha$ext',
        sitePath: sitePath,
      );
      final width = assetWidths[sha];
      if (isImage && width != null && width >= 1) {
        return '<img src="$sitePath" alt="${_htmlAttr(alt)}" '
            'width="${width.round()}">';
      }
      return '${match.group(1)}[$alt]($sitePath)';
    }));
  }

  final front = StringBuffer('---\n')
    ..writeln('title: ${_yamlQuote(meta.title)}')
    ..writeln('date: ${blogFormatDate(meta.dateMs)}')
    ..writeln('published: true');
  if (meta.tags.isNotEmpty) {
    front.writeln('tags:');
    for (final tag in meta.tags) {
      front.writeln('  - ${_yamlQuote(tag)}');
    }
  }
  for (final line in meta.extraFront) {
    if (line.trim().isNotEmpty) {
      front.writeln(line);
    }
  }
  front.writeln('---');

  final body = out.join('\n').trimRight();
  return BlogExportResult(
    markdown: '${front.toString()}\n$body\n',
    assets: assets.values.toList(),
  );
}