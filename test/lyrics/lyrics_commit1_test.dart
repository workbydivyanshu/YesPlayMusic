// Commit 1 (synced-lyrics fixes): state isolation, seek offset, anchor guards,
// and model metadata preservation.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/cache/requests.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/lyrics/lyrics_models.dart' as lm;
import 'package:yesplaymusic/lyrics/lyrics_repository.dart' as lr;
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/lrc.dart' show lineAt;
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';

import '../pages/pages_smoke_test.dart' show prepareEnv;

/// Fake source serving per-id lyrics (LRC text or plugin lines).
class _FakeSource extends Source {
  _FakeSource(this._lyrics);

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

/// Fake multi-source lyrics repo that serves canned results without network I/O.
class _StubLyricsRepo extends lr.LyricsRepository {
  _StubLyricsRepo(this._results)
    : super(
        preferredHeadStart: const Duration(milliseconds: 50),
        raceTotal: const Duration(milliseconds: 200),
      );

  final Map<String, lm.LyricsResult> _results;
  final calls = <String>[];

  @override
  Future<lm.LyricsResult?> fetchFromProvider(
    String providerId, {
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    String? videoId,
  }) async {
    if (providerId != 'apple_music') return null;
    calls.add(title);
    return _results[title];
  }
}

/// Stream-only plugin source: registers the track's source but declares no
/// [Op.lyrics], so lyrics must come from the online repo.
class _StreamOnlySource extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'fake', name: 'fake');
  @override
  final Set<String> ops = {Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');

  @override
  Future<m.Lyrics> lyrics(String id) async => const m.Lyrics();
}

/// Online repo whose [getLyrics] stays in flight until [gate] completes.
class _GatedLyricsRepo extends lr.LyricsRepository {
  final started = Completer<void>();
  final gate = Completer<lm.LyricsResult>();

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
  }) {
    if (!started.isCompleted) started.complete();
    return gate.future;
  }
}

/// Fake engine: never touches mpv.
class _FakeEngine implements PlaybackEngine {
  static _FakeEngine? last;
  _FakeEngine() {
    last = this;
  }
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

Track _track(String id, {int seconds = 200}) => Track.of(
  m.Track(id: id, name: 'Song $id', source: 'fake', duration: seconds * 1000),
);

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 800));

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

  test('lyric state resets across track switch (no bleed)', () async {
    app.sources.add(
      _FakeSource({
        'a': const m.Lyrics(lrc: '[00:01.00]A one\n[00:02.00]A two'),
        'b': const m.Lyrics(lrc: '[00:01.00]B one\n[00:02.00]B two'),
      }),
    );
    app.playList([_track('a')]);
    await _settle();
    expect(app.lyricLines.map((l) => l.text).toList(), ['A one', 'A two']);

    // Seed stale "previous track" state, then switch.
    app.debugSeedLyricsState(
      sourceLabel: 'Apple Music',
      wordSynced: true,
      plain: 'stale plain',
      manualTitle: 'Manual Title',
      manualArtist: 'Manual Artist',
      excludes: {'kugou'},
    );
    app.playList([_track('b')]);

    // The reset runs synchronously inside _sync before its first await.
    final st = app.debugLyricsState;
    expect(st.sourceLabel, '');
    expect(st.wordSynced, isFalse);
    expect(st.plain, '');
    expect(st.manualTitle, '');
    expect(st.manualArtist, '');
    expect(st.excludes, isEmpty);

    await _settle();
    expect(app.lyricLines.map((l) => l.text).toList(), ['B one', 'B two']);
    expect(app.lyricsSourceLabel, '');
    expect(app.lyricsWordSynced, isFalse);
    expect(app.plainLyrics, '');
  });

  test('seekLyric applies currentLyricsOffset and clamps to duration', () async {
    app.sources.add(
      _FakeSource({
        's': const m.Lyrics(lrc: '[00:05.00]five\n[00:10.00]ten'),
      }),
    );
    app.playList([_track('s', seconds: 200)]);
    await _settle();
    expect(app.lyricLines.length, 2);

    app.setLyricsOffset(app.track.key, 1500);
    app.seekLyric(1); // (10000 + 1500) / 1000 = 11.5
    expect(app.position, closeTo(11.5, 0.001));

    app.setLyricsOffset(app.track.key, -20000);
    app.seekLyric(0); // (5000 - 20000) / 1000 = -15 -> clamp 0
    expect(app.position, closeTo(0.0, 0.001));

    app.setLyricsOffset(app.track.key, 300000);
    app.seekLyric(1); // (10000 + 300000) / 1000 = 310 -> clamp 200
    expect(app.position, closeTo(200.0, 0.001));
  });

  test('untimed lyrics (all 0ms) never anchor to a line', () async {
    app.sources.add(
      _FakeSource({
        'u': const m.Lyrics(
          lines: [
            m.LyricLine(start: 0, text: 'u1'),
            m.LyricLine(start: 0, text: 'u2'),
          ],
        ),
      }),
    );
    app.playList([_track('u')]);
    await _settle();
    expect(app.lyricLines.length, 2);

    app.position = 0.5;
    expect(app.lyricAnchorIndex, -1);
    app.position = 100;
    expect(app.lyricAnchorIndex, -1);
  });

  test('duplicate opening cue stays on first line until a later stamp', () async {
    app.sources.add(
      _FakeSource({
        'd': const m.Lyrics(
          lines: [
            m.LyricLine(start: 0, text: 'd0a'),
            m.LyricLine(start: 0, text: 'd0b'),
            m.LyricLine(start: 5000, text: 'd5'),
          ],
        ),
      }),
    );
    app.playList([_track('d')]);
    await _settle();
    expect(app.lyricLines.length, 3);

    app.position = 0.5; // 500ms
    expect(app.lyricAnchorIndex, 0);
    app.position = 4.999;
    expect(app.lyricAnchorIndex, 0);
    app.position = 6;
    expect(app.lyricAnchorIndex, 2);
  });

  test('lineAt mirrors untimed and duplicate-opening guards', () {
    final untimed = [
      const m.LyricLine(start: 0, text: 'a'),
      const m.LyricLine(start: 0, text: 'b'),
    ];
    expect(lineAt(untimed, 0), -1);
    expect(lineAt(untimed, 1000), -1);

    final dup = [
      const m.LyricLine(start: 0, text: 'a'),
      const m.LyricLine(start: 0, text: 'b'),
      const m.LyricLine(start: 5000, text: 'c'),
    ];
    expect(lineAt(dup, 0), 0);
    expect(lineAt(dup, 4999), 0);
    expect(lineAt(dup, 5000), 2);
    expect(lineAt(dup, 99999), 2);
  });

  test('_convertLyricsResult carries duration/words/transliteration/agent', () {
    final r = lm.LyricsResult(
      source: 'Apple Music',
      isWordSynced: true,
      plainLyrics: 'plain text',
      lines: const [
        lm.LyricLine(
          timeMs: 1000,
          durationMs: 2000,
          text: 'hello',
          syllables: [
            lm.LyricSyllable(timeMs: 1000, durationMs: 500, text: 'he'),
            lm.LyricSyllable(timeMs: 1500, durationMs: 500, text: 'llo'),
          ],
          transliteration: 'helo',
          agent: 'v1',
        ),
      ],
    );
    final line = app.debugConvertLyricsResult(r).single;
    expect(line.durationMs, 2000);
    expect(line.endMs, 3000);
    expect(line.transliteration, 'helo');
    expect(line.agent, 'v1');
    expect(line.words.map((w) => w.text).toList(), ['he', 'llo']);
    expect(line.words.first.start, 1000);
    expect(line.words.first.end, 1500);

    final st = app.debugLyricsState;
    expect(st.sourceLabel, 'Apple Music');
    expect(st.wordSynced, isTrue);
    expect(st.plain, 'plain text');
  });

  test('_parseLyrics carries duration/words from plugin lines', () async {
    app.sources.add(
      _FakeSource({
        'p': const m.Lyrics(
          lines: [
            m.LyricLine(
              start: 1000,
              end: 3000,
              text: 'hi',
              words: [
                m.LyricWord(start: 1000, end: 2000, text: 'h'),
                m.LyricWord(start: 2000, end: 3000, text: 'i'),
              ],
            ),
          ],
        ),
      }),
    );
    app.playList([_track('p')]);
    await _settle();

    final line = app.lyricLines.single;
    expect(line.durationMs, 2000);
    expect(line.endMs, 3000);
    expect(line.words.map((w) => w.text).toList(), ['h', 'i']);
    expect(line.words.last.end, 3000);
  });

  test(
    'tapping next loads online lyrics when prefetched queue source has none',
    () async {
      final prevDelay = AppState.prefetchDelay;
      AppState.prefetchDelay = Duration.zero;
      addTearDown(() => AppState.prefetchDelay = prevDelay);

      final stubRepo = _StubLyricsRepo({
        'Song b': const lm.LyricsResult(
          source: 'Apple Music',
          isSynced: true,
          lines: [
            lm.LyricLine(timeMs: 1000, durationMs: 2000, text: 'Online first'),
            lm.LyricLine(timeMs: 4000, durationMs: 2000, text: 'Online second'),
          ],
        ),
      });
      AppState.lyricsRepoFactory = () => stubRepo;
      app.dispose();
      app = AppState()..clearQueue();
      addTearDown(() => AppState.lyricsRepoFactory = lr.LyricsRepository.new);

      app.sources.add(
        _FakeSource({'a': const m.Lyrics(lrc: '[00:00.00]Local A')}),
      );
      final a = _track('a');
      final b = _track('b');
      app.playList([a, b]);
      await _settle();

      // Prefetch populated DataReq.lyrics for queued track `b` with an empty
      // source result while track `a` was playing.
      expect(app.peekData(DataReq.lyrics('fake', 'b')), isNotNull);

      app.next();
      await _settle();

      expect(app.track.key, b.key);
      expect(app.lyricsLoading, isFalse);
      expect(app.hasLyrics, isTrue);
      expect(app.lyricsSourceLabel, 'Apple Music');
      expect(app.lyricLines.map((l) => l.text).toList(), [
        'Online first',
        'Online second',
      ]);
      expect(stubRepo.calls, contains('Song b'));
    },
  );

  test(
    'gapless advance loads online lyrics when cached source lyrics are empty',
    () async {
      final prevDelay = AppState.prefetchDelay;
      AppState.prefetchDelay = Duration.zero;
      addTearDown(() => AppState.prefetchDelay = prevDelay);

      final stubRepo = _StubLyricsRepo({
        'Song b': const lm.LyricsResult(
          source: 'Apple Music',
          isSynced: true,
          lines: [
            lm.LyricLine(timeMs: 1000, durationMs: 2000, text: 'Gapless online'),
          ],
        ),
      });
      AppState.lyricsRepoFactory = () => stubRepo;
      app.dispose();
      app = AppState()..clearQueue();
      addTearDown(() => AppState.lyricsRepoFactory = lr.LyricsRepository.new);

      app.sources.add(
        _FakeSource({'a': const m.Lyrics(lrc: '[00:00.00]Local A')}),
      );
      final a = _track('a');
      final b = _track('b');
      app.playList([a, b]);
      await _settle();

      app.debugSeedLyricsState(
        manualTitle: 'Old Manual',
        manualArtist: 'Old Artist',
        excludes: const {'lrclib'},
      );
      expect(app.peekData(DataReq.lyrics('fake', 'b')), isNotNull);

      _FakeEngine.last!.onAdvanced!(b.key);
      await _settle();

      expect(app.track.key, b.key);
      expect(app.lyricsLoading, isFalse);
      expect(app.hasLyrics, isTrue);
      expect(app.lyricLines.single.text, 'Gapless online');
      expect(app.debugLyricsState.manualTitle, isEmpty);
      expect(app.debugLyricsState.manualArtist, isEmpty);
      expect(app.debugLyricsState.excludes, isEmpty);
    },
  );

  test(
    'lyricsLoading stays true in flight for a stream-only plugin source',
    () async {
      final gated = _GatedLyricsRepo();
      AppState.lyricsRepoFactory = () => gated;
      app.dispose();
      app = AppState()..clearQueue();
      addTearDown(() => AppState.lyricsRepoFactory = lr.LyricsRepository.new);

      app.sources.add(_StreamOnlySource());
      app.playList([_track('s')]);

      // Wait until the online repo request is actually in flight, then the
      // loading flag must hold (this is what keeps _BigInfo from flashing).
      await gated.started.future.timeout(const Duration(seconds: 10));
      expect(app.lyricsLoading, isTrue);

      gated.gate.complete(
        const lm.LyricsResult(
          source: 'Apple Music',
          isSynced: true,
          lines: [
            lm.LyricLine(timeMs: 1000, durationMs: 2000, text: 'Online first'),
            lm.LyricLine(timeMs: 4000, durationMs: 2000, text: 'Online second'),
          ],
        ),
      );
      await _settle();

      expect(app.lyricsLoading, isFalse);
      expect(app.lyricLines.map((l) => l.text).toList(), [
        'Online first',
        'Online second',
      ]);
    },
  );
}
