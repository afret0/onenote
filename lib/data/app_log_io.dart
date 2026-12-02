import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

class AppLog {
  AppLog._(this._dir);

  @visibleForTesting
  AppLog.forTest(Directory dir) : _dir = dir;

  static const maxBytes = 1024 * 1024;
  static AppLog? instance;

  final Directory _dir;
  RandomAccessFile? _sink;
  int _size = 0;

  File get _current => File('${_dir.path}/app.log');
  File get _previous => File('${_dir.path}/app.log.1');

  static Future<AppLog?> open() async {
    final support = await getApplicationSupportDirectory();
    final log = AppLog._(Directory('${support.path}/logs'));
    await log.prepare();
    instance = log;
    return log;
  }

  Future<void> prepare() async {
    await _dir.create(recursive: true);
    _size = _current.existsSync() ? _current.lengthSync() : 0;
    _sink = _current.openSync(mode: FileMode.append);
  }

  static void write(String message) {
    instance?._write(message);
  }

  void _write(String message) {
    final sink = _sink;
    if (sink == null) {
      return;
    }
    final bytes =
        utf8.encode('[${DateTime.now().toIso8601String()}] $message\n');
    if (_size + bytes.length > maxBytes) {
      _rotate();
    }
    _sink!.writeFromSync(bytes);
    _size += bytes.length;
  }

  void _rotate() {
    _sink?.closeSync();
    if (_previous.existsSync()) {
      _previous.deleteSync();
    }
    if (_current.existsSync()) {
      _current.renameSync(_previous.path);
    }
    _sink = _current.openSync(mode: FileMode.append);
    _size = 0;
  }

  Future<File?> exportTo(String targetPath) async {
    _sink?.flushSync();
    final parts = <int>[];
    if (_previous.existsSync()) {
      parts.addAll(_previous.readAsBytesSync());
    }
    if (_current.existsSync()) {
      parts.addAll(_current.readAsBytesSync());
    }
    if (parts.isEmpty) {
      return null;
    }
    final target = File(targetPath);
    await target.writeAsBytes(parts);
    return target;
  }

  void dispose() {
    _sink?.closeSync();
    _sink = null;
    if (instance == this) {
      instance = null;
    }
  }
}