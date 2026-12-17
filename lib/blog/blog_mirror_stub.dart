import 'blog_config.dart';
import 'blog_mirror_core.dart';

Future<BlogSftpSession> connectBlogSftp(
  BlogConfig config,
  String? knownFingerprint,
  void Function(String fingerprint) rememberFingerprint,
) async {
  throw BlogException('Web 端不支持 SFTP 镜像，请在桌面或手机端操作');
}