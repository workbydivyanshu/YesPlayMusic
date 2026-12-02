import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'data.dart';
import 'playback_artwork.dart';
import 'state.dart';

/// 系统的「正在播放」：把当前歌曲告诉系统（控制中心、锁屏），并接住键盘上的
/// 媒体键和耳机按键。macOS 走 MPRemoteCommandCenter（原生代码在
/// MainFlutterWindow.swift）；其他平台还没有接，调用会静默失败。
class MediaSession {
  MediaSession(
    this.app, {
    @visibleForTesting MethodChannel? channel,
    @visibleForTesting bool? isWindows,
    @visibleForTesting bool? isMacOS,
  }) : _channel = channel ?? _defaultChannel,
       _isWindows = isWindows ?? Platform.isWindows,
       _isMacOS = isMacOS ?? Platform.isMacOS;
  final AppState app;

  static bool get supportsMediaKeys => Platform.isMacOS || Platform.isWindows;

  static const _defaultChannel = MethodChannel('yesplaymusic/media');
  final MethodChannel _channel;
  final bool _isWindows;
  final bool _isMacOS;
  bool get _supported => _isMacOS || _isWindows;
  Timer? _drift;

  // 上次告诉系统的状态；系统按播放速度自己推算进度，只在变化或进度对不上时再发。
  String? _key;
  String? _cover;
  int _artworkRevision = 0;
  bool? _playing;
  bool? _island;
  bool? _shuffle;
  RepeatMode? _repeatMode;
  bool? _liked;
  double? _duration;
  double _sentPos = 0;
  DateTime _sentAt = DateTime(0);

  void attach() {
    if (!_supported) return;
    _channel.setMethodCallHandler(_onCommand);
    app.addListener(_sync);
    // 拖进度条、快进快退不一定会通知，每秒对一下进度
    _drift = Timer.periodic(const Duration(seconds: 1), (_) => _sync());
    _sync();
  }

  void detach() {
    if (!_supported) return;
    _drift?.cancel();
    app.removeListener(_sync);
    _channel.setMethodCallHandler(null);
    if (_isWindows) {
      _resetSent();
      _send('clear');
    }
  }

  void _resetSent() {
    _key = null;
    _cover = null;
    _playing = null;
    _shuffle = null;
    _repeatMode = null;
    _liked = null;
    _duration = null;
    _artworkRevision++;
  }

  void _sync() {
    final t = app.track;
    if (_isWindows && identical(t, Track.none)) {
      if (_key != null) {
        _resetSent();
        _send('clear');
      }
      return;
    }
    final pos = app.position;
    final duration = app.playbackDuration;
    final expected = _playing == true
        ? _sentPos + DateTime.now().difference(_sentAt).inMilliseconds / 1000
        : _sentPos;
    final trackChanged = t.key != _key;
    final artworkChanged = trackChanged || (_isWindows && t.cover != _cover);
    final liked = app.isLiked;
    if (!artworkChanged &&
        app.playing == _playing &&
        app.island == _island &&
        app.shuffle == _shuffle &&
        app.repeatMode == _repeatMode &&
        (!_isWindows || liked == _liked) &&
        duration == _duration &&
        (pos - expected).abs() < 1.5) {
      return;
    }
    _key = t.key;
    _cover = t.cover;
    _playing = app.playing;
    _island = app.island;
    _shuffle = app.shuffle;
    _repeatMode = app.repeatMode;
    _liked = liked;
    _duration = duration;
    _sentPos = pos;
    _sentAt = DateTime.now();
    _send('update', {
      'title': t.title,
      'artist': t.artist,
      'album': t.album,
      'duration': duration,
      'position': pos,
      'playing': app.playing,
      'shuffle': app.shuffle,
      'repeat': app.repeat,
      'repeatMode': app.repeatMode.name,
      // Dynamic Island toggle (native code in DynamicIsland.swift)
      'island': app.island,
      if (_isWindows) 'liked': liked,
      if (_isWindows) 'artworkChanged': artworkChanged,
      // 换歌时才重新取封面
      if (_isMacOS && trackChanged) 'art': _art(t.cover),
    });
    if (_isWindows && artworkChanged) {
      final revision = ++_artworkRevision;
      if (t.cover.isNotEmpty) unawaited(_loadArtwork(t.cover, revision));
    }
  }

  /// 系统只能取网络封面或本地文件。
  static String _art(String cover) =>
      cover.startsWith('http') || cover.startsWith('/') ? cover : '';

  Future<void> _loadArtwork(String cover, int revision) async {
    try {
      final bytes = await loadPlaybackArtwork(cover);
      if (revision == _artworkRevision) await _send('artwork', bytes);
    } catch (error) {
      if (revision == _artworkRevision) {
        debugPrint('Media artwork failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _send(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (error) {
      if (_isWindows) debugPrint('SMTC $method failed: $error');
    }
  }

  Future<void> _onCommand(MethodCall call) async {
    switch (call.method) {
      case 'play':
        if (!app.playing) app.togglePlay();
      case 'pause':
        if (app.playing) app.togglePlay();
      case 'stop':
        app.pause();
        app.seekTo(0);
      case 'toggle':
        app.togglePlay();
      case 'next':
        app.next();
      case 'previous':
        app.prev();
      case 'seek':
        final s = (call.arguments as num?)?.toDouble() ?? 0;
        app.seekTo(s);
      case 'shuffle':
        final target = call.arguments;
        if (target is bool) {
          if (app.shuffle != target) app.toggleShuffle();
        } else {
          app.toggleShuffle();
        }
      case 'repeat':
        final target = call.arguments;
        if (target is bool) {
          if (target) {
            if (!app.repeat) app.setRepeatMode(RepeatMode.all);
          } else {
            app.setRepeatMode(RepeatMode.off);
          }
        } else {
          final mode = switch (target) {
            'off' => RepeatMode.off,
            'all' => RepeatMode.all,
            'one' => RepeatMode.one,
            _ => null,
          };
          if (mode != null) {
            app.setRepeatMode(mode);
          } else {
            app.toggleRepeat();
          }
        }
      case 'like':
        if (!identical(app.track, Track.none)) app.toggleLike();
      case 'openNowPlaying':
        app.openNowPlaying();
    }
    _sync();
  }
}
