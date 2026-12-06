// 插件数据的场景化图片尺寸。
//
// 插件可以给带图的对象在旧的 `imageUrl` 旁边加一个可选的
// `images: { small, medium, large }`。模型里仍用旧字段作为规范 URL
// （队列、媒体会话、分享看到的就是它），并把各档登记在这里。知道像素
// 宽度的渲染方调用 [ImageVariants.resolve] 选出最合适的档位。

/// 一张图的 small / medium / large 地址，任意一档都可以为空。
class ImageSet {
  const ImageSet({this.small = '', this.medium = '', this.large = ''});

  final String small, medium, large;

  /// 每一档要覆盖的最大绘制宽度（设备像素）。large 覆盖 medium 以上的
  /// 所有情况。建议原图尺寸：small 256 px、medium 512 px、large 1024 px
  /// 或更大。
  static const smallPx = 256, mediumPx = 512;

  static const empty = ImageSet();

  bool get isEmpty => small.isEmpty && medium.isEmpty && large.isEmpty;

  /// 存在的最大一档；都没有时为空。
  String get largest => large.isNotEmpty
      ? large
      : medium.isNotEmpty
      ? medium
      : small;

  /// 解析 `images`；不是对象就返回 [empty]。
  factory ImageSet.fromJson(Object? v) {
    if (v is! Map) return empty;
    String s(Object? x) => x is String ? x : '';
    return ImageSet(
      small: s(v['small']),
      medium: s(v['medium']),
      large: s(v['large']),
    );
  }

  /// 为空时返回 null，调用方可以省略这个字段。
  Map<String, dynamic>? toJson() => isEmpty
      ? null
      : {
          if (small.isNotEmpty) 'small': small,
          if (medium.isNotEmpty) 'medium': medium,
          if (large.isNotEmpty) 'large': large,
        };

  /// 绘制宽度为 [px] 设备像素时要加载的地址。
  ///
  /// [original] 是旧的 `imageUrl`（尺寸未知，当作最大）。
  /// 顺序：对应 [px] 的档位、更大的档位、[original]、再退到比它小的最大
  /// 一档。未知的 [px] 返回 [original] 或 [largest]。
  String pick(int? px, {String original = ''}) {
    if (px != null) {
      final from = px <= smallPx
          ? 0
          : px <= mediumPx
          ? 1
          : 2;
      final tiers = [small, medium, large];
      for (var i = from; i < tiers.length; i++) {
        if (tiers[i].isNotEmpty) return tiers[i];
      }
    }
    return original.isNotEmpty ? original : largest;
  }

  @override
  bool operator ==(Object other) =>
      other is ImageSet &&
      other.small == small &&
      other.medium == medium &&
      other.large == large;

  @override
  int get hashCode => Object.hash(small, medium, large);
}

/// 从 [j] 读出 `imageUrl` 和 `images`：规范 URL（旧字段，缺失时用最大
/// 一档）和各档变体。把变体登记在规范 URL 下，渲染时就能找到。
({String url, ImageSet images}) parseImage(Map<String, dynamic> j) {
  final legacy = j['imageUrl'] == null ? '' : '${j['imageUrl']}';
  final images = ImageSet.fromJson(j['images']);
  final url = legacy.isNotEmpty ? legacy : images.largest;
  ImageVariants.register(url, images);
  return (url: url, images: images);
}

/// 从规范图片 URL 到尺寸变体的全局查表。
///
/// UI 视图模型只带规范 URL 字符串，所以变体在渲染时再查。每次解析插件
/// JSON（新拉取或来自请求缓存）都会重新登记，被淘汰的条目会再回来。
abstract final class ImageVariants {
  static const maxEntries = 20000;
  static final _sets = <String, ImageSet>{};

  static void register(String url, ImageSet images) {
    if (url.isEmpty || images.isEmpty) return;
    // 重新插入，让最近见到的条目在裁剪时保留下来。
    _sets.remove(url);
    _sets[url] = images;
    if (_sets.length > maxEntries) _sets.remove(_sets.keys.first);
  }

  /// 绘制宽度为 [px] 设备像素的 [url] 要加载的地址；[url] 没有登记变体
  /// 或 [px] 未知时返回 [url] 本身。
  static String resolve(String url, int? px) {
    if (px == null) return url;
    final set = _sets[url];
    return set == null ? url : set.pick(px, original: url);
  }

  static ImageSet? lookup(String url) => _sets[url];

  static void clear() => _sets.clear();
}
