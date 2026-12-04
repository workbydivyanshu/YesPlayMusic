// Commit 4 (provider & matching upgrades): diacritic/punctuation folding,
// title/artist cleaning, language-aware version gating, Lrc.Red exact-fold
// scoring, word-vs-plain cache TTL, and the LyricsPlus/Unison parsers.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/lyrics/lyrics_models.dart';
import 'package:yesplaymusic/lyrics/lyrics_providers.dart';
import 'package:yesplaymusic/lyrics/lyrics_repository.dart';

/// Repository stub that returns [result] only for [matchId] and counts
/// fetches, so cache hits vs revalidation are observable offline.
class _StubRepo extends LyricsRepository {
  _StubRepo({
    required this.matchId,
    required this.result,
    required this.onFetch,
    super.wordSyncedTtl,
    super.lineSyncedTtl,
    super.now,
  });

  final String matchId;
  final LyricsResult result;
  final void Function() onFetch;

  @override
  Future<LyricsResult?> fetchFromProvider(
    String providerId, {
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    String? videoId,
  }) async {
    if (providerId != matchId) return null;
    onFetch();
    return result;
  }
}

void main() {
  group('diacritic / punctuation folding', () {
    test('foldLatinDiacritics strips Latin accents', () {
      expect(foldLatinDiacritics('Café'), 'Cafe');
      expect(foldLatinDiacritics('Beyoncé'), 'Beyonce');
      expect(foldLatinDiacritics('Sigur Rós'), 'Sigur Ros');
      // Non-Latin scripts pass through untouched.
      expect(foldLatinDiacritics('नमस्ते'), 'नमस्ते');
    });

    test('lyricsExactFoldTitle folds case, accents and punctuation', () {
      expect(lyricsExactFoldTitle('Café: Live!'),
          lyricsExactFoldTitle('cafe live'));
      expect(foldLyricsPunctuation('Song — Part 2'), 'Song Part 2');
    });
  });

  group('cleanSongTitle', () {
    test('strips a leading bracket tag', () {
      expect(cleanSongTitle('[Chorus] Song'), 'Song');
      expect(cleanSongTitle('(Intro) Song'), 'Song');
    });
    test('strips a trailing pipe tail', () {
      expect(cleanSongTitle('Song | Live at Wembley'), 'Song');
      expect(cleanSongTitle('[Intro] Song | Live at Wembley'), 'Song');
    });
    test('strips (from "...") provenance', () {
      expect(cleanSongTitle('Song (from "The Movie")'), 'Song');
    });
    test('strips packaging / remaster tags', () {
      expect(cleanSongTitle('Song (Deluxe Edition)'), 'Song');
      expect(cleanSongTitle('Song [2011 Remaster]'), 'Song');
    });
    test('keeps an ordinary title', () {
      expect(cleanSongTitle('Song'), 'Song');
    });
  });

  group('lyricsSameVersion language / version gating', () {
    test('matching tags pass', () {
      expect(lyricsSameVersion('Song (Live)', 'Song (Live)'), isTrue);
      expect(lyricsSameVersion('Song (English)', 'Song (English)'), isTrue);
    });
    test('untagged titles stay backward compatible', () {
      expect(lyricsSameVersion('Song', 'Song'), isTrue);
    });
    test('version mismatch rejects', () {
      expect(lyricsSameVersion('Song', 'Song (Live)'), isFalse);
    });
    test('language mismatch rejects', () {
      expect(lyricsSameVersion('Song (English)', 'Song (Spanish)'), isFalse);
    });
    test('allowCrossLanguage overrides the language gate', () {
      expect(
        lyricsSameVersion('Song (English)', 'Song (Spanish)',
            allowCrossLanguage: true),
        isTrue,
      );
    });
  });

  group('selectLrcRedBest exact-fold scoring', () {
    test('accent-only title difference still matches', () {
      final hits = [
        const LrcRedHit(trackName: 'Café', artistName: 'Cafe'),
      ];
      final best = selectLrcRedBest(
        hits,
        title: 'Cafe',
        artist: 'Cafe',
      );
      expect(best, isNotNull);
      expect(best!.trackName, 'Café');
    });
  });

  group('LyricsPlus KPoe parser (fixtures)', () {
    test('parses syllabus syllables, transliteration and agent', () {
      final raw = File(
        'test/lyrics/fixtures/lyricsplus_kpoe.json',
      ).readAsStringSync();
      final lines = parseLyricsPlusDocument(raw);
      expect(lines, isNotNull);
      expect(lines, hasLength(3));

      final first = lines!.first;
      expect(first.text, contains('Hello'));
      expect(first.hasSyllables, isTrue);
      expect(first.syllables, hasLength(2));
      expect(first.transliteration, contains('Hello'));

      // oppositeTurn marks the second line as the v2 vocalist.
      expect(lines[1].agent, 'v2');
      expect(lines[1].transliteration, 'deuxieme ligne');
      expect(lines[1].hasSyllables, isFalse);

      // element.songPart == 'v2' also marks the agent.
      expect(lines[2].agent, 'v2');
      expect(lines[2].syllables, hasLength(2));
    });

    test('trailing-space token keeps words separate', () {
      const raw = '''
{
  "lyrics": [
    {
      "time": 1000,
      "duration": 1000,
      "text": "lo world",
      "syllabus": [
        { "time": 1000, "duration": 500, "text": "lo " },
        { "time": 1500, "duration": 500, "text": "world" }
      ]
    }
  ]
}
''';
      final lines = parseLyricsPlusDocument(raw);
      expect(lines, isNotNull);
      expect(lines, hasLength(1));
      expect(lines!.first.syllables.map((s) => s.text).toList(),
          ['lo', 'world']);
    });
  });

  group('Unison envelope parser (fixtures)', () {
    test('parses a matching track/artist envelope', () {
      final raw = File(
        'test/lyrics/fixtures/unison_valid.json',
      ).readAsStringSync();
      final lines = parseUnisonDocument(
        raw,
        title: 'Hello Song',
        artist: 'Hello Artist',
      );
      expect(lines, isNotNull);
      expect(lines, hasLength(2));
      expect(lines!.first.text, contains('Hello'));
      expect(lines.first.hasSyllables, isTrue);
    });

    test('rejects a mismatched track title', () {
      final raw = File(
        'test/lyrics/fixtures/unison_wrong_track.json',
      ).readAsStringSync();
      final lines = parseUnisonDocument(
        raw,
        title: 'Hello Song',
        artist: 'Hello Artist',
      );
      expect(lines, isNull);
    });

    test('rejects a mismatched artist', () {
      final raw = File(
        'test/lyrics/fixtures/unison_wrong_artist.json',
      ).readAsStringSync();
      final lines = parseUnisonDocument(
        raw,
        title: 'Hello Song',
        artist: 'Hello Artist',
      );
      expect(lines, isNull);
    });

    test('rejects syncType plain', () {
      final raw = File(
        'test/lyrics/fixtures/unison_plain.json',
      ).readAsStringSync();
      final lines = parseUnisonDocument(
        raw,
        title: 'Hello Song',
        artist: 'Hello Artist',
      );
      expect(lines, isNull);
    });

    test('rejects success:false', () {
      final raw = File(
        'test/lyrics/fixtures/unison_success_false.json',
      ).readAsStringSync();
      final lines = parseUnisonDocument(
        raw,
        title: 'Hello Song',
        artist: 'Hello Artist',
      );
      expect(lines, isNull);
    });
  });

  group('cache TTL policy', () {
    test('word-synced entry survives past the plain/line TTL', () async {
      var now = DateTime(2026, 1, 1);
      var calls = 0;
      final repo = _StubRepo(
        matchId: 'lrc_red',
        result: const LyricsResult(
          lines: [LyricLine(timeMs: 0, text: 'a')],
          isSynced: true,
          isWordSynced: true,
          source: 'Lrc.Red (Word-Sync)',
        ),
        onFetch: () => calls++,
        wordSyncedTtl: const Duration(hours: 24),
        lineSyncedTtl: const Duration(minutes: 30),
        now: () => now,
      );

      await repo.getLyrics(
          title: 'T', artist: 'A', preferredProviderId: 'lrc_red');
      expect(calls, 1);

      // Past the line TTL but well within the word TTL: still cached.
      now = now.add(const Duration(minutes: 45));
      await repo.getLyrics(
          title: 'T', artist: 'A', preferredProviderId: 'lrc_red');
      expect(calls, 1);
    });

    test('plain entry expires and revalidates after the line TTL', () async {
      var now = DateTime(2026, 1, 1);
      var calls = 0;
      final repo = _StubRepo(
        matchId: 'lrclib',
        result: const LyricsResult(
          lines: [LyricLine(timeMs: 0, text: 'plain')],
          source: 'lrclib',
        ),
        onFetch: () => calls++,
        wordSyncedTtl: const Duration(hours: 24),
        lineSyncedTtl: const Duration(minutes: 30),
        now: () => now,
      );

      await repo.getLyrics(
          title: 'T', artist: 'A', preferredProviderId: 'lrclib');
      expect(calls, 1);

      // Past the line TTL: the plain entry is dropped and refetched.
      now = now.add(const Duration(minutes: 45));
      await repo.getLyrics(
          title: 'T', artist: 'A', preferredProviderId: 'lrclib');
      expect(calls, 2);
    });
  });
}
