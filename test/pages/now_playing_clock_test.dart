// Commit 2: smooth wall-clock lyric interpolation, drift tolerance, backward
// boundary hysteresis, hard reanchor, seekRevision, and timer hygiene.
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/now_playing.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/frame_clock.dart';

import 'pages_smoke_test.dart' show prepareEnv;

/// Fake engine: never touches mpv.
class _FakeEngine implements PlaybackEngine {
  String? current;
  @override
  String? queuedKey;
  @override
  Duration duration = Duration.zero;
  @override
  void Function(Duration)? onPosition, onDuration;
  @override
  void Function(bool)? onPlaying;
  @override
  void Function()? onCompleted;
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
  tearDown(() {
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

  test('paused offset change hard-reanchors to the reported position', () {
    var audio = 5000;
    var offset = 0;
    final wall = LyricsWallClock(
      audioMs: () => audio,
      anchor: () => LyricsClockAnchor(
        trackKey: 'k',
        seekRevision: 0,
        playing: false,
        offsetMs: offset,
      ),
      onSample: (_) {},
    );
    expect(wall.sample(0), 5000); // anchored at offset 0
    audio = 5200;
    expect(wall.sample(100), 5100); // live 5100, +100 drift ignored
    offset = 250; // paused offset change
    audio = 5000; // reported position unchanged
    expect(wall.sample(200), 5000); // identity changed -> hard reanchor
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
}
