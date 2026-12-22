// Scrobbling: decides when a track counts as "started" and when it counts as
// "listened", and hands that to plugins that export nowPlaying / scrobble.
// The app only decides the timing and talks to no service itself; plugins
// connect to services such as Last.fm and ListenBrainz.
//
// The rules follow Last.fm's common convention: tracks shorter than 30 seconds
// don't count; a track counts once half of it or 4 minutes (whichever comes
// first) has actually been listened to. Time skipped by seeking doesn't count.

import 'dart:math' as math;

import 'models.dart';

class Scrobbler {
  Scrobbler({
    required this.onNowPlaying,
    required this.onScrobble,
    this.onEnded,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// A track started playing.
  final void Function(Track track) onNowPlaying;

  /// A track was listened to long enough. [startedAt] is when playback started,
  /// [playedMs] is how long it was actually listened to.
  final void Function(Track track, DateTime startedAt, int playedMs) onScrobble;

  /// 一遍播放结束（播完、切歌、停止）时调用一次，报实际听到的毫秒数，
  /// 哪怕没攒够 scrobble 门槛；从未真正开始播放（startedAt 为空或一秒未听）
  /// 的一遍不报。暂停和拖动不算结束。
  final void Function(Track track, DateTime startedAt, int playedMs)? onEnded;

  final DateTime Function() _now;

  /// Tracks shorter than this (milliseconds) aren't scrobbled.
  static const minDurationMs = 30 * 1000;

  /// Listening this long (seconds) always counts, however long the track is.
  static const maxThreshold = 240.0;

  /// Seconds of a [durationMs] ms track that must be heard to count; null when
  /// the track isn't scrobbled.
  static double? thresholdOf(int durationMs) => durationMs < minDurationMs
      ? null
      : math.min(durationMs / 1000 / 2, maxThreshold);

  Track? _track;
  DateTime? _startedAt;
  double _last = 0, _played = 0;
  bool _done = false;

  /// Position (seconds) reported by the engine. When [playing] is false
  /// (paused) the position is only remembered.
  void position(Track t, double at, {required bool playing}) {
    if (_track?.key != t.key) {
      // 切到别的歌：上一遍先在这里结束（状态机里没赶上显式 finish 的兜底）。
      finish();
      _track = t;
      _last = at;
    }
    final d = at - _last;
    _last = at;
    if (!playing) return;
    if (_startedAt == null) {
      _startedAt = _now();
      onNowPlaying(t);
    }
    // Seeking jumps the position; only count steady forward progress
    if (d > 0 && d <= 2) _played += d;
    final need = thresholdOf(t.duration);
    if (!_done && need != null && _played >= need) {
      _done = true;
      onScrobble(t, _startedAt!, (_played * 1000).round());
    }
  }

  /// 结束这一遍：报 onEnded（若已开始且听过），并清掉状态，
  /// 同一首歌再放算新的一遍。重复调用只报一次。
  void finish() {
    final t = _track, at = _startedAt, played = _played;
    _track = null;
    _startedAt = null;
    _last = 0;
    _played = 0;
    _done = false;
    if (t != null && at != null && played > 0) {
      onEnded?.call(t, at, (played * 1000).round());
    }
  }

  /// This play finished: playing the same track again counts as a new listen.
  void reset() => finish();
}
