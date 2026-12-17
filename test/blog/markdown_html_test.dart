import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/markdown_html.dart';
import 'package:onenote/blog/site_model.dart';

void main() {
  test('fenced code becomes hexo highlight figure with gutter', () {
    final r = renderSiteMarkdown('```dart\nvar a = 1;\nprint(a);\n```');
    expect(r.html, contains('<figure class="highlight dart">'));
    expect(r.html, contains('<td class="gutter"><pre>'
        '<span class="line">1</span><br><span class="line">2</span>'));
    expect(r.html, contains('<td class="code"><pre><code class="hljs dart">'
        'var a = 1;<br>print(a);</code></pre></td>'));
    expect(r.html, isNot(contains('<pre><code>')));
  });

  test('code without language uses plaintext and escapes html', () {
    final r = renderSiteMarkdown('```\n<b>&"x"\n```');
    expect(r.html, contains('class="highlight plaintext"'));
    expect(r.html, contains('&lt;b&gt;&amp;&quot;x&quot;'));
  });

  test('headings get ids and toc, chinese slugs dedupe', () {
    final r = renderSiteMarkdown('# 标题\n## Why RSS\n## Why RSS\n### deep');
    expect(r.toc.map((e) => e.level), [1, 2, 2, 3]);
    expect(r.toc[0].id, '标题');
    expect(r.toc[1].id, 'why-rss');
    expect(r.toc[2].id, 'why-rss-1');
    expect(r.html, contains('<h2 id="why-rss-1">'
        '<a href="#why-rss-1" class="headerlink" title="Why RSS"></a>Why RSS</h2>'));
  });

  test('external links open in new tab, own host untouched', () {
    final r = renderSiteMarkdown(
      '[a](https://example.com/x) [b](https://blog.afreto.top/y) [c](/img/z)',
      siteHost: 'blog.afreto.top',
    );
    expect(r.html,
        contains('<a href="https://example.com/x" target="_blank" rel="noopener">'));
    expect(r.html, contains('<a href="https://blog.afreto.top/y">'));
    expect(r.html, contains('<a href="/img/z">'));
  });

  test('task list items render checkboxes', () {
    final r = renderSiteMarkdown('- [ ] todo\n- [x] done');
    expect(r.html, contains('<input type="checkbox" disabled>'));
    expect(r.html, contains('<input type="checkbox" checked disabled>'));
  });

  test('more split and auto excerpt', () {
    const md = 'intro line\n\n<!-- more -->\n\nrest body';
    final before = siteSplitMore(md);
    expect(before, 'intro line\n\n');
    expect(siteSplitMore('no marker'), isNull);
    expect(siteAutoExcerpt('short'), 'short');
    expect(siteAutoExcerpt('x' * 200, maxChars: 150), '${'x' * 150}…');
  });

  test('img wrap hook receives tag and src', () {
    final r = renderSiteMarkdown(
      '![pic](/img/abc.png)',
      imgWrap: (tag, src) => '<a data-fancybox href="$src">$tag</a>',
    );
    expect(r.html, contains('<a data-fancybox href="/img/abc.png"><img'));
  });

  test('plain text strips tags and entities, tables render', () {
    final r = renderSiteMarkdown('| a | b |\n| - | - |\n| 1 | 2 |\n\n'
        'text with `code` &amp; &lt;escaped&gt;');
    expect(r.html, contains('<table>'));
    expect(r.plainText, contains('text with code & <escaped>'));
    expect(r.plainText, isNot(contains('<p>')));
    expect(r.plainText, isNot(contains('<code>')));
  });

  test('hexoCode false keeps plain pre code for client highlight', () {
    final r = renderSiteMarkdown('```dart\nvar a;\n```', hexoCode: false);
    expect(r.html, contains('<pre><code class="language-dart">'));
  });

  test('front extras parse and sticky ordering', () {
    final extras = SiteFrontExtras.parse(const [
      'isTop: true',
      'hideInList: true',
      'index_img: "https://x/y.png"',
      '  nested: ignored',
      'sticky: 5',
    ]);
    expect(extras.isTop, isTrue);
    expect(extras.hideInList, isTrue);
    expect(extras.indexImg, 'https://x/y.png');
    expect(extras.stickyWeight, 5);

    SitePost post(String slug, int date, {bool top = false}) => SitePost(
          noteId: slug,
          title: slug,
          slug: slug,
          dateMs: date,
          updatedMs: date,
          tags: const [],
          extras: SiteFrontExtras(isTop: top),
          markdown: '',
        );
    final older = post('老', 1000, top: true);
    final newer = post('新', 2000);
    final sorted = [newer, older]..sort(compareSitePosts);
    expect(sorted.first.slug, '老');
  });

  test('post dir and href encode chinese, about overrides', () {
    final p = SitePost(
      noteId: 'n',
      title: 't',
      slug: 'RSS之路',
      dateMs: DateTime(2022, 3, 9).millisecondsSinceEpoch,
      updatedMs: 0,
      tags: const [],
      extras: const SiteFrontExtras(),
      markdown: '',
    );
    expect(p.dir, '2022/03/09/RSS之路');
    expect(p.href, '/2022/03/09/${Uri.encodeComponent('RSS之路')}/');
    expect(p.indexPath, '2022/03/09/RSS之路/index.html');
    final about = SitePost(
      noteId: 'a',
      title: 'about',
      slug: 'about',
      dateMs: 0,
      updatedMs: 0,
      tags: const [],
      extras: const SiteFrontExtras(),
      markdown: '',
      isAbout: true,
    );
    expect(about.indexPath, 'about/index.html');
    expect(about.href, '/about/');
  });
}