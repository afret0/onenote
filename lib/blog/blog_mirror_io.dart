import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'blog_config.dart';
import 'blog_mirror_core.dart';

Future<BlogSftpSession> connectBlogSftp(
  BlogConfig config,
  String? knownFingerprint,
  void Function(String fingerprint) rememberFingerprint,
) async {
  final socket = await SSHSocket.connect(
          config.sftpHost.trim(), config.effectiveSftpPort,
          timeout: const Duration(seconds: 15))
      .catchError((Object err) {
    throw BlogException('无法连接服务器 ${config.sftpHost}:'
        '${config.effectiveSftpPort}（$err）');
  });
  List<SSHKeyPair>? identities;
  if (config.sftpKey.trim().isNotEmpty) {
    try {
      identities = SSHKeyPair.fromPem(config.sftpKey,
          config.sftpKeyPass.isEmpty ? null : config.sftpKeyPass);
    } catch (err) {
      socket.destroy();
      throw BlogException('私钥解析失败（格式或口令错误）：$err');
    }
  }
  String? seenFingerprint;
  final client = SSHClient(
    socket,
    username: config.sftpUser.trim(),
    identities: identities,
    onPasswordRequest:
        config.sftpPass.isEmpty ? null : () => config.sftpPass,
    onVerifyHostKey: (type, fingerprint) {
      final fp = utf8.decode(fingerprint);
      if (knownFingerprint != null &&
          knownFingerprint.isNotEmpty &&
          knownFingerprint != fp) {
        return false;
      }
      seenFingerprint = fp;
      return true;
    },
    handshakeTimeout: const Duration(seconds: 20),
    authTimeout: const Duration(seconds: 20),
  );
  try {
    await client.authenticated;
  } catch (err) {
    client.close();
    if (seenFingerprint != null &&
        knownFingerprint != null &&
        knownFingerprint.isNotEmpty &&
        knownFingerprint != seenFingerprint) {
      throw BlogException('服务器主机密钥已变化，为防中间人攻击已拒绝连接；'
          '确认服务器重装/更换后在博客设置里重置主机指纹');
    }
    throw BlogException('SSH 认证失败（检查账号/密码/私钥）：$err');
  }
  final fp = seenFingerprint;
  if (fp != null) {
    rememberFingerprint(fp);
  }
  final sftp = await client.sftp();
  return _SftpSession(client, sftp, config.sftpDir.trim());
}

class _SftpSession implements BlogSftpSession {
  _SftpSession(this._client, this._sftp, this._root);

  final SSHClient _client;
  final SftpClient _sftp;
  final String _root;
  final Set<String> _ensuredDirs = {};

  String _remote(String path) {
    final root = _root.endsWith('/')
        ? _root.substring(0, _root.length - 1)
        : _root;
    return '$root/$path';
  }

  Future<void> _ensureDir(String dir) async {
    if (dir.isEmpty || dir == '/' || _ensuredDirs.contains(dir)) {
      return;
    }
    final parent = dir.contains('/')
        ? dir.substring(0, dir.lastIndexOf('/'))
        : '';
    await _ensureDir(parent);
    try {
      await _sftp.mkdir(dir);
    } on SftpStatusError catch (err) {
      try {
        await _sftp.stat(dir);
      } catch (_) {
        throw BlogException('创建目录失败 $dir（${err.message}）');
      }
    }
    _ensuredDirs.add(dir);
  }

  @override
  Future<void> put(String path, Uint8List bytes) async {
    final remote = _remote(path);
    final dir = remote.substring(0, remote.lastIndexOf('/'));
    await _ensureDir(dir);
    final file = await _sftp.open(remote,
        mode: SftpFileOpenMode.write |
            SftpFileOpenMode.create |
            SftpFileOpenMode.truncate);
    try {
      await file.writeBytes(bytes).timeout(const Duration(seconds: 120));
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> remove(String path) async {
    try {
      await _sftp.remove(_remote(path));
    } on SftpStatusError catch (err) {
      if (err.code != SftpStatusCode.noSuchFile) {
        rethrow;
      }
    }
  }

  @override
  Future<void> close() async {
    _client.close();
  }
}