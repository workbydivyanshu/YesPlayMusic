// Commit 3 (word sweep, exit fade, RTL/joined polish): pure sweep/exit curves,
// joined-script letter spacing, RTL text direction, and the 500ms exit fade.
import 'dart:ui' as ui;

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
  // ── Fix 3: multi-line wrapped sweep ──
  ui.Paragraph para(String text, {double width = 300, double size = 40}) {
    final pb = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.left,
        height: 1.1,
      ),
    )
      ..pushStyle(
        ui.TextStyle(
          fontFamily: 'ArchivoWide',
          fontFamilyFallback: const ['PingFang SC', 'Noto Sans CJK SC'],
          fontSize: size,
          fontWeight: FontWeight.w900,
          height: 1.1,
          color: const Color(0xFFFFFFFF),
        ),
      )
      ..addText(text);
    return pb.build()..layout(ui.ParagraphConstraints(width: width));
  }

  testWidgets('multi-line sweep clips each visual line to its own sung edge', (
    t,
  ) async {
    const text =
        'The quick brown fox jumps over the lazy dog and keeps running far away';
    const width = 300.0;
    final p = para(text, width: width);
    expect(p.computeLineMetrics().length, greaterThan(1));

    // Per-character line tops (LineMetrics has no char offsets).
    final tops = <double>[
      for (var i = 0; i < text.length; i++)
        p.getBoxesForRange(i, i + 1).first.top,
    ];
    final line0Top = tops.first;
    var line2Start = text.length;
    for (var i = 0; i < tops.length; i++) {
      if (tops[i] > line0Top + 0.5) {
        line2Start = i;
        break;
      }
    }
    expect(line2Start, lessThan(text.length));
    final line2Top = tops[line2Start];
    var line2End = text.length;
    for (var i = line2Start + 1; i < tops.length; i++) {
      if (tops[i] > line2Top + 0.5) {
        line2End = i;
        break;
      }
    }
    var fullLine2Right = 0.0;
    var line2Bottom = line2Top;
    for (final b in p.getBoxesForRange(line2Start, line2End)) {
      if (b.right > fullLine2Right) fullLine2Right = b.right;
      if (b.bottom > line2Bottom) line2Bottom = b.bottom;
    }

    // Line 1 fully sung; line 2 only ~22% sung at ms=1500.
    final ranges = <LyricCharRange>[
      LyricCharRange(0, line2Start, 0, 1000),
      LyricCharRange(line2Start, line2End, 1000, 3000),
    ];
    final layout = computeLyricSweepLayout(
      paragraph: p,
      ranges: ranges,
      textLength: text.length,
      ms: 1500,
      width: width,
      rtl: false,
    );

    expect(layout.sungEnd, greaterThan(line2Start));
    expect(layout.sungEnd, lessThan(line2End));
    final active = layout.litRects.firstWhere(
      (r) => r.top >= line2Top - 1 && r.bottom <= line2Bottom + 1,
    );
    // The active (second) line is NOT swept to the first line's width.
    expect(active.right, lessThan(fullLine2Right - 1.0));
    expect(active.left, closeTo(0, 0.01));
    // The completed first line is a separate full-width rect.
    expect(
      layout.litRects.any((r) => r.top < line2Top - 0.5 && r.width > width - 1),
      isTrue,
    );
    await t.pump();
  });

  // ── Fix 4: exit rewind uses monotonic wall time ──
  test('exit rewind compares wall time, not song position (180s case)', () {
    // 200ms after the exit started (wall) a rewind still cancels it — even at
    // 180000ms song time, where the old `_liveMs` comparison never matched.
    expect(
      lyricExitShouldRewind(
        exitStartWall: 1000,
        nowWall: 1200,
        hysteresisMs: 200,
      ),
      isTrue,
    );
    // 500ms later (wall) it no longer rewinds.
    expect(
      lyricExitShouldRewind(
        exitStartWall: 1000,
        nowWall: 1500,
        hysteresisMs: 200,
      ),
      isFalse,
    );
    // Song position is irrelevant: a 180000ms position must not leak in.
    expect(
      lyricExitShouldRewind(
        exitStartWall: 180000,
        nowWall: 180200,
        hysteresisMs: 200,
      ),
      isTrue,
    );
  });

  test('exiting word-synced row keeps the sweep (activeGlow reaches it)', () {
    expect(
      lyricRowUsesSweep(
        active: false,
        exiting: true,
        scrolling: false,
        mode: LyricMode.original,
        hasWords: true,
      ),
      isTrue,
    );
    expect(
      lyricRowUsesSweep(
        active: true,
        exiting: false,
        scrolling: false,
        mode: LyricMode.original,
        hasWords: true,
      ),
      isTrue,
    );
    expect(
      lyricRowUsesSweep(
        active: false,
        exiting: true,
        scrolling: true,
        mode: LyricMode.original,
        hasWords: true,
      ),
      isFalse,
    );
    expect(
      lyricRowUsesSweep(
        active: false,
        exiting: true,
        scrolling: false,
        mode: LyricMode.trans,
        hasWords: true,
      ),
      isFalse,
    );
    expect(
      lyricRowUsesSweep(
        active: false,
        exiting: true,
        scrolling: false,
        mode: LyricMode.original,
        hasWords: false,
      ),
      isFalse,
    );
  });

  testWidgets('exiting word-synced row stays on the sweep for the 500ms fade', (
    t,
  ) async {
    app.sources.add(
      _Source({
        'g': const m.Lyrics(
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
            m.LyricLine(start: 5000, end: 9000, text: 'Second line'),
          ],
        ),
      }),
    );
    app.playList([_track('g')]);
    await openLyrics(t);

    app.seekTo(4.999);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(app.lyricIndex, 0);

    // Next line starts: the previous word-synced row exits but keeps its sweep.
    app.seekTo(5);
    expect(app.lyricIndex, 1);
    await t.pump();

    final hello = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('Hello world'),
    );
    expect(hello, findsNothing); // still painted via CustomPaint, not Text
    expect(
      find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.byType(CustomPaint),
      ),
      findsWidgets,
    );
    final ops = t.widgetList<AnimatedOpacity>(
      find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(
      ops.any((o) => o.duration == const Duration(milliseconds: 500)),
      isTrue,
    );
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('paused offset change updates the sweep on the current frame', (
    t,
  ) async {
    app.sources.add(
      _Source({
        'o': const m.Lyrics(
          lines: [
            m.LyricLine(
              start: 0,
              end: 5000,
              text: 'Offset line',
              words: [
                m.LyricWord(start: 0, end: 2500, text: 'Offset'),
                m.LyricWord(start: 2500, end: 5000, text: 'line'),
              ],
            ),
          ],
        ),
      }),
    );
    app.playList([_track('o')]);
    await openLyrics(t);

    app.seekTo(1);
    await t.pump();
    app.pause();
    await t.pump();
    // Paused offset edit must not throw and must keep the sweep mounted.
    app.setLyricsOffset(app.track.key, 200);
    await t.pump();
    expect(t.takeException(), isNull);
    expect(
      find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.byType(CustomPaint),
      ),
      findsWidgets,
    );
    // Effective lyric time is position - offset.
    expect(
      lyricEffectiveMs(positionMs: (app.position * 1000).round(), offsetMs: 200),
      (app.position * 1000).round() - 200,
    );
    await t.pump(const Duration(seconds: 3));
  });
}
