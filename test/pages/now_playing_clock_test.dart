// Commit 2: smooth wall-clock lyric interpolation, drift tolerance, backward
// boundary hysteresis, hard reanchor, seekRevision, and timer hygiene.
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/now_playing.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/frame_clock.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

/// Fake engine: never touches mpv.
class _FakeEngine implements PlaybackEngine {
  String? current;
  @override
  String? queuedKey;
  @override
  void Function()? onAudioDevicesChanged;
  @override
  Duration duration = Duration.zero;
  @override
  void Function(Duration)? onPosition, onDuration;
  @override
  void Function(bool)? onPlaying;
  @override
  void Function()? onCompleted;
  @override
  void Function(int)? onInterrupted;
  @override
  void Function(String)? onError;
  @override
  void Function(String)? onAdvanced;

  @override
  Future<Duration> readDuration() async => duration;
  @override
  Future<void> open(
    m.AudioStream s, {
    required String key,
    bool play = true,
    Duration? start,
    String rg = 'no',
    double gainDb = 0,
  }) async {
    current = key;
    queuedKey = null;
  }

  @override
  Future<void> queueNext(
    m.AudioStream s, {
    required String key,
    String rg = 'no',
    double gainDb = 0,
  }) async {}
  @override
  Future<void> dropQueued() async {}
  @override
  Future<void> setReplayGain(String rg, double gainDb) async {}
  @override
  Future<void> setEq(EqSettings s) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration d) async {}
  @override
  Future<void> setVolume(double v) async {}
  @override
  Future<void> setFade(double f) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<List<({String id, String name})>> audioDevices() async =>
      const <({String id, String name})>[];
  @override
  Future<void> setAudioDevice(String deviceId) async {}
}

/// Fake source so tracks have a ref (needed for the _sync track-change path).
class _FakeSource extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'fake', name: 'fake');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
  @override
  Future<m.Lyrics> lyrics(String id) async => const m.Lyrics();
}

/// Source whose lines contain a clearAt interlude break (blank cues at
/// 10s/12s between the 5s line and the 15s line).
class _GapSource extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'fake', name: 'fake');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
  @override
  Future<m.Lyrics> lyrics(String id) async => const m.Lyrics(
    lrc:
        '[00:00.00]Opening line\n'
        '[00:05.00]Last line before the break\n'
        '[00:10.00]\n'
        '[00:12.00]   \n'
        '[00:15.00]First line after the break\n'
        '[00:20.00]',
  );
}

Track _refTrack(String id, {int seconds = 200}) => Track.of(
  m.Track(id: id, name: 'Song $id', source: 'fake', duration: seconds * 1000),
);

const _anchor = LyricsClockAnchor(
  trackKey: 'k',
  seekRevision: 0,
  playing: true,
  offsetMs: 0,
);

LyricsWallClock _clock(int Function() audioMs, {FrameClock? clock}) =>
    LyricsWallClock(
      audioMs: audioMs,
      anchor: () => _anchor,
      onSample: (_) {},
      clock: clock,
    );

void main() {
  setUpAll(prepareEnv);

  late AppState app;

  setUp(() {
    AppState.engineFactory = _FakeEngine.new;
    app = AppState();
    app.clearQueue();
  });
  tearDown(() async {
    // `playList` kicks off async engine/lyric work; let those microtasks run
    // before disposing so no callback touches a disposed AppState.
    await Future<void>.delayed(Duration.zero);
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
  });

  test('seekRevision increments on seekTo', () {
    app.playList(const [
      Track(title: 'A', artist: 'A', album: 'A', cover: '', seconds: 200),
    ]);
    final before = app.seekRevision;
    app.seekTo(42);
    expect(app.seekRevision, before + 1);
  });

  test('seekRevision increments on track change', () {
    app.sources.add(_FakeSource());
    app.playList([_refTrack('a')]);
    final afterFirst = app.seekRevision;
    expect(afterFirst, greaterThan(0));
    app.playList([_refTrack('b')]);
    expect(app.seekRevision, afterFirst + 1);
  });

  test('seekRevision increments on play and pause transitions', () {
    app.playList(const [
      Track(title: 'A', artist: 'A', album: 'A', cover: '', seconds: 200),
    ]);
    final afterLoad = app.seekRevision;
    app.pause();
    expect(app.seekRevision, afterLoad + 1);
    final afterPause = app.seekRevision;
    app.play();
    expect(app.seekRevision, afterPause + 1);
  });

  test('dispose right after playList does not notify after dispose', () async {
    // _sync debounces ~300ms before touching the engine/lyrics; that pending
    // continuation resumes after dispose() and must hit the _disposed /
    // _loadedKey guards before any notifyListeners/toast. Capture any uncaught
    // async error so a post-dispose "used after being disposed" fails here
    // instead of leaking into a later test. Own instance so the shared
    // tearDown dispose does not double-dispose.
    final errors = <Object>[];
    await runZonedGuarded(() async {
      final a = AppState();
      a.sources.add(_FakeSource());
      a.playList([_refTrack('race')]);
      a.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }, (e, st) => errors.add(e));
    expect(errors, isEmpty);
  });

  test('ignores 10 Hz drift within 160ms and reanchors beyond it', () {
    var audio = 1000;
    final wall = _clock(() => audio);
    expect(wall.sample(0), 1000); // anchor at 1000
    audio = 1100;
    expect(wall.sample(100), 1100); // live 1100, matches report
    audio = 1150;
    expect(wall.sample(200), 1200); // live 1200, -50 drift -> ignored
    audio = 1500;
    expect(wall.sample(300), 1500); // +200 drift -> reanchor
  });

  test('backward boundary hysteresis ignores <=350ms, follows larger', () {
    var audio = 1000;
    final wall = _clock(() => audio);
    expect(wall.sample(0), 1000);
    audio = 900;
    expect(wall.sample(100), 1100); // -100 back -> ignored, keep live
    audio = 800;
    expect(wall.sample(200), 1200); // -300 back -> ignored, keep live
    audio = 400;
    expect(wall.sample(300), 400); // -800 back -> reanchor
  });

  test('paused holds the reported position (no forward extrapolation)', () {
    var audio = 5000;
    var offset = 0;
    var playing = false;
    final wall = LyricsWallClock(
      // Effective lyric time = audio - offset (the space word cues live in).
      audioMs: () => lyricEffectiveMs(positionMs: audio, offsetMs: offset),
      anchor: () => LyricsClockAnchor(
        trackKey: 'k',
        seekRevision: 0,
        playing: playing,
        offsetMs: offset,
      ),
      onSample: (_) {},
    );
    expect(wall.sample(0), 5000); // anchored at 5000
    // Paused: hold steady at the reported 5000 — wall.sample(100) must NOT
    // extrapolate forward to 5100.
    expect(wall.sample(100), 5000);
    // Paused position change: reflected immediately (no extrapolation lag).
    audio = 5300;
    expect(wall.sample(200), 5300);
    // Paused offset change: effective position updates on the same frame.
    offset = 250;
    expect(wall.sample(300), 5050); // 5300 - 250
    // Resume: hard-reanchor, then extrapolate forward again.
    playing = true;
    expect(wall.sample(400), 5050);
    audio = 5300;
    expect(wall.sample(500), 5150); // 5050 + 100ms live
  });

  test('lyricEffectiveMs subtracts the per-track offset', () {
    expect(lyricEffectiveMs(positionMs: 5000, offsetMs: 0), 5000);
    expect(lyricEffectiveMs(positionMs: 5000, offsetMs: 250), 4750);
    expect(lyricEffectiveMs(positionMs: 180000, offsetMs: -500), 180500);
  });

  testWidgets('deactivating the wall clock leaves no FrameClock timer', (
    t,
  ) async {
    final frameClock = FrameClock(watchLifecycle: false);
    final wall = _clock(() => 0, clock: frameClock);
    wall.setActive(true);
    expect(frameClock.listeners, 1);
    await t.pump(const Duration(milliseconds: 120));
    wall.setActive(false);
    expect(frameClock.listeners, 0);
    // Reaching the end without a "Timer still pending" failure means the
    // periodic frame timer was cancelled.
    await t.pump(const Duration(seconds: 1));
  });

  testWidgets('interlude clock ticks only while playing', (t) async {
    app.sources.add(_GapSource());
    app.playList([_refTrack('g', seconds: 60)]);
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(appFor(app));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 350));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(app.lyricLines, hasLength(3));

    app.openNowPlaying(NpTab.lyrics);
    app.seekTo(13); // inside the interlude countdown window, paused
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    List<double> alphas() => t
        .widgetList<Container>(
          find.descendant(
            of: find.byKey(const ValueKey('interlude-dots')),
            matching: find.byType(Container),
          ),
        )
        .map((c) => (c.decoration as BoxDecoration).color!.a)
        .toList();

    expect(find.byKey(const ValueKey('interlude-dots')), findsOneWidget);
    final frozen = alphas();
    expect(frozen, hasLength(3));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(alphas(), frozen); // paused: zero clock ticks

    app.play();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('interlude-dots')), findsOneWidget);
    expect(alphas(), isNot(frozen)); // playing: the wall clock breathes

    app.pause();
    await t.pump();
    final pausedAgain = alphas();
    await t.pump(const Duration(milliseconds: 400));
    expect(alphas(), pausedAgain);
    await t.pump(const Duration(seconds: 3));
  });
}
