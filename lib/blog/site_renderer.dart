import 'dart:convert';
import 'dart:typed_data';

import 'markdown_html.dart';
import 'site_model.dart';
import 'fluid_templates.dart';

const int sitePerPage = 10;

Map<String, Uint8List> renderSite(FluidSite site) {
  final rendered = renderAllPosts(site);
  final home = site.homePosts;
  final files = <String, Uint8List>{};

  void put(String path, String html) {
    files[path] = Uint8List.fromList(utf8.encode(html));
  }

  void putPaged({
    required List<SitePost> items,
    required String Function(int page) pathOf,
    required String Function(int page) hrefOf,
    required String title,
    required String description,
    required String bannerImg,
    required String typedText,
    required String paginationBase,
    required String paginationFirst,
    String bannerHeight = '60vh',
    bool scrollDown = false,
    String Function(List<SitePost> slice)? bodyOf,
  }) {
    final pageCount =
        items.isEmpty ? 1 : (items.length + sitePerPage - 1) ~/ sitePerPage;
    for (var page = 1; page <= pageCount; page++) {
      final slice =
          items.skip((page - 1) * sitePerPage).take(sitePerPage).toList();
      final body = bodyOf != null
          ? bodyOf(slice)
          : fluidBoard(
              slice.map((p) => fluidIndexCard(rendered[p.noteId]!)).join(),
              zeroMargin: true);
      put(pathOf(page), fluidPageShell(
        site,
        title: title,
        description: description,
        canonicalHref: hrefOf(page),
        body: '$body'
            '${fluidPagination(current: page, total: pageCount, base: paginationBase, firstHref: paginationFirst)}',
        bannerHeight: bannerHeight,
        bannerImg: bannerImg,
        typedText: typedText,
        scrollDown: scrollDown && page == 1,
      ));
    }
  }

  putPaged(
    items: home,
    pathOf: (page) => page == 1 ? 'index.html' : 'page/$page/index.html',
    hrefOf: (page) => page == 1 ? '/' : '/page/$page/',
    title: site.identity.title,
    description: site.identity.subtitle,
    bannerImg: site.identity.coverImg,
    typedText: site.identity.typedSubtitle,
    paginationBase: '/page/',
    paginationFirst: '/',
    bannerHeight: '100vh',
    scrollDown: true,
  );

  final byDate = [...site.posts]
    ..sort((a, b) {
      final date = b.dateMs.compareTo(a.dateMs);
      return date != 0 ? date : a.slug.compareTo(b.slug);
    });
  for (var i = 0; i < byDate.length; i++) {
    final post = byDate[i];
    final item = rendered[post.noteId]!;
    final prev = i > 0 ? rendered[byDate[i - 1].noteId] : null;
    final next = i + 1 < byDate.length ? rendered[byDate[i + 1].noteId] : null;
    put(post.indexPath, fluidPageShell(
      site,
      title: '${post.title} - ${site.identity.title}',
      description: item.excerptPlain,
      canonicalHref: post.href,
      body: fluidPostBody(site, item, prev: prev, next: next),
      bannerHeight: '70vh',
      bannerImg: post.extras.bannerImg.isEmpty
          ? site.identity.postBannerImg
          : post.extras.bannerImg,
      typedText: post.title,
      post: true,
    ));
  }

  putPaged(
    items: byDate,
    pathOf: (page) =>
        page == 1 ? 'archives/index.html' : 'archives/page/$page/index.html',
    hrefOf: (page) => page == 1 ? '/archives/' : '/archives/page/$page/',
    title: '归档 - ${site.identity.title}',
    description: site.identity.archivesSubtitle,
    bannerImg: site.identity.archivesBannerImg,
    typedText: site.identity.archivesSubtitle,
    paginationBase: '/archives/page/',
    paginationFirst: '/archives/',
    bodyOf: (slice) => fluidBoard(fluidListBody(slice)),
  );

  put('tags/index.html', fluidPageShell(
    site,
    title: '标签 - ${site.identity.title}',
    description: site.identity.tagsSubtitle,
    canonicalHref: '/tags/',
    body: fluidBoard(fluidTagCloud(site)),
    bannerHeight: '80vh',
    bannerImg: site.identity.tagsBannerImg,
    typedText: site.identity.tagsSubtitle,
  ));

  final tagNames = site.tagCounts.keys.toList()..sort();
  for (final tag in tagNames) {
    final tagged = byDate.where((p) => p.tags.contains(tag)).toList();
    final base = 'tags/${Uri.encodeComponent(tag)}';
    putPaged(
      items: tagged,
      pathOf: (page) =>
          page == 1 ? '$base/index.html' : '$base/page/$page/index.html',
      hrefOf: (page) =>
          page == 1 ? site.tagHref(tag) : '${site.tagHref(tag)}page/$page/',
      title: '标签 - $tag - ${site.identity.title}',
      description: site.identity.tagsSubtitle,
      bannerImg: site.identity.tagsBannerImg,
      typedText: '${site.identity.tagsSubtitle} - $tag',
      paginationBase: '${site.tagHref(tag)}page/',
      paginationFirst: site.tagHref(tag),
      bannerHeight: '80vh',
      bodyOf: (slice) => fluidBoard(fluidListBody(slice)),
    );
  }

  if (site.about != null) {
    final about = site.about!;
    final item = rendered[about.noteId]!;
    put(about.indexPath, fluidPageShell(
      site,
      title: '${about.title} - ${site.identity.title}',
      description: item.excerptPlain,
      canonicalHref: about.href,
      body: fluidBoard(
          '<article class="page-content">${item.result.html}</article>'),
      bannerHeight: '60vh',
      bannerImg: site.identity.aboutBannerImg,
      typedText: 'about',
    ));
  }

  put('404.html', fluidPageShell(
    site,
    title: '页面不存在 - ${site.identity.title}',
    description: site.identity.subtitle,
    canonicalHref: '/404.html',
    robots: 'noindex,follow',
    body: '<script>function redirect() { location.href = "/"; }'
        'setTimeout(redirect, 5000)</script>',
    bannerHeight: '85vh',
    bannerImg: '/img/default.png',
    typedText: '页面不存在',
  ));

  files['local-search.xml'] =
      Uint8List.fromList(utf8.encode(_searchXml(site, rendered, byDate)));

  for (final entry in site.assets.files.entries) {
    files[entry.key] = entry.value;
  }
  return files;
}

String _searchXml(
  FluidSite site,
  Map<String, SiteRenderedPost> rendered,
  List<SitePost> byDate,
) {
  String cdata(String html) =>
      '<![CDATA[${html.replaceAll(']]>', ']]]]><![CDATA[>')}]]>';
  final buf = StringBuffer('<search>');
  void entryOf(SitePost post) {
    final item = rendered[post.noteId]!;
    buf
      ..write('<entry><title>${siteHtmlEscape(post.title)}</title>')
      ..write('<link href="${post.href}"/>')
      ..write('<url>${post.href}</url>')
      ..write('<content type="html">${cdata(item.result.html)}</content>')
      ..write('</entry>');
  }

  for (final post in byDate) {
    entryOf(post);
  }
  if (site.about != null) {
    entryOf(site.about!);
  }
  buf.write('</search>');
  return buf.toString();
}