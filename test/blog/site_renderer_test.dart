import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/blog/fluid_assets.dart';
import 'package:onenote/blog/fluid_templates.dart';
import 'package:onenote/blog/site_model.dart';
import 'package:onenote/blog/site_renderer.dart';

import 'fluid_fixture.dart';

void main() {
  late FluidAssets assets;

  setUpAll(() async {
    assets = FluidAssets(await loadFluidFixture());
  });

  SitePost post(
    String id, {
    DateTime? date,
    int? updated,
    List<String> tags = const ['dart'],
    List<String> extras = const [],
    String markdown = '',
    bool isAbout = false,
  }) {
    final d = date ?? DateTime(2026, 12, 7, 9, 30);
    return SitePost(
      noteId: id,
      title: '文章$id',
      slug: id,
      dateMs: d.millisecondsSinceEpoch,
      updatedMs: updated ?? d.millisecondsSinceEpoch,
      tags: tags,
      extras: SiteFrontExtras.parse(extras),
      markdown: markdown.isEmpty ? '正文 $id' : markdown,
      isAbout: isAbout,
    );
  }

  Map<String, Uint8List> render(List<SitePost> posts, {SitePost? about}) =>
      renderSite(FluidSite(
        identity: const SiteIdentity(),
        siteUrl: 'https://blog.afreto.top',
        posts: posts,
        assets: assets,
        about: about,
      ));

  String html(Map<String, Uint8List> files, String path) =>
      utf8.decode(files[path]!);

  test('home paginates at 10 with fluid pagination and full banner', () {
    final posts = [
      for (var i = 0; i < 12; i++)
        post('p$i', date: DateTime(2026, 12, 12 - i, 9, 30)),
    ];
    final files = render(posts);
    expect(files.keys, containsAll(['index.html', 'page/2/index.html']));
    expect(files.containsKey('page/3/index.html'), isFalse);
    final page1 = html(files, 'index.html');
    final page2 = html(files, 'page/2/index.html');
    expect('class="row mx-auto index-card"'.allMatches(page1).length, 10);
    expect('class="row mx-auto index-card"'.allMatches(page2).length, 2);
    expect(page1,
        contains('<a class="extend next" rel="next" href="/page/2/#board">'));
    expect(page1, isNot(contains('class="extend prev"')));
    expect(page2, contains('<a class="extend prev" rel="prev" href="/">'));
    expect(page2, isNot(contains('class="extend next"')));
    expect(page1, contains('height: 100vh'));
    expect(page1, contains('scroll-down-bar'));
    expect(page2, isNot(contains('scroll-down-bar')));
    expect(page1, contains('文章p0'));
    expect(page2, contains('文章p11'));
  });

  test('isTop pins older post to top of home', () {
    final files = render([
      post('new', date: DateTime(2026, 12, 10)),
      post('pinned', date: DateTime(2026, 1, 1), extras: ['isTop: true']),
    ]);
    final page = html(files, 'index.html');
    expect(page.indexOf('文章pinned'), lessThan(page.indexOf('文章new')));
  });

  test('index cards carry lazyload cover and plain excerpt', () {
    final files = render([
      post('a',
          extras: ['index_img: /img/a.png'],
          markdown: '第一段摘要文字\n\n后续正文'),
    ]);
    final page = html(files, 'index.html');
    expect(page,
        contains('<img src="/img/a.png" srcset="/img/loading.gif" lazyload'));
    expect(page, contains('<a class="index-excerpt"'));
    expect(page, contains('<i class="iconfont icon-date"></i>'));
    expect(page, isNot(contains('twemoji')));
  });

  test('article pages carry toc sidebar, date-ordered prev-next and code widget',
      () {
    final files = render([
      post('old', date: DateTime(2026, 12, 1), markdown: '旧文'),
      post('new',
          date: DateTime(2026, 12, 10),
          markdown: '# 章节\n\n![图](/img/a.png)\n\n```yaml\nkey: 1\n```'),
    ]);
    final newer = html(files, '2026/12/10/new/index.html');
    final older = html(files, '2026/12/01/old/index.html');
    expect(newer, contains('<div class="toc-body" id="toc-body"></div>'));
    expect(newer, contains('<article class="post-next col-6">'));
    expect(newer, contains('href="/2026/12/01/old/"'));
    expect(newer, contains('<article class="post-prev col-6"></article>'));
    expect(older, contains('href="/2026/12/10/new/"'));
    expect(newer, contains('<img src="/img/a.png"'));
    expect(newer, contains('<code class="hljs yaml">'));
    expect(newer, contains('code-widget'));
    expect(newer, contains('height: 70vh'));
    expect(newer, contains('data-typed-text="文章new"'));
  });

  test('archives group by year desc and paginate at 10', () {
    final posts = [
      for (var i = 0; i < 12; i++)
        post('a$i', date: DateTime(2026, 12, 12 - i)),
      post('old', date: DateTime(2025, 3, 4)),
    ];
    final files = render(posts);
    final arc = html(files, 'archives/index.html');
    expect(arc, contains('<p class="h5">2026</p>'));
    expect(arc, contains('<time>12-12</time>'));
    expect(arc, contains('href="/archives/page/2/#board"'));
    final arc2 = html(files, 'archives/page/2/index.html');
    expect(arc2.indexOf('<p class="h5">2025</p>'), greaterThan(-1));
    expect(arc2, contains('<time>03-04</time>'));
    expect(arc, contains('height: 60vh'));
  });

  test('tag cloud gradient sizes and per-tag pages, chinese tag encoded', () {
    final files = render([
      post('a', tags: ['dart', 'flutter']),
      post('b', tags: ['dart']),
      post('c', tags: ['中文']),
    ]);
    final cloud = html(files, 'tags/index.html');
    expect(cloud, contains('font-size: 30px; color: #337ab7'));
    expect(cloud, contains('font-size: 15px; color: #bbbbee'));
    expect(cloud, contains('href="/tags/dart/"'));
    final dart = html(files, 'tags/dart/index.html');
    expect(dart, contains('文章a'));
    expect(dart, contains('文章b'));
    expect(dart, isNot(contains('文章c')));
    expect(files.containsKey('tags/${Uri.encodeComponent('中文')}/index.html'),
        isTrue);
    expect(cloud, contains('height: 80vh'));
  });

  test('about page stays out of home list and into search xml', () {
    final files = render(
      [post('a')],
      about: post('about', markdown: '关于我本人', isAbout: true),
    );
    expect(files.containsKey('about/index.html'), isTrue);
    final about = html(files, 'about/index.html');
    expect(about, contains('关于我本人'));
    expect(about, contains('class="page-content"'));
    final home = html(files, 'index.html');
    expect(home, isNot(contains('文章about')));
    final xml = utf8.decode(files['local-search.xml']!);
    expect('<entry>'.allMatches(xml).length, 2);
    expect(xml, contains('<url>/about/</url>'));
  });

  test('local-search.xml lists posts with relative urls and html content', () {
    final files = render([
      post('old', date: DateTime(2026, 1, 1)),
      post('new', date: DateTime(2026, 12, 10), markdown: '正文 new'),
    ]);
    final xml = utf8.decode(files['local-search.xml']!);
    expect(xml.indexOf('<url>/2026/12/10/new/</url>'),
        lessThan(xml.indexOf('<url>/2026/01/01/old/</url>')));
    expect(xml, contains('<content type="html"><![CDATA['));
    expect(xml, contains('正文 new'));
    expect(files.containsKey('content.json'), isFalse);
  });

  test('navbar uses brand text and user icon, about nav conditional', () {
    final without = html(render([post('a')]), 'index.html');
    expect(without, isNot(contains('href="/about/"')));
    expect(without, contains('<strong>Afreto~</strong>'));
    expect(without,
        contains('href="https://raw.githubusercontent.com/Afret1/image/master/img/202205201554336.png"'));
    expect(without, isNot(contains('favicon.png')));
    expect(without, contains('href="/archives/"'));
    expect(without, contains('href="/tags/cave"'));
    final with_ = html(
        render([post('a')], about: post('about', isAbout: true)), 'index.html');
    expect(with_, contains('href="/about/"'));
  });

  test('404 page is noindex with redirect and assets are merged', () {
    final files = render([post('a')]);
    final notFound = html(files, '404.html');
    expect(notFound, contains('noindex,follow'));
    expect(notFound, contains('页面不存在'));
    expect(notFound, contains('setTimeout(redirect, 5000)'));
    expect(files.containsKey('css/main.css'), isTrue);
    expect(files.containsKey('js/boot.js'), isTrue);
    expect(files.containsKey('LICENSE-Fluid.txt'), isTrue);
    expect(files.containsKey('fonts/iconfont.woff2'), isTrue);
  });
}