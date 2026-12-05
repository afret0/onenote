import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KeyCustody {
  static KeyCustody instance = KeyCustody();

  static const channel = MethodChannel('onenote/key_custody');

  bool get supported =>
      !kIsWeb &&
      !Platform.environment.containsKey('FLUTTER_TEST') &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.android);

  Future<bool> has(String account) async {
    if (!supported) {
      return false;
    }
    try {
      return await channel.invokeMethod<bool>('has', {'account': account}) ??
          false;
    } catch (err) {
      developer.log('skip, 托管密钥存在性探测失败视为无, account: $account, err: $err');
      return false;
    }
  }

  Future<void> put(String account, String payload) async {
    if (!supported) {
      developer.log('skip, 当前平台无系统密钥托管实现, account: $account');
      return;
    }
    try {
      await channel.invokeMethod<void>('put', {
        'account': account,
        'payload': payload,
      });
      developer.log('done, 内容密钥已交系统托管(重启后指纹可取回), account: $account');
    } catch (err) {
      developer.log('fail, 内容密钥托管写入失败本次运行仍可用, account: $account, err: $err');
    }
  }

  Future<String?> take(String account) async {
    if (!supported) {
      return null;
    }
    try {
      final payload =
          await channel.invokeMethod<String>('take', {'account': account});
      developer.log(
          'done, 系统托管密钥取回, account: $account, hit: ${payload != null && payload.isNotEmpty}');
      return payload == null || payload.isEmpty ? null : payload;
    } catch (err) {
      developer.log('fail, 系统托管密钥取回失败回退密码, account: $account, err: $err');
      return null;
    }
  }

  Future<void> drop(String account) async {
    if (!supported) {
      return;
    }
    try {
      await channel.invokeMethod<void>('drop', {'account': account});
      developer.log('done, 系统托管密钥已清除, account: $account');
    } catch (err) {
      developer.log('fail, 系统托管密钥清除失败, account: $account, err: $err');
    }
  }

  Future<void> dropSpace(String prefix) async {
    if (!supported) {
      return;
    }
    try {
      await channel.invokeMethod<void>('dropSpace', {'prefix': prefix});
      developer.log('done, 隐私空间托管密钥已整体清除, prefix: $prefix');
    } catch (err) {
      developer.log('fail, 隐私空间托管密钥清除失败, prefix: $prefix, err: $err');
    }
  }
}