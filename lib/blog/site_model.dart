import 'blog_config.dart';

class SiteFrontExtras {
  const SiteFrontExtras({
    this.isTop = false,
    this.hideInList = false,
    this.sticky = 0,
    this.indexImg = '',
    this.bannerImg = '',
  });

  final bool isTop;
  final bool hideInList;
  final int sticky;
  final String indexImg;
  final String bannerImg;

  int get stickyWeight => sticky > 0 ? sticky : (isTop ? 1 : 0);

  static SiteFrontExtras parse(List<String> extraFront) {
    var isTop = false;
    var hideInList = false;
    var sticky = 0;
    var indexImg = '';
    var bannerImg = '';
    for (final line in extraFront) {
      if (line.startsWith(' ') || line.startsWith('\t')) {
        continue;
      }
      final m = RegExp(r'^([A-Za-z_][\w]*)\s*:\s*(.*)$').firstMatch(line);
      if (m == null) {
        continue;
      }
      final key = m.group(1)!;
      var value = m.group(2)!.trim();
      if (value.length >= 2 &&
          ((value.startsWith('"') && value.endsWith('"')) ||
              (value.startsWith("'") && value.endsWith("'")))) {
        value = value.substring(1, value.length - 1);
      }
      final truthy = value == 'true' || value == '1' || value == 'yes';
      switch (key) {
        case 'isTop':
          isTop = truthy;
        case 'hideInList':
          hideInList = truthy;
        case 'sticky':
          sticky = int.tryParse(value) ?? (truthy ? 1 : 0);
        case 'index_img':
          indexImg = value;
        case 'banner_img':
          bannerImg = value;
      }
    }
    return SiteFrontExtras(
      isTop: isTop,
      hideInList: hideInList,
      sticky: sticky,
      indexImg: indexImg,
      bannerImg: bannerImg,
    );
  }
}

String siteTwoDigits(int v) => v.toString().padLeft(2, '0');

String sitePostDir(int dateMs, String slug) {
  final d = DateTime.fromMillisecondsSinceEpoch(dateMs);
  return '${d.year}/${siteTwoDigits(d.month)}/${siteTwoDigits(d.day)}/$slug';
}

String sitePermalinkHref(String dir) =>
    '/${dir.split('/').map(Uri.encodeComponent).join('/')}/';

class SitePost {
  SitePost({
    required this.noteId,
    required this.title,
    required this.slug,
    required this.dateMs,
    required this.updatedMs,
    required this.tags,
    required this.extras,
    required this.markdown,
    this.isAbout = false,
  });

  final String noteId;
  final String title;
  final String slug;
  final int dateMs;
  final int updatedMs;
  final List<String> tags;
  final SiteFrontExtras extras;
  final String markdown;
  final bool isAbout;

  String get dir => isAbout ? 'about' : sitePostDir(dateMs, slug);

  String get href => sitePermalinkHref(dir);

  String get indexPath => isAbout ? 'about/index.html' : '$dir/index.html';

  String absoluteUrl(String siteUrl) =>
      '${BlogConfig.normalizeSiteUrl(siteUrl)}$href';

  static SitePost fromRecord({
    required String noteId,
    required BlogPublishRecord record,
    required String markdown,
    int? updatedMs,
  }) {
    final extras = SiteFrontExtras.parse(record.extraFront);
    return SitePost(
      noteId: noteId,
      title: record.title,
      slug: record.filename,
      dateMs: record.dateMs,
      updatedMs: updatedMs ?? record.dateMs,
      tags: record.tags,
      extras: extras,
      markdown: markdown,
      isAbout: record.page == 'about',
    );
  }
}

int compareSitePosts(SitePost a, SitePost b) {
  final sticky = b.extras.stickyWeight.compareTo(a.extras.stickyWeight);
  if (sticky != 0) {
    return sticky;
  }
  final date = b.dateMs.compareTo(a.dateMs);
  if (date != 0) {
    return date;
  }
  return a.slug.compareTo(b.slug);
}

class SiteIdentity {
  const SiteIdentity({
    this.title = "Afreto's blog",
    this.subtitle = '由我自横',
    this.brand = 'Afreto~',
    this.author = 'Afreto',
    this.avatar = 'https://github.com/afret0.png',
    this.iconUrl =
        'https://raw.githubusercontent.com/Afret1/image/master/img/202205201554336.png',
    this.coverImg =
        'https://raw.githubusercontent.com/Afret1/image/master/img/202204051301766.png',
    this.typedSubtitle = '歇于雁荡山大龙湫,及三更梦中,星火满天,喜不成寐,赤足跳入草莽中~',
    this.postBannerImg =
        'https://raw.githubusercontent.com/Afret1/image/master/img/202204051313924.png',
    this.archivesBannerImg =
        'https://raw.githubusercontent.com/Afret1/image/master/img/202204051314140.png',
    this.archivesSubtitle = '好读书 不求甚解 每有会意 便欣然忘食~',
    this.tagsBannerImg =
        'https://raw.githubusercontent.com/Afret1/image/master/img/202204051315437.png',
    this.tagsSubtitle = 'do mi mi mi re do, do la so, so so mi la so, re mi re do la re~',
    this.aboutBannerImg =
        'https://img-1257201803.cos.ap-nanjing.myqcloud.com//20220309134615.jpg',
    this.footerMotto = '遇事不决,可问春风~',
  });

  final String title;
  final String subtitle;
  final String brand;
  final String author;
  final String avatar;
  final String iconUrl;
  final String coverImg;
  final String typedSubtitle;
  final String postBannerImg;
  final String archivesBannerImg;
  final String archivesSubtitle;
  final String tagsBannerImg;
  final String tagsSubtitle;
  final String aboutBannerImg;
  final String footerMotto;
}