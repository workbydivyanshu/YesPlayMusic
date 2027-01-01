import 'dart:io';

import 'package:flutter/widgets.dart';

import 'cache/image_cache.dart';
import 'music/images.dart';
import 'music/models.dart' as m;

// 界面用的数据：Track.ref 指向来源里的歌曲。

/// 封面可以是本地绝对路径、file:// 或 http(s) 地址。
///
/// [px] 是图片绘制的宽度（设备像素，逻辑宽度 × 设备像素比 × 缩放）。
/// 知道时，会加载插件为 [id] 提供的较小尺寸变体（见 [ImageVariants]）。
ImageProvider coverImage(String id, {int? px}) {
  id = ImageVariants.resolve(id, px);
  if (id.startsWith('http://') || id.startsWith('https://')) {
    return DiskCachedImage(id);
  }
  if (id.startsWith('file://')) {
    return FileImage(File(Uri.parse(id).toFilePath()));
  }
  return FileImage(File(id));
}

class Track {
  const Track({
    required this.title,
    required this.artist,
    required this.cover,
    required this.seconds,
    this.album = '',
    this.mv = false,
    this.ref,
    this.added,
    this.contentRating,
  });

  /// 来源里的一首歌。
  factory Track.of(m.Track t) => Track(
    title: t.name,
    artist: t.artistNames,
    album: t.album.name,
    cover: t.album.imageUrl,
    seconds: (t.duration / 1000).round(),
    ref: t,
    added: DateTime.tryParse(t.added)?.toLocal(),
    contentRating: t.contentRating,
  );

  /// 队列为空时的「当前歌曲」。
  static const none = Track(title: '', artist: '', cover: '', seconds: 0);

  final String title;
  final String artist;
  final String album;
  final String cover;
  final int seconds;
  final bool mv;
  final m.ContentRating? contentRating;

  /// 来源里的歌曲数据；只有 [none] 为 null。
  final m.Track? ref;

  /// 加进音乐库的时间；不知道为 null。
  final DateTime? added;

  /// A separate queue entry with the same data. Queue entries are told apart
  /// by identity, so this must never return [this] or a const instance.
  // When adding a field to Track, include it here too.
  Track copy() => Track(
    title: title,
    artist: artist,
    cover: cover,
    seconds: seconds,
    album: album,
    mv: mv,
    ref: ref,
    added: added,
    contentRating: contentRating,
  );

  String get dur => fmtTime(seconds.toDouble());
  String get key => ref?.key ?? '$title|$artist|$mv';
}

/// 音乐库歌曲列表支持的排序方式。
enum LibrarySongSort { added, title, artist, album, duration }

/// Grouped section initial for A–Z / Z–A song and album shelves:
/// ASCII Latin A–Z uppercased, or `#` for digits and non-Latin scripts.
String sortInitial(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '#';
  final upper = trimmed[0].toUpperCase();
  final code = upper.codeUnitAt(0);
  return code >= 0x41 && code <= 0x5A ? upper : '#';
}

/// Returns [tracks] in the chosen library song order.
///
/// Added time is newest first; songs without an added time go last.
/// Title, artist, and album use case-insensitive ordering (reversed to Z–A when
/// [descending] is true). Duration sorts ascending or descending by seconds,
/// with unknown (<= 0) durations always last. Ties and undated items keep their
/// input order.
List<Track> sortedLibraryTracks(
  Iterable<Track> tracks,
  LibrarySongSort sort, {
  bool descending = false,
}) {
  final list = List<Track>.of(tracks);
  if (sort == LibrarySongSort.added) {
    final at = {for (final (i, t) in list.indexed) t: i};
    list.sort((a, b) {
      final x = a.added, y = b.added;
      if (x != null && y != null) {
        final c = y.compareTo(x);
        if (c != 0) return c;
      } else if (x != null) {
        return -1;
      } else if (y != null) {
        return 1;
      }
      return at[a]!.compareTo(at[b]!);
    });
    return list;
  }
  if (sort == LibrarySongSort.duration) {
    const unknown = 0;
    final indexed = [for (final (i, t) in list.indexed) (i, t)];
    indexed.sort((a, b) {
      final x = a.$2.seconds, y = b.$2.seconds;
      final xKnown = x > unknown, yKnown = y > unknown;
      if (xKnown != yKnown) return xKnown ? -1 : 1;
      if (xKnown && yKnown && x != y) {
        final c = x.compareTo(y);
        return descending ? -c : c;
      }
      return a.$1.compareTo(b.$1);
    });
    return [for (final (_, t) in indexed) t];
  }
  String key(Track t) => switch (sort) {
    LibrarySongSort.title => t.title,
    LibrarySongSort.artist => t.artist,
    LibrarySongSort.album => t.album,
    LibrarySongSort.added => '',
    LibrarySongSort.duration => '',
  };
  final indexed = [for (final (i, t) in list.indexed) (i, t)];
  indexed.sort((a, b) {
    final c = key(a.$2).toLowerCase().compareTo(key(b.$2).toLowerCase());
    if (c != 0) return descending ? -c : c;
    return a.$1.compareTo(b.$1);
  });
  return [for (final (_, t) in indexed) t];
}

String fmtTime(double sec) {
  final s = sec.round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class LyricLine {
  const LyricLine(
    this.text,
    this.trans, [
    this.start = -1,
    this.clearAt,
    this.durationMs = 0,
    this.words = const [],
    this.transliteration = '',
    this.agent,
  ]);
  final String text;
  final String trans;

  /// 开始时间（毫秒）。
  final int start;

  /// 紧随其后的空时间标签（毫秒），用于间奏时熄灭高亮。
  final int? clearAt;

  /// 行持续时间（毫秒）；0 表示来源未给出。
  final int durationMs;

  /// 逐字/逐音节时间（毫秒）；空表示没有逐字信息。
  final List<m.LyricWord> words;

  /// 音译/罗马音（如拼音）；空表示没有。
  final String transliteration;

  /// 演唱者标记（TTML `ttm:agent` 等）；null 表示来源不区分。
  final String? agent;

  /// 行结束时间（毫秒）；[durationMs] 未知（<=0）时为 null。
  int? get endMs => durationMs > 0 ? start + durationMs : null;
}

// ───────────── 专辑（唱片架） ─────────────

class Album {
  const Album({
    required this.id,
    required this.title,
    required this.artist,
    required this.cover,
    required this.year,
    required this.spine,
    this.kind = '',
    this.artistRoute = '',
    this.artistImage = '',
    this.added,
    this.released,
    this.copyright = '',
    this.contentRating,
  });

  final String id, title, artist, cover, kind;

  /// 版权行（℗ 2022 XX Records），专辑页底部显示；不知道为空。
  final String copyright;

  /// 来源报告的内容分级：clean / explicit；不知道为 null。
  final m.ContentRating? contentRating;

  /// 点歌手名去的页面；为空时不能点。
  final String artistRoute;

  /// 第一位署名艺人的头像，和专辑封面分开。
  final String artistImage;
  final int year;
  final double spine; // 书脊宽度

  /// 加进音乐库的时间；不知道时为 null。
  final DateTime? added;

  /// 发行日期；不知道时为 null，只能看 [year]。
  final DateTime? released;

  /// 补上发行日期（音乐库列表接口常常不带，后来查专辑详情才知道）。
  Album withReleased(DateTime d) => Album(
    id: id,
    title: title,
    artist: artist,
    cover: cover,
    year: year > 0 ? year : d.year,
    spine: spine,
    kind: kind,
    artistRoute: artistRoute,
    artistImage: artistImage,
    added: added,
    released: d,
    copyright: copyright,
    contentRating: contentRating,
  );
}

// ───────────── 音乐库 · 歌曲 ─────────────

class SongRow {
  const SongRow(
    this.n,
    this.title,
    this.artist,
    this.album,
    this.added,
    this.dur,
    this.cover, {
    this.contentRating,
  });
  final int n;
  final String title, artist, album, added, dur, cover;
  final m.ContentRating? contentRating;
}

class SongSection {
  const SongSection(this.label, this.count, this.rows);
  final String label, count;
  final List<SongRow> rows;
}

// ───────────── 歌单 ─────────────

class PlaylistCard {
  const PlaylistCard(this.id, this.title, this.meta, this.cover, this.mine);
  final String id, title, meta, cover;
  final bool mine; // 卡片颜色由 CoverColors 从封面提取
}
