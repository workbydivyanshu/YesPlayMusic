// 本地数据文件的原子写入：先写临时文件、fsync，再改名覆盖目标文件。
// 多个异步保存共用这里时按路径串行，避免后一次写入覆盖前一次的临时文件
// 或旧快照盖掉新快照。

import 'dart:async';
import 'dart:io';

int _seq = 0;

/// 每个路径上排队的保存操作。
final Map<String, Future<void>> _queues = {};

/// 同步原子写（prefs.json 等同步调用方）。
void atomicWriteStringSync(String path, String contents) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  final tmp = File('$path.tmp.${_seq++}');
  try {
    tmp.writeAsStringSync(contents, flush: true);
    tmp.renameSync(path);
  } catch (_) {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    rethrow;
  }
}

/// 同步原子写字节。
void atomicWriteBytesSync(String path, List<int> bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  final tmp = File('$path.tmp.${_seq++}');
  try {
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(path);
  } catch (_) {
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    rethrow;
  }
}

/// 异步原子写；同一路径的调用按顺序执行。
Future<void> atomicWriteString(String path, String contents) {
  final previous = _queues[path] ?? Future<void>.value();
  Future<void> write() async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmp = File('$path.tmp.${_seq++}');
    try {
      await tmp.writeAsString(contents, flush: true);
      await tmp.rename(path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  final next = previous.then(
    (_) => write(),
    onError: (Object _) => write(),
  );
  _queues[path] = next;
  return next.whenComplete(() {
    if (identical(_queues[path], next)) _queues.remove(path);
  });
}
