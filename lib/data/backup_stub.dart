import 'dart:io';

class BackupStore {
  BackupStore._();

  static const keepCount = 5;

  static Future<BackupStore?> open({DateTime Function()? clock}) async => null;

  String get directoryPath => '';

  List<File> existing() => [];

  Future<File?> runDaily() async => null;

  Future<File?> create() async => null;
}