// SWR 缓存：先给缓存里的内容（旧的也给），旧了就在后台取新的，取到再换上。
//
// 存的是插件返回的原始 JSON：插件给的就是 JSON，模型都有 fromJson，不用给
// 每个模型写 toJson。转好的模型记在内存里，同一份数据只转一次。
//
// 磁盘上一个 key 一个文件：<dir>/<命名空间>/<key 的哈希>.json，内容是
// {v, key, at, data}。命名空间是 key 第一个 / 之前的部分（「源@账号」），
// 换账号就是换目录，旧账号的缓存留着。写盘先写临时文件再改名；总大小超过
// 上限时删最久没用过的（读到时会更新文件时间）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// 一种数据的新鲜度。
class CachePolicy {
  const CachePolicy({
    required this.fresh,
    required this.maxAge,
    this.persist = true,
  });

  /// 取到后这么久之内直接用，不重取。
  final Duration fresh;

  /// 超过这么久的当作没有（不显示，等新的）。
  final Duration maxAge;

  /// 存不存盘。
  final bool persist;
}

const _largeJsonBytes = 64 << 10;

int _estimateJsonSize(Object? data) {
  if (data is String) return data.length;
  if (data is List) return data.length * 160;
  if (data is Map) {
    var size = data.length * 80;
    var count = 0;
    for (final value in data.values) {
      if (++count > 64) break;
      if (value is String) {
        size += value.length;
      } else if (value is List) {
        size += value.length * 160;
      } else if (value is Map) {
        size += value.length * 80;
      }
    }
    return size;
  }
  return 64;
}

Future<Object?> _decodeJson(String text) {
  if (text.length < _largeJsonBytes) {
    return Future.sync(() => jsonDecode(text));
  }
  return Isolate.run(() => jsonDecode(text));
}

/// 缓存里的一条。
class CacheEntry {
  CacheEntry(this.data, this.at, {int? sizeHint})
    : sizeHint = sizeHint ?? _estimateJsonSize(data);

  /// 插件返回的原始 JSON。
  final Object? data;

  /// 取到的时间。
  final DateTime at;

  /// Approximate serialized size, used to decide whether decoding is worth moving off the UI isolate.
  final int sizeHint;

  Object? _value;
  Object? _decoder;
  Future<Object?>? _decoding;
  Object? _decodingDecoder;
  int _decodeGeneration = 0;

  /// 用 [decode] 转成模型；同一个 decode 只转一次。
  T value<T>(T Function(Object? raw) decode) {
    if (!identical(_decoder, decode)) {
      _decodeGeneration++;
      _decoding = null;
      _decodingDecoder = null;
      _value = decode(data);
      _decoder = decode;
    }
    return _value as T;
  }

  /// Like [value], but large object graphs are decoded in a worker isolate.
  Future<T> valueAsync<T>(T Function(Object? raw) decode) {
    if (identical(_decoder, decode)) return Future.value(_value as T);
    final pending = _decoding;
    if (pending != null && identical(_decodingDecoder, decode)) {
      return pending.then((value) => value as T);
    }
    final generation = ++_decodeGeneration;
    Future<T> run() {
      if (sizeHint < _largeJsonBytes) {
        return Future.microtask(() => decode(data));
      }
      final raw = data;
      return Isolate.run(() => decode(raw)).catchError((Object e) {
        if (e is ArgumentError || e is RemoteError) return decode(data);
        throw e;
      });
    }

    final decoded = run();
    _decoding = decoded;
    _decodingDecoder = decode;
    decoded
        .then((value) {
          if (generation == _decodeGeneration) {
            _value = value;
            _decoder = decode;
          }
        }, onError: (_) {})
        .whenComplete(() {
          if (identical(_decoding, decoded)) {
            _decoding = null;
            _decodingDecoder = null;
          }
        });
    return decoded;
  }
}

class _Hydration {
  _Hydration(this.dirEpoch);

  final int dirEpoch;
  late final Future<void> future;
  Object? Function(Object? raw)? decode;
  bool active = true;
  bool revalidateQueued = false;
}

class _Invalidation {
  _Invalidation(this.test);

  final bool Function(String key) test;
}

class SwrStore {
  SwrStore({
    required this.dir,
    this.maxBytes = 200 << 20,
    this.version = 1,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  String dir;
  int maxBytes;

  /// Changes the cache directory and resets the cached size tally.
  void setDir(String newDir) {
    if (dir == newDir) return;
    _dirEpoch++;
    _retireHydrations();
    _diskMisses.clear();
    dir = newDir;
    _bytes = null;
  }

  /// 缓存格式版本：改了存盘格式就加一，旧文件作废。
  final int version;
  final DateTime Function() _now;

  final Map<String, CacheEntry> _mem = {};
  final Map<String, Future<Object?>> _inflight = {};
  final Map<String, _Hydration> _hydrating = {};
  final Set<String> _diskMisses = {};
  final List<_Invalidation> _invalidations = [];
  int _dirEpoch = 0;
  int _clearing = 0;

  void _retireHydrations([bool Function(String key)? test]) {
    for (final entry in _hydrating.entries.toList()) {
      if (test != null && !test(entry.key)) continue;
      entry.value.active = false;
      _hydrating.remove(entry.key);
    }
  }

  /// 某个 key 变了（取到新的、改了、删了）。
  final _changes = StreamController<String>.broadcast(sync: true);
  Stream<String> get changes => _changes.stream;

  /// 后台重取失败的 key：下次什么时候再试、已经连续失败几次。
  final Map<String, (DateTime, int)> _backoff = {};

  // ── 读 ──

  CacheEntry? _memoryHit(String key, CachePolicy policy) {
    final e = _mem[key];
    if (e == null || _now().difference(e.at) > policy.maxAge) return null;
    return e;
  }

  /// What's in memory now; a persistent disk miss is hydrated in the background and reported through [changes].
  CacheEntry? peek(
    String key,
    CachePolicy policy, {
    Object? Function(Object? raw)? decode,
  }) {
    final e = _memoryHit(key, policy);
    if (e != null) return e;
    if (!_mem.containsKey(key) && policy.persist) {
      _hydrate(key, policy, decode: decode);
    }
    return null;
  }

  /// Reads memory first, then waits for a persistent disk entry if there is one.
  Future<CacheEntry?> read(
    String key,
    CachePolicy policy, {
    Object? Function(Object? raw)? decode,
  }) async {
    final e = _memoryHit(key, policy);
    if (e != null || !policy.persist || _mem.containsKey(key)) return e;
    final hydration = _hydrate(key, policy, decode: decode);
    if (hydration == null) return null;
    await hydration.future;
    return _memoryHit(key, policy);
  }

  bool _invalidationActiveFor(String key) =>
      _clearing > 0 || _invalidations.any((x) => x.test(key));

  _Hydration? _hydrate(
    String key,
    CachePolicy policy, {
    Object? Function(Object? raw)? decode,
  }) {
    if (!policy.persist || _mem.containsKey(key) || _diskMisses.contains(key)) {
      return null;
    }
    final going = _hydrating[key];
    if (going != null) {
      going.decode ??= decode;
      return going;
    }
    if (_invalidationActiveFor(key)) return null;

    final h = _Hydration(_dirEpoch)..decode = decode;
    bool current() =>
        h.active && h.dirEpoch == _dirEpoch && identical(_hydrating[key], h);
    _hydrating[key] = h;
    h.future =
        () async {
          final e = await _readDiskAsync(key);
          if (!current()) return;
          if (e == null || _now().difference(e.at) > policy.maxAge) {
            _diskMisses.add(key);
            return;
          }
          if (_mem.containsKey(key)) return;
          final prepare = h.decode;
          if (prepare != null) {
            try {
              await e.valueAsync(prepare);
            } catch (_) {}
          }
          if (!current() || _mem.containsKey(key)) return;
          _diskMisses.remove(key);
          _mem[key] = e;
          _changes.add(key);
        }().whenComplete(() {
          if (identical(_hydrating[key], h)) _hydrating.remove(key);
        });
    return h;
  }

  /// [key] 不在新鲜期内（没有，或者过了 fresh）。
  bool isStale(
    String key,
    CachePolicy policy, {
    Object? Function(Object? raw)? decode,
  }) {
    final e = peek(key, policy, decode: decode);
    return e == null || _now().difference(e.at) >= policy.fresh;
  }

  // ── 取 ──

  /// 取新的：同一个 key 正在取就等那一个。取到存进缓存（要存盘就写盘）。
  Future<Object?> fetch(
    String key,
    CachePolicy policy,
    Future<Object?> Function() load,
  ) {
    final going = _inflight[key];
    if (going != null) return going;
    late final Future<Object?> f;
    // 还是这个 key 登记着的请求：中途被 invalidate / clear 掉的，结果不要
    bool current() => identical(_inflight[key], f);
    f = () async {
      await null; // 先登记再开始
      try {
        final data = await load();
        if (current()) {
          _backoff.remove(key);
          _put(key, data, policy);
        }
        return data;
      } catch (_) {
        if (current()) {
          final n = (_backoff[key]?.$2 ?? 0) + 1;
          final wait = Duration(seconds: 5 << (n - 1).clamp(0, 6));
          _backoff[key] = (
            _now().add(wait > _maxBackoff ? _maxBackoff : wait),
            n,
          );
        }
        rethrow;
      } finally {
        if (current()) _inflight.remove(key);
      }
    }();
    _inflight[key] = f;
    return f;
  }

  static const _maxBackoff = Duration(minutes: 5);

  void _prepareDecodedWhen(
    String key,
    Future<Object?> fetched,
    Object? Function(Object? raw)? decode,
  ) {
    if (decode == null) return;
    unawaited(() async {
      try {
        final raw = await fetched;
        final e = _mem[key];
        if (e != null && identical(e.data, raw)) await e.valueAsync(decode);
      } catch (_) {}
    }());
  }

  void _revalidateAfterHydration(
    _Hydration h,
    String key,
    CachePolicy policy,
    Future<Object?> Function() load,
    Object? Function(Object? raw)? decode,
  ) {
    if (h.revalidateQueued) return;
    h.revalidateQueued = true;
    h.future.then((_) {
      if (!h.active || h.dirEpoch != _dirEpoch) return;
      revalidate(key, policy, load, decode: decode);
    }).ignore();
  }

  /// 旧了就在后台重取（出错不抛：旧的照样能用）。返回是否在加载或已发请求。
  /// 刚失败过的 key 等一会儿再试，间隔越来越长，最长 5 分钟。
  bool revalidate(
    String key,
    CachePolicy policy,
    Future<Object?> Function() load, {
    Object? Function(Object? raw)? decode,
  }) {
    final going = _inflight[key];
    if (going != null) {
      _prepareDecodedWhen(key, going, decode);
      return true;
    }
    final stale = isStale(key, policy, decode: decode);
    final hydrating = _hydrating[key];
    if (hydrating != null) {
      hydrating.decode ??= decode;
      _revalidateAfterHydration(hydrating, key, policy, load, decode);
      return true;
    }
    if (!stale) return false;
    final b = _backoff[key];
    if (b != null && _now().isBefore(b.$1)) return false;
    final fetched = fetch(key, policy, load);
    fetched.ignore();
    _prepareDecodedWhen(key, fetched, decode);
    return true;
  }

  // ── 写 ──

  void _put(String key, Object? data, CachePolicy policy) {
    _diskMisses.remove(key);
    _mem[key] = CacheEntry(data, _now());
    if (policy.persist) _writeDisk(key, _mem[key]!);
    _changes.add(key);
  }

  /// 直接存一份（自己拼好的数据，比如分页取完的整个列表）。
  void put(String key, CachePolicy policy, Object? data) {
    _inflight.remove(key);
    _backoff.remove(key);
    _put(key, data, policy);
  }

  /// Stops registering the fetch in progress for [key]. The request still finishes
  /// for its caller, but its result is discarded instead of overwriting newer
  /// optimistic cached content.
  void discardInflight(String key) {
    _inflight.remove(key);
  }

  /// 直接改缓存里的内容（乐观更新）。[update] 拿到旧的原始 JSON，返回新的；
  /// 没有这条时不改，但同样会让修改前发起的拉取失效，避免旧结果写回来。
  /// 时间不变：该重取还是会重取。返回改之前的，出错时用 [restore] 放回去。
  Object? mutate(
    String key,
    CachePolicy policy,
    Object? Function(Object? raw) update,
  ) {
    discardInflight(key);
    final old = peek(key, policy);
    if (old == null) return null;
    final e = CacheEntry(update(old.data), old.at);
    _diskMisses.remove(key);
    _mem[key] = e;
    if (policy.persist) _writeDisk(key, e);
    _changes.add(key);
    return old.data;
  }

  /// 把 [mutate] 之前的内容放回去。
  void restore(String key, CachePolicy policy, Object? raw) =>
      mutate(key, policy, (_) => raw);

  _Invalidation _beginInvalidation(bool Function(String key) test) {
    final invalidation = _Invalidation(test);
    _invalidations.add(invalidation);
    _retireHydrations(test);
    _diskMisses.removeWhere(test);
    return invalidation;
  }

  void _endInvalidation(_Invalidation invalidation) {
    _invalidations.remove(invalidation);
  }

  /// 删掉 [prefix] 开头的所有 key（内存和磁盘），正在取的也不要了。
  void invalidate(String prefix) {
    bool test(String key) => key.startsWith(prefix);
    final invalidation = _beginInvalidation(test);
    _inflight.removeWhere((k, _) => k.startsWith(prefix));
    _backoff.removeWhere((k, _) => k.startsWith(prefix));
    final gone = _mem.keys.where((k) => k.startsWith(prefix)).toList();
    for (final k in gone) {
      _mem.remove(k);
      _deleteDisk(k);
    }
    // 磁盘上内存里没读过的：整个命名空间都删时删目录；否则逐个看 key
    unawaited(
      _deletePrefixOnDisk(prefix)
          .whenComplete(() => _endInvalidation(invalidation)),
    );
    for (final k in gone) {
      _changes.add(k);
    }
  }

  /// Deletes every key accepted by [test] (memory and disk), and drops matching fetches in progress too.
  void invalidateWhere(bool Function(String key) test) {
    final at = _now();
    final invalidation = _beginInvalidation(test);
    _inflight.removeWhere((k, _) => test(k));
    _backoff.removeWhere((k, _) => test(k));
    final gone = _mem.keys.where(test).toList();
    for (final k in gone) {
      _mem.remove(k);
      _deleteDisk(k);
    }
    unawaited(
      _deleteMatchingOnDisk(
        test,
        at,
      ).whenComplete(() => _endInvalidation(invalidation)),
    );
    for (final k in gone) {
      _changes.add(k);
    }
  }

  Future<void> _deleteMatchingOnDisk(
    bool Function(String key) test,
    DateTime at,
  ) async {
    try {
      await _settleWrites();
      final root = Directory(dir);
      if (await root.exists()) {
        await for (final f in root.list(recursive: true)) {
          if (f is! File || !f.path.endsWith('.json')) continue;
          try {
            final j = await _decodeJson(await f.readAsString());
            if (j is Map && test('${j['key']}')) await f.delete();
          } catch (_) {}
        }
      }
      final resurrected = _mem.keys
          .where((k) => test(k) && _mem[k]!.at.isBefore(at))
          .toList();
      for (final k in resurrected) {
        _mem.remove(k);
        _changes.add(k);
      }
      _bytes = null;
    } catch (e) {
      debugPrint('swr invalidate: $e');
    }
  }

  /// 清空全部。
  Future<void> clear() async {
    _clearing++;
    _retireHydrations();
    _diskMisses.clear();
    final keys = _mem.keys.toList();
    try {
      _inflight.clear();
      _backoff.clear();
      _mem.clear();
      // 等已经排队的写盘完成再删，否则写完会把旧数据带回来。
      await _settleWrites();
      try {
        final d = Directory(dir);
        if (await d.exists()) await d.delete(recursive: true);
      } on FileSystemException catch (e) {
        debugPrint('swr clear: $e');
      }
      _bytes = 0;
    } finally {
      _clearing--;
    }
    for (final k in keys) {
      _changes.add(k);
    }
  }

  // ── 磁盘 ──

  static String _ns(String key) {
    final i = key.indexOf('/');
    final ns = i < 0 ? '_' : key.substring(0, i);
    return ns.replaceAll(RegExp(r'[^\w@.\-]'), '_');
  }

  String _path(String key) => p.join(
    dir,
    _ns(key),
    '${sha1.convert(utf8.encode(key)).toString().substring(0, 24)}.json',
  );

  Future<CacheEntry?> _readDiskAsync(String key) async {
    final f = File(_path(key));
    try {
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      final j = await _decodeJson(text);
      if (j is! Map || j['v'] != version || j['key'] != key) return null;
      f.setLastModified(_now()).ignore();
      return CacheEntry(
        j['data'],
        DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
        sizeHint: text.length,
      );
    } catch (_) {
      return null;
    }
  }

  /// 正在写的：同一个文件后写的等先写的写完，免得旧的覆盖新的。
  final Map<String, Future<void>> _writing = {};
  int? _bytes;
  bool _trimming = false;

  void _writeDisk(String key, CacheEntry e) {
    final path = _path(key);
    final text = jsonEncode({
      'v': version,
      'key': key,
      'at': e.at.millisecondsSinceEpoch,
      'data': e.data,
    });
    final prev = _writing[path] ?? Future.value();
    final w = prev.then((_) async {
      try {
        final f = File(path);
        await f.parent.create(recursive: true);
        final old = await f.exists() ? await f.length() : 0;
        final tmp = File('$path.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(path);
        if (_bytes != null) _bytes = _bytes! - old + utf8.encode(text).length;
      } on FileSystemException catch (err) {
        debugPrint('swr write: $err');
      }
    });
    _writing[path] = w;
    w.whenComplete(() {
      if (identical(_writing[path], w)) _writing.remove(path);
      _trimSoon();
    });
  }

  /// 删除排在这个文件正在进行的写入之后，不然写完会把旧数据带回来。
  void _deleteDisk(String key) {
    final path = _path(key);
    final prev = _writing[path] ?? Future.value();
    prev.then((_) => File(path).delete()).then((_) {}, onError: (_) {});
  }

  /// 等现在排队的写盘都完成（出错也算完成）。
  Future<void> _settleWrites() async {
    final pending = _writing.values.toList();
    if (pending.isEmpty) return;
    await Future.wait(pending.map((w) => w.catchError((Object _) {})));
  }

  /// [prefix] is "source@" (all accounts), "source@account/" (a whole namespace) or a finer
  /// prefix. The first two delete the directory; the last has to open files to check the key.
  Future<void> _deletePrefixOnDisk(String prefix) async {
    try {
      await _settleWrites();
      final root = Directory(dir);
      if (!await root.exists()) return;
      final slash = prefix.indexOf('/');
      if (slash < 0) {
        final head = _ns('$prefix/');
        await for (final d in root.list()) {
          if (d is Directory && p.basename(d.path).startsWith(head)) {
            await d.delete(recursive: true);
          }
        }
        return;
      }
      final d = Directory(p.join(dir, _ns(prefix)));
      if (!await d.exists()) return;
      if (slash == prefix.length - 1) {
        await d.delete(recursive: true);
        return;
      }
      await for (final f in d.list()) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        try {
          final j = await _decodeJson(await f.readAsString());
          if (j is Map && '${j['key']}'.startsWith(prefix)) await f.delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('swr invalidate: $e');
    }
  }

  /// 已经占用的字节数（扫一遍目录）。
  Future<int> size() async {
    var n = 0;
    final d = Directory(dir);
    if (!await d.exists()) return 0;
    try {
      await for (final f in d.list(recursive: true)) {
        if (f is File) {
          try {
            n += await f.length();
          } on FileSystemException {
            // 刚被删了
          }
        }
      }
    } on FileSystemException {
      // Directory removed while scanning
    }
    return _bytes = n;
  }

  Timer? _trimTimer;
  void _trimSoon() {
    _trimTimer?.cancel();
    _trimTimer = Timer(const Duration(seconds: 2), () => trim().ignore());
  }

  /// 超过上限时删最久没用过的，删到上限的九成。
  Future<void> trim() async {
    if (_trimming || maxBytes <= 0) return;
    _trimming = true;
    try {
      final total = _bytes ?? await size();
      if (total <= maxBytes) return;
      // 记账只增不减（删文件时不扣），所以超了要按实际占用再判断一次，
      // 否则会多删还在上限内的缓存。
      final files = <(File, DateTime, int)>[];
      var n = 0;
      await for (final f in Directory(dir).list(recursive: true)) {
        if (f is File) {
          final st = await f.stat();
          files.add((f, st.modified, st.size));
          n += st.size;
        }
      }
      _bytes = n;
      if (n <= maxBytes) return;
      files.sort((a, b) => a.$2.compareTo(b.$2));
      for (final (f, _, sz) in files) {
        if (n <= maxBytes * 0.9) break;
        try {
          await f.delete();
          n -= sz;
        } on FileSystemException {
          // 正在写，下次再说
        }
      }
      _bytes = n;
    } catch (e) {
      debugPrint('swr trim: $e');
    } finally {
      _trimming = false;
    }
  }

  /// Lists cached disk files for cross-cache LRU eviction.
  Future<List<({DateTime modified, int bytes, Future<void> Function() delete})>>
  evictableEntries() async {
    final root = Directory(dir);
    if (!await root.exists()) return const [];
    final items =
        <({DateTime modified, int bytes, Future<void> Function() delete})>[];
    await for (final f in root.list(recursive: true)) {
      if (f is! File || f.path.endsWith('.tmp')) continue;
      try {
        final st = await f.stat();
        items.add((
          modified: st.modified,
          bytes: st.size,
          delete: () async {
            try {
              if (await f.exists()) await f.delete();
            } on FileSystemException {
              // 正在写，下次再说
            }
            _bytes = null;
          },
        ));
      } catch (_) {}
    }
    return items;
  }

  /// 测试用：等所有写盘完成。
  @visibleForTesting
  Future<void> flush() async {
    while (_writing.isNotEmpty) {
      await Future.wait(_writing.values.toList());
    }
  }

  /// For tests: waits for background disk hydration to finish.
  @visibleForTesting
  Future<void> flushHydration() async {
    while (_hydrating.isNotEmpty) {
      await Future.wait(_hydrating.values.map((h) => h.future));
    }
  }

  /// 测试用：只清内存，模拟重启。
  @visibleForTesting
  void dropMemory() {
    _mem.clear();
    _diskMisses.clear();
    _retireHydrations();
  }

  void dispose() {
    _trimTimer?.cancel();
    _changes.close();
  }
}
