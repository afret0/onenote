import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

class ContentCipherException implements Exception {
  ContentCipherException(this.message);

  final String message;

  @override
  String toString() => 'content cipher failure: $message';
}

class ContentCipher {
  static const prefix = 'enc:v1:';
  static const keyBytes = 32;
  static const _nonceBytes = 12;
  static const _tagBits = 128;
  static final RegExp _envelope =
      RegExp(r'^enc:v1:(notebook|note):([^:]+):([A-Za-z0-9+/=]+)$');

  static bool isEncrypted(String content) => content.startsWith(prefix);

  static String? scopeOf(String content) {
    final m = _envelope.firstMatch(content);
    return m == null ? null : '${m.group(1)}:${m.group(2)}';
  }

  static String scopeDir(String scope) => scope.replaceAll(':', '_');

  static String notebookScope(String id) => 'notebook:$id';

  static String noteScope(String id) => 'note:$id';

  static Uint8List deriveKey(String password, String saltB64) {
    final salt = Uint8List.fromList(
        utf8.encode('onenote-enc-v1:') + base64Decode(saltB64));
    return _argon2(password, salt);
  }

  static Uint8List _argon2(String password, Uint8List salt) {
    final generator = Argon2BytesGenerator()
      ..init(Argon2Parameters(
        Argon2Parameters.ARGON2_id,
        salt,
        desiredKeyLength: keyBytes,
        iterations: 2,
        memory: 19456,
        lanes: 1,
      ));
    final out = Uint8List(keyBytes);
    generator.deriveKey(
        Uint8List.fromList(utf8.encode(password)), 0, out, 0);
    return out;
  }

  static const _isolateThresholdBytes = 32 * 1024;

  static bool get _useIsolate =>
      !kIsWeb && !Platform.environment.containsKey('FLUTTER_TEST');

  static Future<Uint8List> deriveKeyAsync(String password, String saltB64) {
    if (!_useIsolate) {
      return Future.value(deriveKey(password, saltB64));
    }
    return Isolate.run(() => deriveKey(password, saltB64));
  }

  static Future<String> encryptAsync(
      String plain, String scope, Uint8List key) {
    if (!_useIsolate || plain.length < _isolateThresholdBytes) {
      return Future.value(encrypt(plain, scope, key));
    }
    return Isolate.run(() => encrypt(plain, scope, key));
  }

  static Future<String> decryptAsync(String envelope, Uint8List key) {
    if (!_useIsolate || envelope.length < _isolateThresholdBytes) {
      return Future.value(decrypt(envelope, key));
    }
    return Isolate.run(() => decrypt(envelope, key));
  }

  static Future<Uint8List> encryptBytesAsync(Uint8List plain, Uint8List key) {
    if (!_useIsolate || plain.length < _isolateThresholdBytes) {
      return Future.value(encryptBytes(plain, key));
    }
    return Isolate.run(() => encryptBytes(plain, key));
  }

  static Future<Uint8List> decryptBytesAsync(Uint8List sealed, Uint8List key) {
    if (!_useIsolate || sealed.length < _isolateThresholdBytes) {
      return Future.value(decryptBytes(sealed, key));
    }
    return Isolate.run(() => decryptBytes(sealed, key));
  }

  static String encrypt(String plain, String scope, Uint8List key) {
    final nonce = Uint8List.fromList(
        List.generate(_nonceBytes, (_) => Random.secure().nextInt(256)));
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(key), _tagBits, nonce, Uint8List(0)));
    final sealed = cipher.process(Uint8List.fromList(utf8.encode(plain)));
    return '$prefix$scope:${base64Encode(Uint8List.fromList(nonce + sealed))}';
  }

  static String decrypt(String envelope, Uint8List key) {
    final m = _envelope.firstMatch(envelope);
    if (m == null) {
      throw ContentCipherException('malformed envelope');
    }
    final raw = base64Decode(m.group(3)!);
    if (raw.length < _nonceBytes + _tagBits ~/ 8) {
      throw ContentCipherException('truncated payload');
    }
    final nonce = Uint8List.sublistView(raw, 0, _nonceBytes);
    final body = Uint8List.sublistView(raw, _nonceBytes);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(false, AEADParameters(KeyParameter(key), _tagBits, nonce, Uint8List(0)));
    try {
      return utf8.decode(cipher.process(body));
    } catch (_) {
      throw ContentCipherException('key mismatch or corrupted payload');
    }
  }

  static Uint8List encryptBytes(Uint8List plain, Uint8List key) {
    final nonce = Uint8List.fromList(
        List.generate(_nonceBytes, (_) => Random.secure().nextInt(256)));
    final cipher = GCMBlockCipher(AESEngine())
      ..init(true, AEADParameters(KeyParameter(key), _tagBits, nonce, Uint8List(0)));
    return Uint8List.fromList(nonce + cipher.process(plain));
  }

  static Uint8List decryptBytes(Uint8List sealed, Uint8List key) {
    if (sealed.length < _nonceBytes + _tagBits ~/ 8) {
      throw ContentCipherException('truncated payload');
    }
    final nonce = Uint8List.sublistView(sealed, 0, _nonceBytes);
    final body = Uint8List.sublistView(sealed, _nonceBytes);
    final cipher = GCMBlockCipher(AESEngine())
      ..init(false, AEADParameters(KeyParameter(key), _tagBits, nonce, Uint8List(0)));
    try {
      return cipher.process(body);
    } catch (_) {
      throw ContentCipherException('key mismatch or corrupted payload');
    }
  }
}
