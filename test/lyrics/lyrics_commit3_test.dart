// Commit 3 (word sweep, exit fade, RTL/joined polish): pure sweep/exit curves,
// joined-script letter spacing, RTL text direction, and the 500ms exit fade.
import 'package:flutter/rendering.dart' show RenderAnimatedOpacity;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/lyrics/lyrics_models.dart' as lm;
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/now_playing.dart';
import 'package:yesplaymusic/state.dart';

import '../pages/pages_smoke_test.dart' show appFor, prepareEnv;

/// Fake source serving per-id lyrics (LRC text or plugin lines with words).
class _Source extends Source {
  _Source(this._lyrics);

  final Map<String, m.Lyrics> _lyrics;

  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'fake', name: 'fake');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');

  @override
  Future<m.Lyrics> lyrics(String id) async =>
      _lyrics[id] ?? const m.Lyrics();
}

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

Track _track(String id, {int seconds = 200}) => Track.of(
  m.Track(id: id, name: 'Song $id', source: 'fake', duration: seconds * 1000),
);

void main() {
  late AppState app;

  setUpAll(prepareEnv);

  setUp(() {
    AppState.engineFactory = _FakeEngine.new;
    app = AppState();
    app.clearQueue();
  });
  tearDown(() {
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
  });

  Future<void> openLyrics(WidgetTester t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(appFor(app));
    // Non-local sources defer opening ~300ms on a real timer.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 350));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    app.openNowPlaying(NpTab.lyrics);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  test('lyricWordSweep advances with interpolated ms', () {
    final before = lm.lyricWordSweep(
      positionMs: 500,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    final lead = lm.lyricWordSweep(
      positionMs: 950,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    final start = lm.lyricWordSweep(
      positionMs: 1000,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    final mid = lm.lyricWordSweep(
      positionMs: 1500,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    final end = lm.lyricWordSweep(
      positionMs: 2000,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    final after = lm.lyricWordSweep(
      positionMs: 3000,
      wordStartMs: 1000,
      wordEndMs: 2000,
    );
    expect(before, 0.0);
    expect(lead, greaterThan(0.0)); // the wipe leads the word
    expect(start, greaterThan(lead));
    expect(mid, greaterThan(start));
    // The wipe stretches to 1.6x the word and leads by 0.1x, so it is still
    // short of full at the nominal word end and completes 0.5x later.
    expect(end, greaterThan(mid));
    expect(end, lessThan(1.0));
    expect(after, 1.0);
  });

  test('lyricExitIntensity eases 1 -> 0 over ~500ms', () {
    expect(lm.lyricExitIntensity(0), 1.0);
    expect(lm.lyricExitIntensity(-10), 1.0);
    expect(lm.lyricExitIntensity(250), closeTo(0.5, 0.01));
    expect(lm.lyricExitIntensity(500), 0.0);
    expect(lm.lyricExitIntensity(1000), 0.0);
    // Monotonic decrease.
    expect(
      lm.lyricExitIntensity(250),
      greaterThan(lm.lyricExitIntensity(400)),
    );
  });

  test('joined-script and RTL detection', () {
    expect(lm.isJoinedScript('नमस्ते'), isTrue); // Devanagari
    expect(lm.isJoinedScript('สวัสดี'), isTrue); // Thai
    expect(lm.isJoinedScript('Hello'), isFalse);
    expect(lm.isRtlText('مرحبا'), isTrue); // Arabic
    expect(lm.isRtlText('שלום'), isTrue); // Hebrew
    expect(lm.isRtlText('Hello'), isFalse);
  });

  testWidgets('word-synced active line uses the sweep (no fontSize-40 Text)', (
    t,
  ) async {
    app.sources.add(
      _Source({
        'w': const m.Lyrics(
          lines: [
            m.LyricLine(
              start: 0,
              end: 5000,
              text: 'Hello world',
              words: [
                m.LyricWord(start: 0, end: 2000, text: 'Hello'),
                m.LyricWord(start: 2000, end: 5000, text: 'world'),
              ],
            ),
          ],
        ),
      }),
    );
    app.playList([_track('w')]);
    await openLyrics(t);
    expect(app.lyricLines.single.words, hasLength(2));

    app.seekTo(1);
    await t.pump();
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.takeException(), isNull);
    // The active word-synced line paints through CustomPaint, not a Text row.
    final mainText = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('Hello world'),
    );
    expect(mainText, findsNothing);
    expect(
      find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.byType(CustomPaint),
      ),
      findsWidgets,
    );
    // Flush the debounced player-state save scheduled by the position change.
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('joined script uses zero letter spacing; RTL uses rtl direction', (
    t,
  ) async {
    app.sources.add(
      _Source({
        'j': const m.Lyrics(
          lrc: '[00:00.00]नमस्ते\n[00:05.00]مرحبا',
        ),
      }),
    );
    app.playList([_track('j')]);
    await openLyrics(t);
    expect(app.lyricLines.length, 2);

    final dev = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('नमस्ते'),
    );
    expect(dev, findsOneWidget);
    expect(t.widget<Text>(dev).style!.letterSpacing, 0.0);

    final ar = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('مرحبا'),
    );
    expect(ar, findsOneWidget);
    expect(t.widget<Text>(ar).textDirection, TextDirection.rtl);
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('line end fades opacity over ~500ms and settles to 0.5 within 1s', (
    t,
  ) async {
    app.sources.add(
      _Source({
        'e': const m.Lyrics(lrc: '[00:00.00]Alpha\n[00:05.00]Beta'),
      }),
    );
    app.playList([_track('e')]);
    await openLyrics(t);

    app.seekTo(4.999);
    expect(app.lyricIndex, 0);
    await t.pump();
    await t.pump(const Duration(seconds: 1));

    final alpha = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('Alpha'),
    );
    Finder alphaAnimated() =>
        find.ancestor(of: alpha, matching: find.byType(AnimatedOpacity)).first;
    double renderedOpacity() =>
        t.renderObject<RenderAnimatedOpacity>(alphaAnimated()).opacity.value;

    expect(t.widget<AnimatedOpacity>(alphaAnimated()).opacity, 1.0);
    expect(renderedOpacity(), closeTo(1.0, 0.01));

    // Next line starts: Alpha eases out, not a hard snap.
    app.seekTo(5);
    expect(app.lyricIndex, 1);
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    final mid = renderedOpacity();
    expect(mid, greaterThan(0.5));
    expect(mid, lessThan(1.0));

    // Settles to the dimmed 0.5 within 1s.
    await t.pump(const Duration(milliseconds: 750));
    expect(renderedOpacity(), closeTo(0.5, 0.01));
    await t.pump(const Duration(seconds: 3));
  });
}
