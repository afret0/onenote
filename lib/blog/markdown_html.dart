import 'package:markdown/markdown.dart' as md;

class SiteTocEntry {
  const SiteTocEntry({
    required this.level,
    required this.text,
    required this.id,
  });

  final int level;
  final String text;
  final String id;
}

class MarkdownRenderResult {
  const MarkdownRenderResult({
    required this.html,
    required this.toc,
    required this.plainText,
  });

  final String html;
  final List<SiteTocEntry> toc;
  final String plainText;
}

String siteHtmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;');

String siteHtmlUnescape(String value) => value
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

String siteStripTags(String html) =>
    siteHtmlUnescape(html.replaceAll(RegExp(r'<[^>]*>'), ' '))
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

String siteSlugify(String text) {
  var s = text.trim().toLowerCase();
  s = s.replaceAll(RegExp(r'\s+'), '-');
  s = s.replaceAll(RegExp(r'[^\w\u4e00-\u9fff\-]'), '');
  s = s.replaceAll(RegExp(r'-{2,}'), '-');
  s = s.replaceAll(RegExp(r'^-+|-+$'), '');
  return s.isEmpty ? 'section' : s;
}

String? siteSplitMore(String markdown) {
  final m = RegExp(r'^[ \t]*<!--[ \t]*more[ \t]*-->[ \t]*$', multiLine: true)
      .firstMatch(markdown);
  if (m == null) {
    return null;
  }
  return markdown.substring(0, m.start);
}

String siteAutoExcerpt(String plainText, {int maxChars = 150}) {
  if (plainText.length <= maxChars) {
    return plainText;
  }
  return '${plainText.substring(0, maxChars)}…';
}

final RegExp _codeBlock =
    RegExp(r'<pre><code(?: class="language-([^"]*)")?>([\s\S]*?)</code></pre>');
final RegExp _heading = RegExp(r'<h([1-6])>([\s\S]*?)</h\1>');
final RegExp _anchor = RegExp(r'<a href="([^"]*)"');
final RegExp _imgTag = RegExp(r'<img [^>]*>');
final RegExp _taskItem =
    RegExp(r'<input type="checkbox"( checked="true")?></input>');

String _hexoCodeFigure(String lang, String escapedCode,
    {String plainLang = 'plaintext'}) {
  final code = siteHtmlUnescape(escapedCode);
  final lines = code.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  if (lines.isEmpty) {
    lines.add('');
  }
  final gutter = StringBuffer();
  final body = StringBuffer();
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) {
      gutter.write('<br>');
      body.write('<br>');
    }
    gutter.write('<span class="line">${i + 1}</span>');
    body.write(siteHtmlEscape(lines[i]));
  }
  final name = lang.isEmpty ? plainLang : lang;
  return '<figure class="highlight ${siteHtmlEscape(name)}">'
      '<table><tr><td class="gutter"><pre>$gutter</pre></td>'
      '<td class="code"><pre><code class="hljs ${siteHtmlEscape(name)}">'
      '$body</code></pre></td></tr></table></figure>';
}

MarkdownRenderResult renderSiteMarkdown(
  String markdown, {
  String? siteHost,
  String Function(String imgTag, String src)? imgWrap,
  bool hexoCode = true,
  String plainLang = 'plaintext',
}) {
  var html = md.markdownToHtml(
    markdown,
    extensionSet: md.ExtensionSet.gitHubFlavored,
  );

  if (hexoCode) {
    html = html.replaceAllMapped(_codeBlock, (m) {
      return _hexoCodeFigure(m.group(1) ?? '', m.group(2)!,
          plainLang: plainLang);
    });
  }

  final toc = <SiteTocEntry>[];
  final usedIds = <String, int>{};
  html = html.replaceAllMapped(_heading, (m) {
    final level = int.parse(m.group(1)!);
    final inner = m.group(2)!;
    final text = siteStripTags(inner);
    final base = siteSlugify(text);
    final seen = usedIds[base] ?? 0;
    usedIds[base] = seen + 1;
    final id = seen == 0 ? base : '$base-$seen';
    toc.add(SiteTocEntry(level: level, text: text, id: id));
    return '<h$level id="$id">'
        '<a href="#$id" class="headerlink" title="${siteHtmlEscape(text)}"></a>'
        '$inner</h$level>';
  });

  html = html.replaceAllMapped(_taskItem, (m) {
    final checked = m.group(1) != null;
    return '<input type="checkbox"${checked ? ' checked' : ''} disabled> ';
  });

  if (siteHost != null && siteHost.isNotEmpty) {
    html = html.replaceAllMapped(_anchor, (m) {
      final url = m.group(1)!;
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        return m.group(0)!;
      }
      final host = Uri.tryParse(url)?.host ?? '';
      if (host.isEmpty || host == siteHost) {
        return m.group(0)!;
      }
      return '${m.group(0)} target="_blank" rel="noopener"';
    });
  }

  if (imgWrap != null) {
    html = html.replaceAllMapped(_imgTag, (m) {
      final tag = m.group(0)!;
      final src = RegExp(r'src="([^"]*)"').firstMatch(tag)?.group(1) ?? '';
      return imgWrap(tag, src);
    });
  }

  return MarkdownRenderResult(
    html: html,
    toc: toc,
    plainText: siteStripTags(html),
  );
}