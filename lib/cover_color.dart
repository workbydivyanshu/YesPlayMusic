import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'cache/image_cache.dart';

/// 从封面提取出来的一组颜色。
///
/// - [dominant]：封面里最有代表性的颜色（原色，未调整）。
/// - [deep]：压暗后的版本，用作大面积背景（正在播放、Coverflow、专辑页顶部、歌单详情面板），
///   保证白字可读，明度和设计稿里 Moon River 的酒红 #7B1D2E 接近。
/// - [card]：卡片底色，保留封面本身的明暗倾向（浅色封面得到浅色卡片）。
/// - [onCard]：卡片上的文字颜色，按 [card] 的亮度在白/黑之间选。
@immutable
class CoverPalette {
  const CoverPalette({
    required this.dominant,
    required this.deep,
    required this.card,
    required this.onCard,
  });

  final Color dominant, deep, card, onCard;

  /// 卡片底色是否偏浅（需要深色文字）。
  bool get darkText => onCard != const Color(0xFFFFFFFF);

  /// 提取完成前或封面不可用时的中性深灰兜底色。
  static const fallback = CoverPalette(
    dominant: Color(0xFF242428),
    deep: Color(0xFF1C1C20),
    card: Color(0xFF242428),
    onCard: Color(0xFFFFFFFF),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CoverPalette &&
          dominant == other.dominant &&
          deep == other.deep &&
          card == other.card &&
          onCard == other.onCard;

  @override
  int get hashCode => Object.hash(dominant, deep, card, onCard);

  /// 纯函数：从 RGBA 像素里算出调色板。单独拿出来方便测试。
  factory CoverPalette.fromPixels(Uint8List rgba) {
    final dominant = _dominant(rgba);
    return CoverPalette.fromColor(dominant);
  }

  factory CoverPalette.fromColor(Color c) {
    final hsl = HSLColor.fromColor(c);
    // 几乎没有颜色的封面（黑白照片等）保持中性，不硬造色相
    final chromatic = hsl.saturation > 0.12;
    final s = chromatic ? math.min(hsl.saturation, 0.72) : 0.0;
    final deep = HSLColor.fromAHSL(
      1,
      hsl.hue,
      s,
      chromatic ? 0.3 : 0.2,
    ).toColor();
    final card = HSLColor.fromAHSL(
      1,
      hsl.hue,
      s,
      hsl.lightness.clamp(0.3, 0.82),
    ).toColor();
    final onCard = card.computeLuminance() > 0.42
        ? const Color(0xFF0B0B0D)
        : const Color(0xFFFFFFFF);
    return CoverPalette(dominant: c, deep: deep, card: card, onCard: onCard);
  }
}

/// 主色算法：
/// 1. 每通道量化到 4 bit（4096 个桶），统计数量和颜色总和；
/// 2. 每个桶打分 = 数量 × (0.01 + 彩度²)，太暗、太亮的桶降权，鲜艳且面积大的颜色胜出；
/// 3. 以胜出桶的色相为中心，把 ±18° 内足够鲜艳的像素再平均一次，结果更稳定；
/// 4. 彩色像素太少（<4%）时认为是黑白封面，返回整体平均色。
Color _dominant(Uint8List rgba) {
  final count = Int32List(4096);
  final sumR = Int32List(4096), sumG = Int32List(4096), sumB = Int32List(4096);
  var total = 0, ar = 0, ag = 0, ab = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 128) continue;
    final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
    final k = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4);
    count[k]++;
    sumR[k] += r;
    sumG[k] += g;
    sumB[k] += b;
    total++;
    ar += r;
    ag += g;
    ab += b;
  }
  if (total == 0) return CoverPalette.fallback.dominant;
  final average = Color.fromARGB(255, ar ~/ total, ag ~/ total, ab ~/ total);

  var best = -1;
  var bestScore = 0.0;
  var chromaticPixels = 0;
  for (var k = 0; k < 4096; k++) {
    final n = count[k];
    if (n == 0) continue;
    final r = sumR[k] / n / 255, g = sumG[k] / n / 255, b = sumB[k] / n / 255;
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b));
    final chroma = mx - mn;
    final l = (mx + mn) / 2;
    if (chroma > 0.16) chromaticPixels += n;
    // 彩度平方：小面积但鲜艳的颜色（比如红外套）能压过大片灰褐背景
    var w = 0.01 + chroma * chroma;
    if (l < 0.12 || l > 0.92) w *= 0.15;
    final score = n * w;
    if (score > bestScore) {
      bestScore = score;
      best = k;
    }
  }
  if (best < 0 || chromaticPixels < total * 0.04) return average;

  final seed = HSLColor.fromColor(
    Color.fromARGB(
      255,
      sumR[best] ~/ count[best],
      sumG[best] ~/ count[best],
      sumB[best] ~/ count[best],
    ),
  );
  var n = 0, r = 0, g = 0, b = 0;
  for (var k = 0; k < 4096; k++) {
    final c = count[k];
    if (c == 0) continue;
    final col = Color.fromARGB(255, sumR[k] ~/ c, sumG[k] ~/ c, sumB[k] ~/ c);
    final h = HSLColor.fromColor(col);
    if (h.saturation < 0.2 || h.lightness < 0.12 || h.lightness > 0.92) {
      continue;
    }
    final dh = (h.hue - seed.hue).abs();
    if (math.min(dh, 360 - dh) > 18) continue;
    n += c;
    r += sumR[k];
    g += sumG[k];
    b += sumB[k];
  }
  if (n == 0) return seed.toColor();
  return Color.fromARGB(255, r ~/ n, g ~/ n, b ~/ n);
}

class _CoverColorRequest {
  _CoverColorRequest(this.coverId, this.foreground);

  final String coverId;
  final completer = Completer<CoverPalette>();
  bool foreground;
  bool queued = true;
}

/// 封面颜色缓存，可选轻量的磁盘持久化。
///
/// 启动时 [initDiskCache] 同步水合之前提取过的颜色，[preload] 再预热其余封面；
/// 没缓存的封面异步计算，算完通知监听者重建。
class CoverColors extends ChangeNotifier {
  CoverColors._();
  static final instance = CoverColors._();

  static const _schemaVersion = 1;
  static const _maxConcurrentExtractions = 6;
  static const _notifyBatchWindow = Duration(milliseconds: 100);
  static const defaultMaxEntries = 2000;
  static const defaultSaveDebounce = Duration(milliseconds: 500);

  final _cache = <String, CoverPalette>{};
  // 提取失败时缓存的 fallback 条目（插入有序，最旧在前），单独限量，
  // 避免坏封面/离线封面让内存里的 fallback 无限增长。
  final _fallbacks = <String>{};
  static const _maxFallbackEntries = 256;
  final _requests = <String, _CoverColorRequest>{};
  final _foregroundQueue = Queue<_CoverColorRequest>();
  final _preloadQueue = Queue<_CoverColorRequest>();
  var _runningExtractions = 0;
  // 插入有序 map（最旧在前，最近使用在后），用于 LRU 淘汰。
  final _diskEntries = <String, int>{};

  String? _diskPath;
  String? get diskPath => _diskPath;
  int _maxEntries = defaultMaxEntries;
  Duration _saveDebounce = defaultSaveDebounce;
  Timer? _saveTimer;
  Timer? _notifyTimer;
  Future<void> _writing = Future.value();

  /// 测试钩子：覆盖封面提取逻辑，避免触盘或联网。
  @visibleForTesting
  Future<CoverPalette?> Function(String coverId)? debugExtractor;

  /// 配置磁盘缓存文件路径并同步水合已缓存的颜色。
  /// 传 `null` 关闭磁盘持久化（例如在测试中）。
  void initDiskCache(
    String? filePath, {
    int maxEntries = defaultMaxEntries,
    Duration saveDebounce = defaultSaveDebounce,
  }) {
    _saveTimer?.cancel();
    _saveTimer = null;
    _diskPath = filePath;
    _maxEntries = math.max(1, maxEntries);
    _saveDebounce = saveDebounce;
    _diskEntries.clear();
    if (filePath == null) return;

    try {
      final file = File(filePath);
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map || decoded['v'] != _schemaVersion) return;
      final entries = decoded['entries'];
      if (entries is! Map) return;
      for (final entry in entries.entries) {
        final key = entry.key;
        final val = entry.value;
        if (key is String && key.isNotEmpty && val is int) {
          _diskEntries.remove(key);
          _diskEntries[key] = val;
          _cache[key] = CoverPalette.fromColor(Color(val));
        }
      }
      _trimDiskEntries();
    } catch (_) {
      // 缓存文件损坏或不可读时静默忽略。
      _diskEntries.clear();
    }
  }

  /// 同步取色；还没算出来时返回 null 并开始计算。
  CoverPalette? peek(String coverId) {
    if (coverId.isEmpty) return null;
    final hit = _cache[coverId];
    if (hit == null) {
      load(coverId);
      return null;
    }
    final argb = _diskEntries.remove(coverId);
    if (argb != null) _diskEntries[coverId] = argb;
    return hit;
  }

  Future<CoverPalette> load(String coverId) => _load(coverId, foreground: true);

  Future<CoverPalette> _load(String coverId, {required bool foreground}) {
    if (coverId.isEmpty) return SynchronousFuture(CoverPalette.fallback);
    final hit = _cache[coverId];
    if (hit != null) {
      final argb = _diskEntries.remove(coverId);
      if (argb != null) _diskEntries[coverId] = argb;
      return SynchronousFuture(hit);
    }
    final existing = _requests[coverId];
    if (existing != null) {
      if (foreground && existing.queued && !existing.foreground) {
        existing.foreground = true;
        _foregroundQueue.add(existing);
        _pumpQueue();
      }
      return existing.completer.future;
    }
    final request = _CoverColorRequest(coverId, foreground);
    _requests[coverId] = request;
    (foreground ? _foregroundQueue : _preloadQueue).add(request);
    _pumpQueue();
    return request.completer.future;
  }

  Future<void> preload(Iterable<String> coverIds) {
    final seen = <String>{};
    final futures = <Future<CoverPalette>>[];
    for (final coverId in coverIds) {
      if (seen.add(coverId)) {
        futures.add(_load(coverId, foreground: false));
      }
    }
    return Future.wait(futures);
  }

  /// 冲刷任何待写入的磁盘缓存，并等待正在进行的写入完成。
  Future<void> flush() async {
    if (_saveTimer != null) {
      _saveTimer!.cancel();
      _saveTimer = null;
      _enqueueWrite();
    }
    await _writing;
  }

  /// Bytes used by the on-disk cover color cache file.
  Future<int> size() async {
    final path = _diskPath;
    if (path == null) return 0;
    try {
      final f = File(path);
      if (!await f.exists()) return 0;
      return await f.length();
    } on FileSystemException {
      return 0;
    }
  }

  /// 同时清空内存与磁盘封面颜色缓存。
  Future<void> clear() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    _cache.clear();
    _fallbacks.clear();
    _diskEntries.clear();
    final path = _diskPath;
    if (path != null) {
      _writing = _writing.then((_) async {
        for (final target in [path, '$path.tmp']) {
          try {
            final f = File(target);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
      });
      await _writing;
    }
    _notifyNow();
  }

  /// 重置所有内存状态与测试钩子，不删除任何磁盘文件。
  @visibleForTesting
  void resetForTest() {
    _saveTimer?.cancel();
    _saveTimer = null;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _cache.clear();
    _fallbacks.clear();
    _requests.clear();
    _foregroundQueue.clear();
    _preloadQueue.clear();
    _diskEntries.clear();
    _diskPath = null;
    _maxEntries = defaultMaxEntries;
    _saveDebounce = defaultSaveDebounce;
    debugExtractor = null;
  }

  /// 在内存中种入一个调色板（若启用则安排磁盘持久化）。
  @visibleForTesting
  void debugPut(String coverId, CoverPalette palette) {
    _cache[coverId] = palette;
    _fallbacks.remove(coverId);
    _recordDiskEntry(coverId, palette.dominant.toARGB32());
    _notifyNow();
  }

  @visibleForTesting
  int get debugCacheSize => _cache.length;

  void _pumpQueue() {
    while (_runningExtractions < _maxConcurrentExtractions) {
      final request = _dequeueRequest();
      if (request == null) return;
      request.queued = false;
      _startExtraction(request);
    }
  }

  _CoverColorRequest? _dequeueRequest() {
    while (_foregroundQueue.isNotEmpty) {
      final request = _foregroundQueue.removeFirst();
      if (request.queued) return request;
    }
    while (_preloadQueue.isNotEmpty) {
      final request = _preloadQueue.removeFirst();
      if (request.queued) return request;
    }
    return null;
  }

  void _startExtraction(_CoverColorRequest request) {
    _runningExtractions++;
    () async {
      try {
        final extracted = await _runExtract(request.coverId);
        final palette = extracted ?? CoverPalette.fallback;
        _cache[request.coverId] = palette;
        _requests.remove(request.coverId);
        if (extracted != null) {
          _fallbacks.remove(request.coverId);
          _recordDiskEntry(request.coverId, extracted.dominant.toARGB32());
        } else {
          _rememberFallback(request.coverId);
        }
        _scheduleNotify();
        request.completer.complete(palette);
      } catch (error, stackTrace) {
        _requests.remove(request.coverId);
        request.completer.completeError(error, stackTrace);
      } finally {
        _runningExtractions--;
        _pumpQueue();
      }
    }();
  }

  void _scheduleNotify() {
    if (_notifyTimer != null) return;
    _notifyTimer = Timer(_notifyBatchWindow, () {
      _notifyTimer = null;
      notifyListeners();
    });
  }

  void _notifyNow() {
    _notifyTimer?.cancel();
    _notifyTimer = null;
    notifyListeners();
  }

  void _recordDiskEntry(String coverId, int argb) {
    _diskEntries.remove(coverId);
    _diskEntries[coverId] = argb;
    _trimDiskEntries();
    _scheduleSave();
  }

  void _rememberFallback(String coverId) {
    _fallbacks.remove(coverId);
    _fallbacks.add(coverId);
    while (_fallbacks.length > _maxFallbackEntries) {
      final oldest = _fallbacks.first;
      _fallbacks.remove(oldest);
      _cache.remove(oldest);
    }
  }

  void _trimDiskEntries() {
    while (_diskEntries.length > _maxEntries) {
      final oldest = _diskEntries.keys.first;
      _diskEntries.remove(oldest);
      _cache.remove(oldest);
      _fallbacks.remove(oldest);
    }
  }

  void _scheduleSave() {
    if (_diskPath == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, () {
      _saveTimer = null;
      _enqueueWrite();
    });
  }

  void _enqueueWrite() {
    final path = _diskPath;
    if (path == null) return;
    final snapshot = jsonEncode({
      'v': _schemaVersion,
      'entries': Map<String, int>.from(_diskEntries),
    });
    _writing = _writing.then((_) async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        final tmp = File('$path.tmp');
        await tmp.writeAsString(snapshot, flush: true);
        await tmp.rename(path);
      } catch (_) {
        // 磁盘缓存是尽力而为；I/O 出错也绝不拖垮界面。
      }
    });
  }

  Future<CoverPalette?> _runExtract(String coverId) {
    final custom = debugExtractor;
    if (custom != null) return custom(coverId);
    return _extract(coverId);
  }

  static Future<Uint8List> _bytes(String id) async {
    if (id.startsWith('http://') || id.startsWith('https://')) {
      // 和封面显示同一份磁盘缓存，只下载一次
      return ImageDiskCache.instance.bytes(id);
    }
    final path = id.startsWith('file://') ? Uri.parse(id).toFilePath() : id;
    return File(path).readAsBytes();
  }

  static Future<CoverPalette?> _extract(String coverId) async {
    try {
      final codec = await ui.instantiateImageCodec(
        await _bytes(coverId),
        targetWidth: 48,
        targetHeight: 48,
      );
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      frame.image.dispose();
      codec.dispose();
      if (bytes == null) return null;
      return CoverPalette.fromPixels(bytes.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }
}

/// 按封面取色并在封面切换时平滑过渡。
///
/// 切到新封面、其调色板仍在加载时，保留上一个有效调色板，让背景直接过渡到
/// 新封面的颜色，而不是闪回 [CoverPalette.fallback]。
///
/// ```dart
/// CoverTone(coverId: al.cover, builder: (context, p) => Container(color: p.deep))
/// ```
class CoverTone extends StatefulWidget {
  const CoverTone({
    super.key,
    required this.coverId,
    required this.builder,
    this.duration = const Duration(milliseconds: 500),
    this.curve = Curves.easeOutCubic,
  });

  final String coverId;
  final Widget Function(BuildContext context, CoverPalette palette) builder;
  final Duration duration;
  final Curve curve;

  @override
  State<CoverTone> createState() => _CoverToneState();
}

class _CoverToneState extends State<CoverTone> {
  CoverPalette? _lastValid;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: CoverColors.instance,
      builder: (context, _) {
        final CoverPalette target;
        if (widget.coverId.isEmpty) {
          _lastValid = null;
          target = CoverPalette.fallback;
        } else {
          final hit = CoverColors.instance.peek(widget.coverId);
          if (hit != null) {
            _lastValid = hit;
          }
          target = hit ?? _lastValid ?? CoverPalette.fallback;
        }
        return TweenAnimationBuilder<CoverPalette>(
          tween: _PaletteTween(end: target),
          duration: widget.duration,
          curve: widget.curve,
          builder: (context, v, _) => widget.builder(context, v),
        );
      },
    );
  }
}

class _PaletteTween extends Tween<CoverPalette> {
  _PaletteTween({super.end});

  @override
  CoverPalette lerp(double t) {
    final a = begin ?? end!, b = end!;
    return CoverPalette(
      dominant: Color.lerp(a.dominant, b.dominant, t)!,
      deep: Color.lerp(a.deep, b.deep, t)!,
      card: Color.lerp(a.card, b.card, t)!,
      // 文字颜色不渐变，过半时切换
      onCard: t < 0.5 ? a.onCard : b.onCard,
    );
  }
}
