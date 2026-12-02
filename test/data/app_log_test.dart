import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_log_io.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('onenote_log_');
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
  });

  test('writes lines and rotates at the size cap keeping one old file',
      () async {
    final log = AppLog.forTest(dir);
    await log.prepare();
    addTearDown(log.dispose);
    AppLog.instance = log;
    AppLog.write('first line');
    final big = 'x' * (AppLog.maxBytes ~/ 2);
    AppLog.write(big);
    AppLog.write(big);
    AppLog.write('after rotate');
    expect(File('${dir.path}/app.log.1').existsSync(), isTrue);
    final current = File('${dir.path}/app.log').readAsStringSync();
    expect(current, contains('after rotate'));
    expect(current.length, lessThan(AppLog.maxBytes));
    expect(File('${dir.path}/app.log.1').readAsStringSync(),
        contains('first line'));
  });

  test('export concatenates previous then current', () async {
    final log = AppLog.forTest(dir);
    await log.prepare();
    addTearDown(log.dispose);
    AppLog.instance = log;
    AppLog.write('older');
    final big = 'x' * AppLog.maxBytes;
    AppLog.write(big);
    AppLog.write('newer');
    final target = '${dir.path}/export.log';
    final file = await log.exportTo(target);
    expect(file, isNotNull);
    final text = file!.readAsStringSync();
    expect(text.indexOf('older'), lessThan(text.indexOf('newer')));
  });

  test('export without any log returns null', () async {
    final log = AppLog.forTest(dir);
    await log.prepare();
    addTearDown(log.dispose);
    AppLog.instance = log;
    expect(await log.exportTo('${dir.path}/empty.log'), isNull);
  });
}