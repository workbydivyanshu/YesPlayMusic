import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/atomic_file.dart';
import 'package:yesplaymusic/system.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('ypm_atomic_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('sync write replaces file and leaves no temp file', () {
    final path = p.join(tmp.path, 'store.json');
    atomicWriteStringSync(path, '{"a":1}');
    expect(File(path).readAsStringSync(), '{"a":1}');
    atomicWriteStringSync(path, '{"a":2}');
    expect(File(path).readAsStringSync(), '{"a":2}');
    expect(
      tmp.listSync().where((e) => p.basename(e.path).contains('.tmp')),
      isEmpty,
    );
  });

  test('async writes are serialized per path and last write wins', () async {
    final path = p.join(tmp.path, 'nested', 'store.json');
    await Future.wait([
      for (var i = 0; i < 20; i++) atomicWriteString(path, '{"n":$i}'),
    ]);
    expect(File(path).readAsStringSync(), '{"n":19}');
    expect(
      Directory(
        p.dirname(path),
      ).listSync().where((e) => p.basename(e.path).contains('.tmp')),
      isEmpty,
    );
  });

  test('restrictFilePermissions sets 0600 on posix', () {
    if (Platform.isWindows) return;
    final path = p.join(tmp.path, 'secret.json');
    File(path).writeAsStringSync('{}');
    restrictFilePermissions(path);
    expect(File(path).statSync().mode & 0x1FF, 0x180);
  });
}
