import 'dart:io';

class AppLog {
  AppLog._();

  static const maxBytes = 1024 * 1024;
  static AppLog? instance;

  static Future<AppLog?> open() async => null;

  static void write(String message) {}

  Future<File?> exportTo(String targetPath) async => null;

  void dispose() {}
}