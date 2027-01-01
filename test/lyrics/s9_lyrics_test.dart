import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/lyrics/lyrics_models.dart' show parseTtml;
import 'package:yesplaymusic/lyrics/lyrics_models.dart' as lm;
import 'package:yesplaymusic/lyrics/lyrics_providers.dart';
import 'package:yesplaymusic/lyrics/lyrics_repository.dart' as lr;
import 'package:yesplaymusic/lyrics/lyrics_share_card.dart';
import 'package:yesplaymusic/lyrics/lyrics_translation.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/misc.dart' show toast;

class _StreamOnlySource extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'local', name: 'local');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
  @override
  Future<m.Lyrics> lyrics(String id) async => const m.Lyrics();
}

class _StubRepo extends lr.LyricsRepository {
  _StubRepo(this.result)
    : super(
        preferredHeadStart: const Duration(milliseconds: 30),
        raceTotal: const Duration(milliseconds: 120),
      );
  final lm.LyricsResult result;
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
    calls.add(providerId);
    return result;
  }
}

class _RecordingRepo extends lr.LyricsRepository {
  _RecordingRepo({super.extraProviderIds})
    : super(
        preferredHeadStart: const Duration(milliseconds: 15),
        raceTotal: const Duration(milliseconds: 60),
      );
  final attempted = <String>[];

  @override
  Future<lm.LyricsResult?> fetchFromProvider(
    String providerId, {
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    String? videoId,
  }) async {
    attempted.add(providerId);
    return null;
  }
}

class _Engine implements PlaybackEngine {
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
  void Function(String key)? onAdvanced;
  @override
  void Function()? onAudioDevicesChanged;
  @override
  String? queuedKey;
  @override
  Duration get duration => Duration.zero;
  @override
  Future<void> open(
    m.AudioStream s, {
    required String key,
    bool play = true,
    Duration? start,
    String rg = 'no',
    double gainDb = 0,
  }) async {}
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
  Future<void> setRate(double rate) async {}
  @override
  Future<List<({String id, String name})>> audioDevices() async => const [];
  @override
  Future<void> setAudioDevice(String deviceId) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration d) async {}
  @override
  Future<Duration> readDuration() async => duration;
  @override
  Future<void> setVolume(double v) async {}
  @override
  Future<void> setFade(double f) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 200; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('condition not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    toast.value = null;
    final prefs = File(
      '${AppState.supportDir()}/prefs.json',
    );
    if (prefs.existsSync()) prefs.deleteSync();
  });
  tearDown(() {
    AppState.lyricsRepoFactory = lr.LyricsRepository.new;
    AppState.engineFactory = AudioEngine.new;
    AppState.lyricsTranslatorOverride = null;
    toast.value = null;
  });

  group('Genius fixtures (live sample structure, sanitized text)', () {
    test('search JSON picks song hits and lyrics HTML extracts lines', () async {
      final search = File(
        'test/lyrics/fixtures/genius_search_s9.json',
      ).readAsStringSync();
      final hits = parseGeniusSearch(search);
      expect(hits, hasLength(1));
      expect(hits.single.title, 'Sample Song');
      expect(hits.single.artist, 'Sample Artist');
      expect(hits.single.url, contains('genius.com'));

      final html = File(
        'test/lyrics/fixtures/genius_lyrics_s9.html',
      ).readAsStringSync();
      final text = parseGeniusLyricsHtml(html);
      expect(
        text.split('\n'),
        [
          '[Verse 1]',
          'First sample line with italic',
          'Second sample line & more',
          'Third sample line',
          "Fourth sample line 'quoted'",
        ],
      );

      final result = await fetchGenius(
        title: 'Sample Song',
        artist: 'Sample Artist',
        httpGet: (url, {query, headers}) async =>
            url.contains('api/search') ? search : html,
      );
      expect(result, isNotNull);
      expect(result!.isSynced, isFalse);
      expect(result.source, 'Genius');
      expect(result.plainLyrics, contains('Third sample line'));
    });

    test('rejects mismatched title/artist and empty HTML', () async {
      final search = File(
        'test/lyrics/fixtures/genius_search_s9.json',
      ).readAsStringSync();
      expect(
        await fetchGenius(
          title: 'Different Song',
          artist: 'Sample Artist',
          httpGet: (url, {query, headers}) async => search,
        ),
        isNull,
      );
      expect(
        await fetchGenius(
          title: 'Sample Song',
          artist: 'Other Artist',
          httpGet: (url, {query, headers}) async => search,
        ),
        isNull,
      );
    });
  });

  group('BiniLyrics fixtures (probed host lyrics-api.binimum.org)', () {
    test('search result + TTML document parse into word-sync result', () async {
      final searchJson = jsonDecode(
        File('test/lyrics/fixtures/bini_search_s9.json').readAsStringSync(),
      );
      final ttml = File(
        'test/lyrics/fixtures/bini_sample_s9.ttml',
      ).readAsStringSync();
      String? requestedUrl;
      final result = await fetchBiniLyrics(
        title: 'Sample Song',
        artist: 'Sample Artist',
        durationSeconds: 213,
        httpGetJson: (url, {query, headers}) async {
          requestedUrl = url;
          return searchJson;
        },
        fetchLines: (hit) async => parseTtml(ttml),
      );
      expect(requestedUrl, biniLyricsBase);
      expect(result, isNotNull);
      expect(result!.isSynced, isTrue);
      expect(result.isWordSynced, isTrue);
      expect(result.source, 'BiniLyrics (Word-Sync)');
      expect(result.lines.map((l) => l.text), ['First line', 'Second line']);
    });
  });

  group('translation helper', () {
    test('preserves timestamps and clears word syllables; failure -> null', () async {
      final lines = [
        const LyricLine('Hello', '', 1000, 3000, 2000, [
          m.LyricWord(start: 1000, end: 2000, text: 'Hello'),
        ]),
        const LyricLine('World', '', 4000, null, 1500, []),
      ];
      final translated = await translateLyricLines(
        lines,
        targetLang: 'zh-CN',
        translateLine: (line, lang) async => '[$lang] $line',
      );
      expect(translated, isNotNull);
      expect(translated!.map((l) => l.text), ['Hello', 'World']);
      expect(translated.map((l) => l.trans), [
        '[zh-CN] Hello',
        '[zh-CN] World',
      ]);
      expect(translated.map((l) => l.start), [1000, 4000]);
      expect(translated.first.durationMs, 2000);
      expect(translated.first.clearAt, 3000);
      expect(translated.every((l) => l.words.isEmpty), isTrue);

      expect(
        await translateLyricLines(
          lines,
          targetLang: 'ja',
          translateLine: (line, lang) async => null,
        ),
        isNull,
      );
    });

    test('target language codes map app languages', () {
      expect(lyricsTranslationTargets, contains('zh-CN'));
      expect(lyricsTranslationTargets, contains('en'));
      expect(lyricsTranslationCodeForAppLang('zh'), 'zh-CN');
      expect(lyricsTranslationCodeForAppLang('zh_Hant'), 'zh-TW');
      expect(lyricsTranslationCodeForAppLang('ja'), 'ja');
      expect(lyricsTranslationCodeForAppLang('unknown'), 'en');
      expect(lyricsTranslationLabel('zh-CN'), '简体中文');
    });
  });

  group('share card', () {
    test('file name uses 8-hex stable hash and no path separators', () {
      final name = lyricShareFileName('/home/user/Music/song with slash.flac');
      expect(name, matches(RegExp(r'^YesPlayMusic-lyric-[0-9a-f]{8}\.png$')));
      expect(name, isNot(contains('/')));
      expect(name, isNot(contains('\\')));
      expect(
        lyricShareFileName('/home/user/Music/song with slash.flac'),
        name,
      );
      expect(lyricShareFileName('other'), isNot(name));
    });

    test('renders a 1200x630 PNG', () async {
      final bytes = await renderLyricShareCard(
        currentLine: 'Current lyric line',
        nextLine: 'Next lyric line',
        title: 'Title',
        artist: 'Artist',
        album: 'Album',
        seed: const Color(0xFF345678),
      );
      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(100));
      expect(bytes.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
    });
  });

  test('repository opts into extra providers only when configured', () async {
    final base = _RecordingRepo();
    await base.getLyrics(title: 'T', artist: 'A', wordByWord: true);
    expect(base.attempted, isNot(contains(geniusProviderId)));
    expect(base.attempted, isNot(contains(biniLyricsProviderId)));
    expect(
      base.attempted,
      containsAll([
        'lrc_red',
        'apple_music',
        'better_lyrics',
        'kugou',
        'lyrics_plus',
        'unison',
        'lrclib',
      ]),
    );

    final extra = _RecordingRepo(extraProviderIds: {geniusProviderId});
    await extra.getLyrics(title: 'T', artist: 'A', wordByWord: true);
    expect(extra.attempted, contains(geniusProviderId));
    expect(extra.attempted, isNot(contains(biniLyricsProviderId)));
  });

  test('opt-in provider toggles default OFF and persist', () {
    final app = AppState();
    addTearDown(app.dispose);
    expect(app.extraLyricsProviderEnabled(geniusProviderId), isFalse);
    expect(app.extraLyricsProviderEnabled(biniLyricsProviderId), isFalse);
    app.setExtraLyricsProvider(geniusProviderId, true);
    app.setExtraLyricsProvider('megalobiz', true); // ignored (dropped)
    final prefs = jsonDecode(
      File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
    ) as Map;
    expect(prefs['lyricsExtraProviders'], [geniusProviderId]);
    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.extraLyricsProviderEnabled(geniusProviderId), isTrue);
    expect(restarted.extraLyricsProviderEnabled(biniLyricsProviderId), isFalse);
  });

  test('translation applies per line, degrades word-sync, caches, fails soft', () async {
    final stub = _StubRepo(
      const lm.LyricsResult(
        source: 'Apple Music',
        isSynced: true,
        isWordSynced: true,
        lines: [
          lm.LyricLine(
            timeMs: 1000,
            durationMs: 3000,
            text: 'Line one',
            syllables: [
              lm.LyricSyllable(timeMs: 1000, durationMs: 1500, text: 'Line '),
              lm.LyricSyllable(timeMs: 2500, durationMs: 1500, text: 'one'),
            ],
          ),
          lm.LyricLine(timeMs: 5000, durationMs: 2000, text: 'Line two'),
        ],
        plainLyrics: 'Line one\nLine two',
      ),
    );
    AppState.lyricsRepoFactory = () => stub;
    AppState.engineFactory = () => _Engine();
    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_StreamOnlySource());
    app.clearQueue();
    app.playList([
      Track.of(
        const m.Track(
          id: 'song',
          name: 'Song',
          source: 'local',
          duration: 30000,
        ),
      ),
    ]);
    await _until(() => app.hasLyrics && app.lyricLines.length == 2);
    expect(app.lyricsWordSynced, isTrue);
    expect(app.lyricLines.first.words, isNotEmpty);
    expect(app.lyricsTranslation, isFalse);

    final calls = <String>[];
    AppState.lyricsTranslatorOverride = (lines, lang) async {
      calls.add(lang);
      return [
        for (final l in lines)
          LyricLine(
            l.text,
            'T:$lang:${l.text}',
            l.start,
            l.clearAt,
            l.durationMs,
            const [],
            l.transliteration,
            l.agent,
          ),
      ];
    };

    app.setLyricsTranslation(true);
    await _until(() => app.lyricLines.first.trans.isNotEmpty);
    expect(calls, ['en']);
    expect(app.lyricLines.map((l) => l.trans), [
      'T:en:Line one',
      'T:en:Line two',
    ]);
    expect(app.lyricLines.map((l) => l.start), [1000, 5000]);
    expect(app.lyricLines.every((l) => l.words.isEmpty), isTrue);
    expect(app.lyricsWordSynced, isFalse);

    // Toggle off restores original lines; toggling on reuses the cache.
    app.setLyricsTranslation(false);
    expect(app.lyricLines.first.trans, isEmpty);
    app.setLyricsTranslation(true);
    await _until(() => app.lyricLines.first.trans.isNotEmpty);
    expect(calls, ['en']);

    // Changing target language re-translates.
    app.setLyricsTranslationLang('ja');
    await _until(() => app.lyricLines.first.trans.contains('ja'));
    expect(calls, ['en', 'ja']);

    // Failure keeps original lines and shows the failure toast once.
    AppState.lyricsTranslatorOverride = (lines, lang) async => null;
    app.setLyricsTranslationLang('de');
    await _until(() => toast.value == L.lyricsTranslationFailed);
    expect(app.lyricLines.first.trans, isEmpty);
    expect(app.lyricLines.map((l) => l.text), ['Line one', 'Line two']);
    expect(app.lyricsWordSynced, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    app.setLyricsTranslation(false);
    await _until(() => app.lyricsWordSynced);
    app.clearQueue();
  });

  test('lyric text scale clamps/steps/persists; auto-hide pref persists', () {
    final app = AppState();
    addTearDown(app.dispose);
    expect(app.lyricTextScale, 1.0);
    expect(app.lyricAutoHide, isFalse);
    app.setLyricTextScale(0.7);
    expect(app.lyricTextScale, 0.8);
    app.setLyricTextScale(1.23);
    expect(app.lyricTextScale, 1.2);
    app.setLyricTextScale(9);
    expect(app.lyricTextScale, 1.6);
    app.setLyricTextScale(1.0);
    app.setLyricAutoHide(true);
    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.lyricTextScale, 1.0);
    expect(restarted.lyricAutoHide, isTrue);
    final prefs = jsonDecode(
      File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
    ) as Map;
    expect(prefs['lyricTextScale'], 1.0);
    expect(prefs['lyricAutoHide'], true);
  });
}
