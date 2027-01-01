// 正在播放页：右侧封面按窗口宽高自适应缩放、不侵入左侧歌词区，空间受限时在右侧区域内垂直居中。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/lyrics/lyrics_models.dart' as lm;
import 'package:yesplaymusic/lyrics/lyrics_repository.dart' as lr;
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/now_playing.dart';
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/shell.dart' show windowFullScreen;
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart' show F, ts;
import 'package:yesplaymusic/ui.dart' show Cover;
import 'package:yesplaymusic/ui/toggle.dart' show Toggle;

import 'pages_smoke_test.dart' show appFor, prepareEnv;

/// Fake source: serves a fixed LRC (first cue at 5s) and a dummy stream.
class _LyricsSource extends Source {
  _LyricsSource([this.lrc = '[00:05.00]First line\n[00:10.00]Second line']);

  final String lrc;

  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'fake', name: 'fake');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
  @override
  Future<m.Lyrics> lyrics(String id) async => m.Lyrics(lrc: lrc);
}

/// Online repo serving romanized lines (transliteration only reaches the
/// UI through the multi-source repo path).
class _RomanRepo extends lr.LyricsRepository {
  @override
  Future<lm.LyricsResult> getLyrics({
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    bool forceRefresh = false,
    bool wordByWord = true,
    String? videoId,
    String preferredProviderId = 'auto',
    Set<String> excludeProviderIds = const {},
    String? filePath,
    void Function(lm.LyricsResult partial)? onPartialResult,
  }) async => const lm.LyricsResult(
    source: 'TTML',
    isSynced: true,
    lines: [
      lm.LyricLine(
        timeMs: 0,
        durationMs: 5000,
        text: '你好世界',
        transliteration: 'ni hao shi jie',
      ),
      lm.LyricLine(
        timeMs: 5000,
        durationMs: 5000,
        text: '再见',
        transliteration: 'zai jian',
      ),
    ],
  );
}

/// Fake engine: never touches mpv; reports position on demand.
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

  void at(double pos) =>
      onPosition!(Duration(milliseconds: (pos * 1000).round()));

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

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late AppState app;

  setUpAll(prepareEnv);

  setUp(() {
    app = AppState();
    app.clearQueue();
    app.playList(const [
      Track(
        title: '测试歌曲',
        artist: '测试歌手',
        album: '测试专辑',
        cover: '',
        seconds: 200,
      ),
    ]);
  });
  tearDown(() => app.dispose());

  Future<Rect> measureCover(WidgetTester t, Size window) async {
    t.view.physicalSize = window;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(appFor(app));
    app.openNowPlaying(NpTab.lyrics);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.takeException(), isNull);
    final cover = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.byType(Cover),
    );
    expect(cover, findsOneWidget);
    return t.getRect(cover);
  }

  testWidgets('右侧封面随窗口宽高自适应且不侵入左侧歌词区，受限时垂直居中', (t) async {
    final r1280 = await measureCover(t, const Size(1280, 800));
    final r1440 = await measureCover(t, const Size(1440, 900));
    final r1920 = await measureCover(t, const Size(1920, 1080));
    final rNarrowTall = await measureCover(t, const Size(1280, 1200));

    // 随窗口变大而放大，最小窗口下缩小以避开左侧歌词区（x = 820）
    expect(r1280.width, lessThan(r1440.width));
    expect(r1440.width, lessThan(r1920.width));
    expect(r1280.left, greaterThan(820));
    expect(r1440.left, greaterThan(820));
    expect(r1920.left, greaterThan(820));

    // 窄而高的窗口里受宽度限制无法放大，应在右侧区域 [80, H - 110] 内垂直居中
    expect(rNarrowTall.width, closeTo(r1280.width, 1.0));
    const expectedCenterY = 80.0 + (1200.0 - 80.0 - 110.0) / 2;
    expect(rNarrowTall.center.dy, closeTo(expectedCenterY, 2.0));
  });

  testWidgets('intro dims upcoming lyrics, wheel is safe, mini lyric hidden', (
    t,
  ) async {
    final engine = _FakeEngine();
    AppState.engineFactory = () => engine;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    app.sources.add(_LyricsSource());
    app.clearQueue();
    app.playList([
      Track.of(
        const m.Track(
          id: 'song',
          name: '测试歌曲',
          source: 'fake',
          duration: 200000,
        ),
      ),
    ]);
    // Non-local sources defer opening ~300ms on a real timer.
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await _frames(t);
    expect(app.lyricLines, isNotEmpty);
    expect(app.lyricIndex, -1); // position 0 is before the 5s first cue

    AnimatedOpacity miniOpacity() => t.widget<AnimatedOpacity>(
      find
          .descendant(
            of: find.byKey(const ValueKey('lyric')),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    );

    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(appFor(app));
    await _frames(t);
    expect(t.takeException(), isNull);
    // Mini-player lyric stays hidden until the first cue while the underlay is visible.
    expect(miniOpacity().opacity, 0);

    app.openNowPlaying(NpTab.lyrics);
    await _frames(t);
    expect(t.takeException(), isNull);

    // Upcoming first line is dimmed: opacity ~0.5 and scaled to ~0.55.
    final firstLine = find.text('First line');
    expect(firstLine, findsWidgets);
    final opacity = t
        .widget<AnimatedOpacity>(
          find
              .ancestor(of: firstLine, matching: find.byType(AnimatedOpacity))
              .first,
        )
        .opacity;
    expect(opacity, closeTo(0.5, 0.01));
    final scales = t
        .widgetList<Transform>(
          find.ancestor(of: firstLine, matching: find.byType(Transform)),
        )
        .map((w) => w.transform.storage[0])
        .toList();
    expect(scales, isNotEmpty);
    expect(scales.reduce((a, b) => a < b ? a : b), closeTo(0.55, 0.02));

    // Wheel over the lyrics does not throw (anchorRow guards the -1 index).
    await t.sendEventToBinding(
      PointerScrollEvent(
        position: t.getCenter(firstLine),
        scrollDelta: const Offset(0, -40),
      ),
    );
    await _frames(t);
    expect(t.takeException(), isNull);

    // Close Now Playing so the mini-player underlay is visible again, then advance past first cue.
    app.closeNowPlaying();
    await _frames(t);
    expect(miniOpacity().opacity, 0);

    engine.at(6);
    await _frames(t);
    expect(app.lyricIndex, 0);
    expect(miniOpacity().opacity, 1);
    // Flush the debounced player-state save scheduled by the position change.
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('long lyrics build only the visible window and remain scrollable', (
    t,
  ) async {
    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);

    String stamp(int seconds) =>
        '[${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}.00]';
    final lrc = [for (var i = 0; i < 160; i++) '${stamp(i)}Virtual line $i']
        .join('\n');
    app.sources.add(_LyricsSource(lrc));
    app.playList(const [
      Track(
        title: 'Virtualized Lyrics',
        artist: 'Artist',
        album: 'Album',
        cover: '',
        seconds: 240,
        ref: m.Track(
          id: 'virtualized-lyrics',
          name: 'Virtualized Lyrics',
          source: 'fake',
          duration: 240000,
        ),
      ),
    ]);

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
    expect(app.lyricLines, hasLength(160));

    app.openNowPlaying(NpTab.lyrics);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.takeException(), isNull);

    Finder lyricRow(String text) => find.byWidgetPredicate(
      (w) => w is Text && w.style?.fontSize == 40 && w.data == text,
    );
    int builtRows() => t
        .widgetList<Text>(find.byType(Text))
        .where(
          (w) =>
              w.style?.fontSize == 40 &&
              (w.data ?? '').startsWith('Virtual line '),
        )
        .length;
    expect(builtRows(), greaterThan(0));
    expect(builtRows(), lessThan(60));
    expect(lyricRow('Virtual line 100'), findsNothing);
    expect(lyricRow('Virtual line 0'), findsOneWidget);

    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    t.binding.handlePointerEvent(
      pointer.hover(t.getCenter(lyricRow('Virtual line 0'))),
    );
    bool line100InViewport() {
      final line = lyricRow('Virtual line 100');
      if (line.evaluate().isEmpty) return false;
      final y = t.getRect(line).center.dy;
      // The lyrics viewport is below the 232px header and above the bottom bar.
      return y > 240 && y < 790;
    }

    for (var i = 0; i < 60 && !line100InViewport(); i++) {
      t.binding.handlePointerEvent(pointer.scroll(const Offset(0, 50)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(line100InViewport(), isTrue);

    await t.tap(lyricRow('Virtual line 100'));
    for (var i = 0; i < 21; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(app.position, closeTo(100, 0.01));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'long track artist credits stay within left column and ellipsize',
    (t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final artists = [
        for (var i = 1; i <= 25; i++)
          m.Artist(id: 'a$i', name: 'Guest Artist $i'),
      ];
      final track = Track.of(
        m.Track(
          id: 't-many',
          name: '测试多歌手歌曲',
          source: 'nosrc',
          artists: artists,
          duration: 200000,
        ),
      );
      app.playList([track]);

      await t.pumpWidget(appFor(app));
      // Queue tab shows the compact _TrackInfo header at the top of the 780px left column
      app.openNowPlaying(NpTab.queue);
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }

      expect(t.takeException(), isNull);
      final artistText = find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.text(track.artist),
      );
      expect(artistText, findsOneWidget);
      // Left column is positioned at left: 40, width: 780 -> right edge <= 820
      expect(t.getTopRight(artistText).dx, lessThanOrEqualTo(820));
      final paragraph = t.renderObject<RenderParagraph>(artistText);
      expect(paragraph.maxLines, 1);
      expect(paragraph.overflow, TextOverflow.ellipsis);
      expect(paragraph.didExceedMaxLines, isTrue);
    },
  );

  testWidgets('blank LRC cues clear the highlight without adding rows', (
    t,
  ) async {
    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);

    // All tests in test/pages share one prefs.json; restore miniLyric when done.
    final prefsFile = File(p.join(AppState.supportDir(), 'prefs.json'));
    addTearDown(() {
      if (!prefsFile.existsSync()) return;
      final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
      prefs.remove('miniLyric');
      prefsFile.writeAsStringSync(jsonEncode(prefs));
    });

    const before = 'Last line before the break';
    const after = 'First line after the break';
    app.sources.add(
      _LyricsSource(
        '[00:00.00]Opening line\n'
        '[00:05.00]$before\n'
        '[00:10.00]\n'
        '[00:12.00]   \n'
        '[00:15.00]$after\n'
        '[00:20.00]',
      ),
    );
    app.playList(const [
      Track(
        title: 'Interlude',
        artist: 'Artist',
        album: 'Album',
        cover: '',
        seconds: 60,
        ref: m.Track(
          id: 'interlude-1',
          name: 'Interlude',
          source: 'fake',
          duration: 60000,
        ),
      ),
    ]);
    app.miniLyric = true;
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
    expect(app.lyricLines.map((line) => line.text), [
      'Opening line',
      before,
      after,
    ]);

    app.seekTo(9.999);
    expect(app.lyricIndex, 1);
    app.openNowPlaying(NpTab.lyrics);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final beforeText = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text(before),
    );
    AnimatedOpacity rowOpacity() => t.widget<AnimatedOpacity>(
      find
          .ancestor(of: beforeText, matching: find.byType(AnimatedOpacity))
          .first,
    );
    expect(rowOpacity().opacity, 1);
    final anchor = t.getTopLeft(beforeText).dy;

    app.seekTo(10);
    expect(app.lyricIndex, -1);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(rowOpacity().opacity, 0.5);
    expect(t.getTopLeft(beforeText).dy, closeTo(anchor, 0.01));

    app.seekTo(14.999);
    expect(app.lyricIndex, -1);
    app.closeNowPlaying();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final miniLyric = find.byKey(const ValueKey('lyric'));
    expect(
      find.descendant(of: miniLyric, matching: find.text(before)),
      findsNothing,
    );

    app.seekTo(15);
    expect(app.lyricIndex, 2);
    await t.pump();
    expect(
      find.descendant(of: miniLyric, matching: find.text(after)),
      findsOneWidget,
    );
    app.seekTo(20);
    expect(app.lyricIndex, -1);
    await t.pump(const Duration(seconds: 2));
  });

  test('lyricMode and showRomanization persist to prefs.json', () {
    final prefsFile = File(p.join(AppState.supportDir(), 'prefs.json'));
    addTearDown(() {
      if (!prefsFile.existsSync()) return;
      final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
      prefs.remove('showRomanization');
      prefs.remove('lyricMode');
      prefsFile.writeAsStringSync(jsonEncode(prefs));
    });

    app.setShowRomanization(true);
    app.setLyricMode(LyricMode.original);
    var prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
    expect(prefs['showRomanization'], isTrue);
    expect(prefs['lyricMode'], 'original');

    final fresh = AppState();
    addTearDown(fresh.dispose);
    expect(fresh.showRomanization, isTrue);
    expect(fresh.lyricMode, LyricMode.original);

    fresh.setShowRomanization(false);
    fresh.setLyricMode(LyricMode.trans);
    final fresh2 = AppState();
    addTearDown(fresh2.dispose);
    expect(fresh2.showRomanization, isFalse);
    expect(fresh2.lyricMode, LyricMode.trans);
    prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
    expect(prefs['showRomanization'], isFalse);
    expect(prefs['lyricMode'], 'trans');
  });

  testWidgets(
    'romanization renders below the main line; dialog switches mode/toggle',
    (t) async {
      final prefsFile = File(p.join(AppState.supportDir(), 'prefs.json'));
      addTearDown(() {
        if (!prefsFile.existsSync()) return;
        final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
        prefs.remove('showRomanization');
        prefs.remove('lyricMode');
        prefsFile.writeAsStringSync(jsonEncode(prefs));
      });

      AppState.lyricsRepoFactory = () => _RomanRepo();
      addTearDown(() => AppState.lyricsRepoFactory = lr.LyricsRepository.new);
      app.dispose();
      await t.runAsync(() async {
        app = AppState()..clearQueue();
      });
      app.setShowRomanization(false);
      app.setLyricMode(LyricMode.both);
      // Empty plugin-source lyrics so loading falls through to the repo.
      app.sources.add(_LyricsSource(''));
      app.playList([
        Track.of(
          const m.Track(
            id: 'r',
            name: 'Roman',
            source: 'fake',
            duration: 200000,
          ),
        ),
      ]);

      t.view.physicalSize = const Size(1440, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(appFor(app, locale: const Locale('en')));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump(const Duration(milliseconds: 350));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      expect(app.lyricLines.map((l) => l.transliteration).toList(), [
        'ni hao shi jie',
        'zai jian',
      ]);

      app.openNowPlaying(NpTab.lyrics);
      await _frames(t);
      expect(t.takeException(), isNull);
      // Off by default in this test's setup: nothing rendered yet.
      expect(find.text('ni hao shi jie'), findsNothing);

      app.setShowRomanization(true);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      final roman = find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.text('ni hao shi jie'),
      );
      expect(roman, findsOneWidget);
      expect(
        t.widget<Text>(roman).style!.fontSize,
        closeTo(18 * 0.85, 0.01),
      );
      final mainLine = find.descendant(
        of: find.byType(NowPlayingPage),
        matching: find.text('你好世界'),
      );
      expect(mainLine, findsOneWidget);
      expect(t.getTopLeft(roman).dy, greaterThan(t.getTopLeft(mainLine).dy));

      // Translation-only mode hides romanization; Both restores it.
      app.setLyricMode(LyricMode.trans);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(find.text('ni hao shi jie'), findsNothing);
      app.setLyricMode(LyricMode.both);
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(roman, findsOneWidget);

      // The lyrics control dialog: Segmented mode switcher + Toggle row.
      final badge = find.text('TTML');
      expect(badge, findsWidgets);
      await t.tap(badge.first);
      await _frames(t);
      expect(find.text('Lyrics display'), findsOneWidget);
      expect(find.text('Original'), findsOneWidget);
      expect(find.text('Romanization'), findsOneWidget);
      // The dialog now also has the lyric auto-hide toggle (S9).
      expect(find.byType(Toggle), findsNWidgets(2));

      await t.tap(find.text('Translation'));
      await t.pump();
      expect(app.lyricMode, LyricMode.trans);

      await t.tap(find.byType(Toggle).first);
      await t.pump();
      expect(app.showRomanization, isFalse);

      await t.pump(const Duration(seconds: 3));
    },
  );

  List<double> dotAlphas(WidgetTester t) => t
      .widgetList<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('interlude-dots')),
          matching: find.byType(Container),
        ),
      )
      .map((c) => (c.decoration as BoxDecoration).color!.a)
      .toList();

  testWidgets('prelude dots show inside the window without shifting rows', (
    t,
  ) async {
    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    app.sources.add(
      _LyricsSource('[00:08.00]First line\n[00:13.00]Second line'),
    );
    app.playList(const [
      Track(
        title: 'Prelude',
        artist: 'Artist',
        album: 'Album',
        cover: '',
        seconds: 60,
        ref: m.Track(
          id: 'prelude-1',
          name: 'Prelude',
          source: 'fake',
          duration: 60000,
        ),
      ),
    ]);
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
    expect(app.lyricLines, hasLength(2));

    app.openNowPlaying(NpTab.lyrics);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    // Position 0 is before the countdown window (starts at 3.5s).
    expect(find.byKey(const ValueKey('interlude-dots')), findsNothing);
    final rowTop = t.getTopLeft(find.text('First line')).dy;

    // Paused seek into the window: dots appear, frozen while paused.
    // (playList alone leaves playing=true, so pause explicitly.)
    app.pause();
    expect(app.playing, isFalse);
    await t.pump();
    app.seekTo(4);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('interlude-dots')), findsOneWidget);
    expect(app.lyricLines, hasLength(2));
    final frozen = dotAlphas(t);
    expect(frozen, hasLength(3));
    expect(frozen.every((a) => a > 0 && a <= 1), isTrue);
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));
    expect(dotAlphas(t), frozen); // zero clock ticks while paused
    // Rows did not move when the dots appeared.
    expect(t.getTopLeft(find.text('First line')).dy, closeTo(rowTop, 1.0));

    // A paused seek advances the countdown progress.
    app.seekTo(6.5);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(dotAlphas(t), isNot(frozen));

    // Past the first cue the dots are gone and line 0 is singing.
    app.seekTo(9);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('interlude-dots')), findsNothing);
    expect(app.lyricIndex, 0);
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('interlude dots fill the clearAt break without shifting rows', (
    t,
  ) async {
    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    app.sources.add(
      _LyricsSource(
        '[00:00.00]Opening line\n'
        '[00:05.00]Last line before the break\n'
        '[00:10.00]\n'
        '[00:12.00]   \n'
        '[00:15.00]First line after the break\n'
        '[00:20.00]',
      ),
    );
    app.playList(const [
      Track(
        title: 'Interlude Dots',
        artist: 'Artist',
        album: 'Album',
        cover: '',
        seconds: 60,
        ref: m.Track(
          id: 'interlude-dots-1',
          name: 'Interlude Dots',
          source: 'fake',
          duration: 60000,
        ),
      ),
    ]);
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
    app.seekTo(9.999);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    const before = 'Last line before the break';
    final anchorTop = t.getTopLeft(find.text(before)).dy;
    expect(find.byKey(const ValueKey('interlude-dots')), findsNothing);

    // Break reached (10s) but the countdown window opens at 10.5s.
    app.seekTo(10);
    expect(app.lyricIndex, -1);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('interlude-dots')), findsNothing);
    expect(t.getTopLeft(find.text(before)).dy, closeTo(anchorTop, 1.0));

    // Inside the window: dots in the gap, rows unmoved, count unchanged.
    app.seekTo(13);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('interlude-dots')), findsOneWidget);
    expect(app.lyricLines, hasLength(3));
    expect(dotAlphas(t), hasLength(3));
    expect(t.getTopLeft(find.text(before)).dy, closeTo(anchorTop, 1.0));

    // Next line reached: dots gone.
    app.seekTo(15);
    expect(app.lyricIndex, 2);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('interlude-dots')), findsNothing);
    await t.pump(const Duration(seconds: 3));
  });

  test('lyricFont defaults to wide, falls back on unknown, and persists standard', () {
    final prefsFile = File(p.join(AppState.supportDir(), 'prefs.json'));
    addTearDown(() {
      if (!prefsFile.existsSync()) return;
      final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
      prefs.remove('lyricFont');
      prefsFile.writeAsStringSync(jsonEncode(prefs));
    });

    expect(app.lyricFont, LyricFont.wide);

    // Unknown persisted value falls back to wide.
    final currentPrefs = prefsFile.existsSync()
        ? (jsonDecode(prefsFile.readAsStringSync()) as Map<String, Object?>)
        : <String, Object?>{};
    currentPrefs['lyricFont'] = 'nonsense';
    prefsFile.writeAsStringSync(jsonEncode(currentPrefs));
    final fallback = AppState();
    addTearDown(fallback.dispose);
    expect(fallback.lyricFont, LyricFont.wide);

    app.setLyricFont(LyricFont.standard);
    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    expect(reloaded.lyricFont, LyricFont.standard);
  });

  testWidgets('SettingsPage lyricFont picker updates preview and NowPlaying font style', (
    t,
  ) async {
    final prefsFile = File(p.join(AppState.supportDir(), 'prefs.json'));
    addTearDown(() {
      if (!prefsFile.existsSync()) return;
      final prefs = jsonDecode(prefsFile.readAsStringSync()) as Map;
      prefs.remove('lyricFont');
      prefsFile.writeAsStringSync(jsonEncode(prefs));
    });

    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);

    t.view.physicalSize = const Size(1440, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    await t.pumpWidget(
      appFor(app, locale: const Locale('en'), child: const SettingsPage()),
    );
    await _frames(t);

    expect(find.text('Lyric font'), findsOneWidget);
    expect(find.text('Wide Extra Bold (default)'), findsOneWidget);
    final widePreview = t.widget<Text>(find.text('Morning light'));
    expect(widePreview.style?.fontFamily, ts(1, f: F.wide).fontFamily);
    expect(widePreview.style?.fontWeight, FontWeight.w900);

    await t.tap(find.text('Wide Extra Bold (default)'));
    await _frames(t);
    await t.tap(find.text('Standard Semi Bold'));
    await _frames(t);

    expect(app.lyricFont, LyricFont.standard);
    final stdPreview = t.widget<Text>(find.text('Morning light'));
    expect(stdPreview.style?.fontFamily, ts(1, f: F.body).fontFamily);
    expect(stdPreview.style?.fontWeight, FontWeight.w600);

    // Mount NowPlayingPage with synced lyrics and verify main line style flips.
    app.sources.add(_LyricsSource('[00:00.00]Wide or Standard line'));
    app.playList([
      Track.of(
        const m.Track(
          id: 'font-1',
          name: 'Font Check',
          source: 'fake',
          duration: 60000,
        ),
      ),
    ]);
    app.openNowPlaying(NpTab.lyrics);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(appFor(app, locale: const Locale('en')));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 400));

    final npLine = find.descendant(
      of: find.byType(NowPlayingPage),
      matching: find.text('Wide or Standard line'),
    );
    final npText = t.widget<Text>(npLine);
    expect(npText.style?.fontFamily, ts(1, f: F.body).fontFamily);
    expect(npText.style?.fontWeight, FontWeight.w600);

    app.setLyricFont(LyricFont.wide);
    await t.pump(const Duration(milliseconds: 200));
    final npWide = t.widget<Text>(npLine);
    expect(npWide.style?.fontFamily, ts(1, f: F.wide).fontFamily);
    expect(npWide.style?.fontWeight, FontWeight.w900);

    await t.pump(const Duration(seconds: 3));
  });

  testWidgets(
    'fullscreen auto-hides Now Playing top and bottom controls after 3s rest and wakes on pointer activity',
    (t) async {
      const winChannel = MethodChannel('yesplaymusic/window');
      var nativeFullscreen = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(winChannel, (c) async {
            if (c.method == 'state') {
              return {
                'maximized': false,
                'active': true,
                'fullscreen': nativeFullscreen,
              };
            }
            return null;
          });
      addTearDown(() {
        windowFullScreen.value = false;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(winChannel, null);
      });

      Future<void> pushFullscreen(bool on) async {
        nativeFullscreen = on;
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              winChannel.name,
              const StandardMethodCodec().encodeMethodCall(
                MethodCall('state', {
                  'maximized': false,
                  'active': true,
                  'fullscreen': on,
                }),
              ),
              (_) {},
            );
      }

      AppState.engineFactory = _FakeEngine.new;
      addTearDown(() => AppState.engineFactory = AudioEngine.new);

      app.sources.add(_LyricsSource('[00:05.00]Fullscreen line'));
      app.playList([
        Track.of(
          const m.Track(
            id: 'fs-1',
            name: 'Fullscreen Song',
            source: 'fake',
            duration: 60000,
          ),
        ),
      ]);
      app.openNowPlaying(NpTab.lyrics);

      t.view.physicalSize = const Size(1440, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      await t.pumpWidget(appFor(app, locale: const Locale('en')));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump(const Duration(milliseconds: 400));

      double opacityFor(Finder f) {
        final anim = find.ancestor(
          of: f,
          matching: find.byType(AnimatedOpacity),
        );
        return t.widget<AnimatedOpacity>(anim.first).opacity;
      }

      bool ignoredFor(Finder f) {
        final ign = find.ancestor(
          of: f,
          matching: find.byType(IgnorePointer),
        );
        return t.widget<IgnorePointer>(ign.first).ignoring;
      }

      bool excludedSemanticsFor(Finder f) {
        final exc = find.ancestor(
          of: f,
          matching: find.byType(ExcludeSemantics),
        );
        return t.widget<ExcludeSemantics>(exc.first).excluding;
      }

      final topPill = find.text('Now Playing');
      final playCtl = find.byKey(const ValueKey('np-ctl-pause'));

      // Windowed mode: controls stay visible even past 3s.
      await t.pump(const Duration(seconds: 4));
      expect(opacityFor(topPill), 1.0);
      expect(opacityFor(playCtl), 1.0);
      expect(ignoredFor(topPill), isFalse);
      expect(ignoredFor(playCtl), isFalse);

      // Navigate while Shell is alive, then enter fullscreen via platform channel:
      // verifies Shell's lifetime listener survives page switches.
      await pushFullscreen(true);
      await t.pump();
      expect(windowFullScreen.value, isTrue);
      expect(opacityFor(topPill), 1.0);
      expect(opacityFor(playCtl), 1.0);

      // Wait full 3s rest delay + fade duration -> both top & bottom hide & ignore input.
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(milliseconds: 300));
      expect(opacityFor(topPill), 0.0);
      expect(opacityFor(playCtl), 0.0);
      expect(ignoredFor(topPill), isTrue);
      expect(ignoredFor(playCtl), isTrue);
      expect(excludedSemanticsFor(topPill), isTrue);
      expect(excludedSemanticsFor(playCtl), isTrue);

      // Pointer move wakes both top and bottom immediately and restarts timer.
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(200, 200));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(320, 240));
      await t.pump(const Duration(milliseconds: 300));
      expect(opacityFor(topPill), 1.0);
      expect(opacityFor(playCtl), 1.0);
      expect(ignoredFor(topPill), isFalse);
      expect(ignoredFor(playCtl), isFalse);

      // Let timer expire again, then exit fullscreen -> controls restore immediately.
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(milliseconds: 300));
      expect(opacityFor(topPill), 0.0);
      expect(opacityFor(playCtl), 0.0);

      await pushFullscreen(false);
      await t.pump(const Duration(milliseconds: 300));
      expect(windowFullScreen.value, isFalse);
      expect(opacityFor(topPill), 1.0);
      expect(opacityFor(playCtl), 1.0);
      expect(ignoredFor(topPill), isFalse);
      expect(ignoredFor(playCtl), isFalse);

      await t.pump(const Duration(seconds: 4));
      expect(opacityFor(playCtl), 1.0);
    },
  );
}
