// 喜欢歌曲的本地持久化：<数据目录>/liked.json
//
// 结构：{"version":1,"keys":["<trackKey>", ...]}。文件损坏时重命名为
// liked.json.corrupt-<时间戳> 并从空集合开始。

import 'dart:convert';
import 'dart:io';

import 'atomic_file.dart';

class LikedStore {
  LikedStore(this.path);

  final String path;

  static const schemaVersion = 1;

  Set<String> load() {
    final f = File(path);
    if (!f.existsSync()) return <String>{};
    try {
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map || j['version'] != schemaVersion || j['keys'] is! List) {
        throw const FormatException('invalid liked.json');
      }
      return {
        for (final k in j['keys'] as List)
          if (k is String && k.isNotEmpty) k,
      };
    } catch (_) {
      try {
        f.renameSync('$path.corrupt-${DateTime.now().millisecondsSinceEpoch}');
      } catch (_) {}
      return <String>{};
    }
  }

  void save(Iterable<String> keys) {
    atomicWriteStringSync(
      path,
      jsonEncode({'version': schemaVersion, 'keys': keys.toList()}),
    );
  }
}
