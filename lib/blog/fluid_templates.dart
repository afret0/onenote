import 'dart:convert';

import 'markdown_html.dart';
import 'site_model.dart';
import 'fluid_assets.dart';

const String fluidThemeVersion = '1.8.14';
const String fluidThemeUrl = 'https://github.com/fluid-dev/hexo-theme-fluid';

class FluidSite {
  FluidSite({
    required this.identity,
    required this.siteUrl,
    required this.posts,
    required this.assets,
    this.about,
  });

  final SiteIdentity identity;
  final String siteUrl;
  final List<SitePost> posts;
  final SitePost? about;
  final FluidAssets assets;

  String get siteHost => Uri.parse(siteUrl).host;

  List<SitePost> get homePosts =>
      posts.where((p) => !p.extras.hideInList).toList()
        ..sort(compareSitePosts);

  Map<String, int> get tagCounts {
    final counts = <String, int>{};
    for (final post in posts) {
      for (final tag in post.tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    return counts;
  }

  String tagHref(String tag) => '/tags/${Uri.encodeComponent(tag)}/';

  String absolute(String href) => '$siteUrl$href';
}

class SiteRenderedPost {
  SiteRenderedPost(this.post, this.result, this.excerptHtml, this.excerptPlain);

  final SitePost post;
  final MarkdownRenderResult result;
  final String excerptHtml;
  final String excerptPlain;
}

Map<String, SiteRenderedPost> renderAllPosts(
  FluidSite site, {
  String Function(String imgTag, String src)? imgWrap,
}) {
  final map = <String, SiteRenderedPost>{};
  final all = [...site.posts, if (site.about != null) site.about!];
  for (final post in all) {
    final result = renderSiteMarkdown(post.markdown,
        siteHost: site.siteHost, imgWrap: imgWrap);
    final more = siteSplitMore(post.markdown);
    String excerptHtml;
    String excerptPlain;
    if (more != null) {
      final part = renderSiteMarkdown(more,
          siteHost: site.siteHost, imgWrap: imgWrap);
      excerptHtml = part.html;
      excerptPlain = part.plainText;
    } else {
      excerptHtml = '';
      excerptPlain = siteAutoExcerpt(result.plainText, maxChars: 200);
    }
    map[post.noteId] =
        SiteRenderedPost(post, result, excerptHtml, excerptPlain);
  }
  return map;
}

String _esc(String value) => siteHtmlEscape(value);

String _fmtDateDash(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.year}-${siteTwoDigits(d.month)}-${siteTwoDigits(d.day)}';
}

String _fmtDateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_fmtDateDash(ms)} ${siteTwoDigits(d.hour)}:${siteTwoDigits(d.minute)}';
}

String _fmtMonthDay(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${siteTwoDigits(d.month)}-${siteTwoDigits(d.day)}';
}

String _fluidConfig(FluidSite site) => jsonEncode({
      'hostname': site.siteHost,
      'root': '/',
      'version': fluidThemeVersion,
      'typing': {
        'enable': true,
        'typeSpeed': 80,
        'cursorChar': '_',
        'loop': false,
        'scope': []
      },
      'anchorjs': {
        'enable': true,
        'element': 'h1,h2,h3,h4,h5,h6',
        'placement': 'left',
        'visible': 'hover',
        'icon': ''
      },
      'progressbar': {
        'enable': true,
        'height_px': 3,
        'color': '#29d',
        'options': {'showSpinner': false, 'trickleSpeed': 100}
      },
      'code_language': {'enable': true, 'default': 'TEXT'},
      'copy_btn': true,
      'image_caption': {'enable': true},
      'image_zoom': {
        'enable': true,
        'img_url_replace': ['', '']
      },
      'toc': {
        'enable': true,
        'placement': 'right',
        'headingSelector': 'h1,h2,h3,h4,h5,h6',
        'collapseDepth': 0
      },
      'lazyload': {
        'enable': true,
        'loading_img': '/img/loading.gif',
        'onlypost': false,
        'offset_factor': 2
      },
      'web_analytics': {'enable': false},
      'search_path': '/local-search.xml',
    });

String fluidHead(
  FluidSite site, {
  required String title,
  required String description,
  required String canonicalHref,
  String robots = 'index,follow',
}) {
  final canonical = site.absolute(canonicalHref);
  return '<head>'
      '<meta charset="UTF-8">'
      '<link rel="apple-touch-icon" sizes="76x76" href="/img/fluid.png">'
      '<link rel="icon" href="${_esc(site.identity.iconUrl)}">'
      '<meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, shrink-to-fit=no">'
      '<meta http-equiv="x-ua-compatible" content="ie=edge">'
      '<meta name="theme-color" content="#2f4154">'
      '<meta name="author" content="${_esc(site.identity.author)}">'
      '<meta name="robots" content="$robots">'
      '<meta property="og:type" content="website">'
      '<meta property="og:title" content="${_esc(title)}">'
      '<meta property="og:url" content="${_esc(canonical)}">'
      '<meta property="og:site_name" content="${_esc(site.identity.title)}">'
      '<meta property="og:locale" content="zh_CN">'
      '<meta name="twitter:card" content="summary_large_image">'
      '<title>${_esc(title)}</title>'
      '<meta name="description" content="${_esc(description)}">'
      '<link rel="canonical" href="${_esc(canonical)}">'
      '<link rel="stylesheet" href="/css/vendor/bootstrap.min.css">'
      '<link rel="stylesheet" href="/css/iconfont.css">'
      '<link rel="stylesheet" href="/css/main.css">'
      '<link id="highlight-css" rel="stylesheet" href="/css/highlight.css">'
      '<link id="highlight-css-dark" rel="stylesheet" href="/css/highlight-dark.css">'
      '<script id="fluid-configs">var Fluid = window.Fluid || {};'
      'var CONFIG = ${_fluidConfig(site)};</script>'
      '<script src="/js/utils.js"></script>'
      '<script src="/js/color-schema.js"></script>'
      '</head>';
}

String fluidNavbar(FluidSite site) {
  final menu = <(String, String)>[
    (site.identity.subtitle, '/'),
    ('不求甚解', '/archives/'),
    ('四时风物', '/tags/cave'),
    ('风之甬道', '/tags/'),
    ('星火满天', '/about/'),
  ];
  final buf = StringBuffer();
  for (final entry in menu) {
    if (entry.$2 == '/about/' && site.about == null) {
      continue;
    }
    buf.write('<li class="nav-item"><a class="nav-link" href="${entry.$2}">'
        '${_esc(entry.$1)}</a></li>');
  }
  return '<nav id="navbar" class="navbar fixed-top navbar-expand-lg navbar-dark scrolling-navbar">'
      '<div class="container">'
      '<a class="navbar-brand" href="/"><strong>${_esc(site.identity.brand)}</strong></a>'
      '<button id="navbar-toggler-btn" class="navbar-toggler" type="button" data-toggle="collapse" '
      'data-target="#navbarSupportedContent" aria-controls="navbarSupportedContent" '
      'aria-expanded="false" aria-label="Toggle navigation">'
      '<div class="animated-icon"><span></span><span></span><span></span></div></button>'
      '<div class="collapse navbar-collapse" id="navbarSupportedContent">'
      '<ul class="navbar-nav ml-auto text-center">$buf'
      '<li class="nav-item" id="search-btn">'
      '<a class="nav-link" target="_self" href="javascript:;" data-toggle="modal" data-target="#modalSearch" aria-label="Search">'
      '&nbsp;<i class="iconfont icon-search"></i>&nbsp;</a></li>'
      '<li class="nav-item" id="color-toggle-btn">'
      '<a class="nav-link" target="_self" href="javascript:;" aria-label="Color Toggle">&nbsp;'
      '<i class="iconfont icon-dark" id="color-toggle-icon"></i>&nbsp;</a></li>'
      '</ul></div></div></nav>';
}

String fluidIndexCard(SiteRenderedPost item) {
  final post = item.post;
  final img = post.extras.indexImg;
  final imgCol = img.isEmpty
      ? ''
      : '<div class="col-12 col-md-4 m-auto index-img">'
          '<a href="${post.href}" target="_self">'
          '<img src="${_esc(img)}" srcset="/img/loading.gif" lazyload alt="${_esc(post.title)}">'
          '</a></div>';
  final infoCol = img.isEmpty ? 'col-12' : 'col-12 col-md-8';
  return '<div class="row mx-auto index-card">$imgCol'
      '<article class="$infoCol mx-auto index-info">'
      '<h1 class="index-header"><a href="${post.href}" target="_self">'
      '${_esc(post.title)}</a></h1>'
      '<a class="index-excerpt" href="${post.href}" target="_self"><div>'
      '${_esc(item.excerptPlain)}</div></a>'
      '<div class="index-btm post-metas"><div class="post-meta mr-3">'
      '<i class="iconfont icon-date"></i>'
      '<time datetime="${_fmtDateTime(post.dateMs)}" pubdate>${_fmtDateDash(post.dateMs)}</time>'
      '</div></div></article></div>';
}

String fluidPagination({
  required int current,
  required int total,
  String base = '/page/',
  String firstHref = '/',
}) {
  if (total <= 1) {
    return '';
  }
  String hrefOf(int page) => page == 1 ? firstHref : '$base$page/#board';
  final buf = StringBuffer('<nav class="pagination" id="pagination">');
  if (current > 1) {
    buf.write('<a class="extend prev" rel="prev" href="${hrefOf(current - 1)}">'
        '<i class="iconfont icon-arrowleft"></i></a>');
  }
  for (var page = 1; page <= total; page++) {
    if (page == current) {
      buf.write('<span class="page-number current">$page</span>');
    } else {
      buf.write('<a class="page-number" href="${hrefOf(page)}">$page</a>');
    }
  }
  if (current < total) {
    buf.write('<a class="extend next" rel="next" href="${hrefOf(current + 1)}">'
        '<i class="iconfont icon-arrowright"></i></a>');
  }
  buf.write('</nav>');
  return buf.toString();
}

String fluidBoard(String body, {bool zeroMargin = false}) =>
    '<div class="container nopadding-x-md"><div id="board"'
    '${zeroMargin ? ' style="margin-top: 0"' : ''}>'
    '<div class="container"><div class="row"><div class="col-12 col-md-10 m-auto">'
    '$body'
    '</div></div></div></div></div>';

String fluidPostBody(
  FluidSite site,
  SiteRenderedPost item, {
  SiteRenderedPost? prev,
  SiteRenderedPost? next,
}) {
  final post = item.post;
  final tags = StringBuffer();
  if (post.tags.isNotEmpty) {
    tags.write('<div class="post-meta"><i class="iconfont icon-tags"></i>');
    for (final tag in post.tags) {
      tags.write('<a href="${site.tagHref(tag)}">#${_esc(tag)}</a>');
    }
    tags.write('</div>');
  }
  String prevNext(SiteRenderedPost? other, String dir, String icon, String label) {
    if (other == null) {
      return '<article class="post-$dir col-6"></article>';
    }
    return '<article class="post-$dir col-6">'
        '<a href="${other.post.href}" title="${_esc(other.post.title)}">'
        '<i class="iconfont icon-$icon"></i>'
        '<span class="hidden-mobile">${_esc(other.post.title)}</span>'
        '<span class="visible-mobile">$label</span></a></article>';
  }

  return '<div class="container-fluid nopadding-x"><div class="row nomargin-x">'
      '<div class="side-col d-none d-lg-block col-lg-2"></div>'
      '<div class="col-lg-8 nopadding-x-md"><div class="container nopadding-x-md" id="board-ctn">'
      '<div id="board"><article class="post-content mx-auto">'
      '<h1 style="display: none">${_esc(post.title)}</h1>'
      '<div class="markdown-body">${item.result.html}</div>'
      '<hr/><div><div class="post-metas my-3">$tags</div>'
      '<div class="post-prevnext my-3">'
      '${prevNext(prev, 'prev', 'arrowleft', '上一篇')}'
      '${prevNext(next, 'next', 'arrowright', '下一篇')}'
      '</div></div></article></div></div></div>'
      '<div class="side-col d-none d-lg-block col-lg-2">'
      '<aside class="sidebar" style="margin-left: -1rem"><div id="toc">'
      '<p class="toc-header"><i class="iconfont icon-list"></i>&nbsp;目录</p>'
      '<div class="toc-body" id="toc-body"></div></div></aside></div>'
      '</div></div>';
}

String fluidListBody(List<SitePost> posts) {
  final buf = StringBuffer('<div class="list-group">'
      '<p class="h4">共计 ${posts.length} 篇文章</p><hr>');
  var year = 0;
  for (final post in posts) {
    final y = DateTime.fromMillisecondsSinceEpoch(post.dateMs).year;
    if (y != year) {
      year = y;
      buf.write('<p class="h5">$y</p>');
    }
    buf.write('<a href="${post.href}" class="list-group-item list-group-item-action">'
        '<time>${_fmtMonthDay(post.dateMs)}</time>'
        '<div class="list-group-item-title">${_esc(post.title)}</div></a>');
  }
  buf.write('</div>');
  return buf.toString();
}

String fluidTagCloud(FluidSite site) {
  final counts = site.tagCounts;
  if (counts.isEmpty) {
    return '<div class="text-center tagcloud"></div>';
  }
  final names = counts.keys.toList()..sort();
  final maxCount = counts.values.reduce((a, b) => a > b ? a : b);
  const from = [0xbb, 0xbb, 0xee];
  const to = [0x33, 0x7a, 0xb7];
  final buf = StringBuffer('<div class="text-center tagcloud">');
  for (final name in names) {
    final count = counts[name]!;
    final t = maxCount <= 1 ? 0.0 : (count - 1) / (maxCount - 1);
    final size = (15 + 15 * t).round();
    final color = '#'
        '${List.generate(3, (i) => (from[i] + (to[i] - from[i]) * t).round().toRadixString(16).padLeft(2, '0')).join()}';
    buf.write('<a href="${site.tagHref(name)}" style="font-size: ${size}px; color: $color">'
        '${_esc(name)}</a>');
  }
  buf.write('</div>');
  return buf.toString();
}

String fluidFooter(FluidSite site) => '<footer><div class="footer-inner">'
    '<div class="footer-content">${_esc(site.identity.footerMotto)}</div>'
    '</div></footer>';

String fluidScrollTop() => '<a id="scroll-top-button" aria-label="TOP" href="#" role="button">'
    '<i class="iconfont icon-arrowup" aria-hidden="true"></i></a>';

String fluidSearchModal() => '<div class="modal fade" id="modalSearch" tabindex="-1" role="dialog" '
    'aria-labelledby="ModalLabel" aria-hidden="true">'
    '<div class="modal-dialog modal-dialog-scrollable modal-lg" role="document">'
    '<div class="modal-content"><div class="modal-header text-center">'
    '<h4 class="modal-title w-100 font-weight-bold">搜索</h4>'
    '<button type="button" id="local-search-close" class="close" data-dismiss="modal" aria-label="Close">'
    '<span aria-hidden="true">&times;</span></button></div>'
    '<div class="modal-body mx-3"><div class="md-form mb-5">'
    '<input type="text" id="local-search-input" class="form-control validate">'
    '<label data-error="x" data-success="v" for="local-search-input">关键词</label></div>'
    '<div class="list-group" id="local-search-result"></div></div></div></div></div>';

const String _nprogressInline = '''
    NProgress.configure({"showSpinner":false,"trickleSpeed":100})
    NProgress.start()
    window.addEventListener('load', function() {
      NProgress.done();
    })
''';

const String _typingInline = '''
    (function (window, document) {
      var typing = Fluid.plugins.typing;
      var subtitle = document.getElementById('subtitle');
      if (!subtitle || !typing) {
        return;
      }
      var text = subtitle.getAttribute('data-typed-text');
      typing(text);
    })(window, document);
''';

const String _tocInline = '''
  Fluid.utils.createScript('/js/vendor/tocbot.min.js', function() {
    var toc = jQuery('#toc');
    if (toc.length === 0 || !window.tocbot) { return; }
    var boardCtn = jQuery('#board-ctn');
    var boardTop = boardCtn.offset().top;
    window.tocbot.init({
      tocSelector     : '#toc-body',
      contentSelector : '.markdown-body',
      headingSelector : CONFIG.toc.headingSelector || 'h1,h2,h3,h4,h5,h6',
      linkClass       : 'tocbot-link',
      activeLinkClass : 'tocbot-active-link',
      listClass       : 'tocbot-list',
      isCollapsedClass: 'tocbot-is-collapsed',
      collapsibleClass: 'tocbot-is-collapsible',
      collapseDepth   : CONFIG.toc.collapseDepth || 0,
      scrollSmooth    : true,
      headingsOffset  : -boardTop
    });
    if (toc.find('.toc-list-item').length > 0) {
      toc.css('visibility', 'visible');
    }
  });
''';

const String _codeWidgetInline = r'''
  (function() {
    var enableLang = CONFIG.code_language.enable && CONFIG.code_language.default;
    var enableCopy = CONFIG.copy_btn;
    if (!enableLang && !enableCopy) {
      return;
    }
    function getBgClass(ele) {
      return Fluid.utils.getBackgroundLightness(ele) >= 0 ? 'code-widget-light' : 'code-widget-dark';
    }
    var copyTmpl = '';
    copyTmpl += '<div class="code-widget">';
    copyTmpl += 'LANG';
    copyTmpl += '</div>';
    jQuery('.markdown-body pre').each(function() {
      var $pre = jQuery(this);
      if ($pre.find('code.mermaid').length > 0) {
        return;
      }
      if ($pre.find('span.line').length > 0) {
        return;
      }
      var lang = '';
      if (enableLang) {
        lang = CONFIG.code_language.default;
        if ($pre[0].children.length > 0 && $pre[0].children[0].classList.length >= 2 && $pre.children().hasClass('hljs')) {
          lang = $pre[0].children[0].classList[1];
        } else if ($pre[0].getAttribute('data-language')) {
          lang = $pre[0].getAttribute('data-language');
        } else if ($pre.parent().hasClass('markdown-body') && $pre[0].classList.length === 0) {
          $pre.wrap('<div class="code-wrapper"></div>');
        }
        lang = lang.toUpperCase().replace('NONE', CONFIG.code_language.default);
      }
      $pre.append(copyTmpl.replace('LANG', lang).replace('code-widget">',
        getBgClass($pre[0]) + (enableCopy ? ' code-widget copy-btn" data-clipboard-snippet><i class="iconfont icon-copy"></i>' : ' code-widget">')));
      if (enableCopy) {
        Fluid.utils.createScript('/js/vendor/clipboard.min.js', function() {
          var clipboard = new window.ClipboardJS('.copy-btn', {
            target: function(trigger) {
              var nodes = trigger.parentNode.childNodes;
              for (var i = 0; i < nodes.length; i++) {
                if (nodes[i].tagName === 'CODE') {
                  return nodes[i];
                }
              }
            }
          });
          clipboard.on('success', function(e) {
            e.clearSelection();
            e.trigger.innerHTML = e.trigger.innerHTML.replace('icon-copy', 'icon-success');
            setTimeout(function() {
              e.trigger.innerHTML = e.trigger.innerHTML.replace('icon-success', 'icon-copy');
            }, 2000);
          });
        });
      }
    });
  })();
''';

const String _anchorInline = '''
  Fluid.utils.createScript('/js/vendor/anchor.min.js', function() {
    window.anchors.options = {
      placement: CONFIG.anchorjs.placement,
      visible  : CONFIG.anchorjs.visible
    };
    if (CONFIG.anchorjs.icon) {
      window.anchors.options.icon = CONFIG.anchorjs.icon;
    }
    var el = (CONFIG.anchorjs.element || 'h1,h2,h3,h4,h5,h6').split(',');
    var res = [];
    for (var item of el) {
      res.push('.markdown-body > ' + item.trim());
    }
    if (CONFIG.anchorjs.placement === 'left') {
      window.anchors.options.class = 'anchorjs-link-left';
    }
    window.anchors.add(res.join(', '));
  });
''';

const String _fancyboxInline = '''
  Fluid.utils.createScript('/js/vendor/jquery.fancybox.min.js', function() {
    Fluid.plugins.fancyBox();
  });
''';

String fluidScripts(FluidSite site, {bool post = false, bool typed = false}) {
  final buf = StringBuffer()
    ..write('<script src="/js/vendor/nprogress.min.js"></script>')
    ..write('<link rel="stylesheet" href="/css/vendor/nprogress.min.css">')
    ..write('<script>$_nprogressInline</script>')
    ..write('<script src="/js/vendor/jquery.min.js"></script>')
    ..write('<script src="/js/vendor/bootstrap.min.js"></script>')
    ..write('<script src="/js/events.js"></script>')
    ..write('<script src="/js/plugins.js"></script>');
  if (typed) {
    buf
      ..write('<script src="/js/vendor/typed.min.js"></script>')
      ..write('<script>$_typingInline</script>');
  }
  buf
    ..write('<script src="/js/img-lazyload.js"></script>')
    ..write('<script src="/js/local-search.js"></script>');
  if (post) {
    buf
      ..write('<script src="/js/vendor/highlight.min.js"></script>')
      ..write('<script>document.querySelectorAll(".markdown-body pre code.hljs")'
          '.forEach(function(el){hljs.highlightElement(el);});</script>')
      ..write('<script>$_tocInline</script>')
      ..write('<script>$_codeWidgetInline</script>')
      ..write('<script>$_anchorInline</script>')
      ..write('<script>$_fancyboxInline</script>')
      ..write('<script>Fluid.plugins.imageCaption();</script>');
  }
  buf.write('<script src="/js/boot.js"></script>');
  return buf.toString();
}

String fluidPageShell(
  FluidSite site, {
  required String title,
  required String description,
  required String canonicalHref,
  required String body,
  String robots = 'index,follow',
  String bannerHeight = '60vh',
  String? bannerImg,
  String typedText = '',
  bool scrollDown = false,
  bool post = false,
}) {
  final img = bannerImg ?? site.identity.coverImg;
  return '<!DOCTYPE html><html lang="zh-CN" data-default-color-scheme="auto">'
      '${fluidHead(site, title: title, description: description, canonicalHref: canonicalHref, robots: robots)}'
      '<body><header>'
      '<div class="header-inner" style="height: $bannerHeight;">'
      '${fluidNavbar(site)}'
      '<div id="banner" class="banner" parallax=true '
      'style="background: url(\'${_esc(img)}\') no-repeat center center; background-size: cover;">'
      '<div class="full-bg-img"><div class="mask flex-center" style="background-color: rgba(0, 0, 0, 0.3)">'
      '<div class="banner-text text-center fade-in-up"><div class="h2">'
      '<span id="subtitle" data-typed-text="${_esc(typedText)}"></span>'
      '</div><div class="mt-3"></div><div class="mt-1"></div></div>'
      '${scrollDown ? '<div class="scroll-down-bar"><i class="iconfont icon-arrowdown"></i></div>' : ''}'
      '</div></div></div></div></header>'
      '<main>$body${fluidScrollTop()}${fluidSearchModal()}</main>'
      '${fluidFooter(site)}'
      '${fluidScripts(site, post: post, typed: typedText.isNotEmpty)}'
      '<noscript><div class="noscript-warning">博客在允许 JavaScript 运行的环境下浏览效果更佳</div></noscript>'
      '</body></html>';
}