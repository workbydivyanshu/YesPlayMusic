import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'lyrics_models.dart';
import 'lyrics_providers.dart';

/// Lyrics orchestrator with Apple Music lyrics via Lyrically.
///
/// Ported from Kotlin LastWave `LyricsRepository.kt`:
/// - in-memory cache (word-synced entries preferred)
/// - always fetch Apple Music via lyrics.paxsenix.org (Lyrically) so
///   the correct lyrics win even when karaoke word-by-word is off;
///   `wordByWord` only controls syllable timings vs line display
/// - LRCLIB is the fallback when Lyrically has no match
/// - LRCLIB tiers: instrumental → synced LRC → plain → empty
String cleanSongTitle(String title) {
  var t = title;
  // Leading bracket/paren tag: "[Intro] Song", "(Chorus) Song".
  t = t.replaceFirst(RegExp(r'^\s*[\[\(][^\)\]]*[\]\)]\s*'), '');
  // Trailing "| ..." pipe tail: "Song | Live at Wembley".
  t = t.replaceFirst(RegExp(r'\s*\|.*$'), '');
  // Provenance '(from "Movie")' / "(from 'Movie')" tags.
  t = t.replaceAll(
    RegExp(
      r'\s*\(\s*from\s+[\x22\u201c\u2018\x27].*?[\x22\u201d\u2019\x27]\s*\)',
      caseSensitive: false,
    ),
    '',
  );
  t = t.replaceAll(
    RegExp(
      r'\s*\([^)]*(?:official|video|audio|remaster|deluxe|bonus|expanded|'
      r'anniversary|reissue|edition|compilation|feat|ft\.|live|version|edit|'
      r'visualizer|lyrics?)[^)]*\)',
      caseSensitive: false,
    ),
    '',
  );
  t = t.replaceAll(
    RegExp(
      r'\s*\[[^\]]*(?:official|video|audio|remaster|deluxe|bonus|expanded|'
      r'anniversary|reissue|edition|compilation|feat|ft\.|live|version|edit|'
      r'visualizer|lyrics?)[^\]]*\]',
      caseSensitive: false,
    ),
    '',
  );
  t = t.replaceAll(
    RegExp(
      r'\s*-\s*(?:official|video|audio|remaster|live|remastered|lyrics?).*$',
      caseSensitive: false,
    ),
    '',
  );
  t = t.replaceAll(RegExp(r'[\s\-–—]+$'), '').trim();
  return t.isNotEmpty ? t : title;
}

String cleanSongArtist(String artist) {
  var a = artist;
  // Leading bracket/paren tag and a trailing "| ..." pipe tail.
  a = a.replaceFirst(RegExp(r'^\s*[\[\(][^\)\]]*[\]\)]\s*'), '');
  a = a.replaceFirst(RegExp(r'\s*\|.*$'), '');
  a = a.replaceAll(RegExp(r'\s*-\s*Topic$', caseSensitive: false), '');
  a = a.replaceAll(
    RegExp(r'\s*(?:feat\.|ft\.|featuring).*$', caseSensitive: false),
    '',
  );
  return a.trim().isNotEmpty ? a.trim() : artist;
}

/// Drop featuring clauses, bracketed noise, and punctuation so "ALL CAPS"
/// and "All Caps [Official Audio]" compare equal.
String normalizeLyricsTitle(String s) {
  var t = s.toLowerCase();
  t = t.replaceAll(RegExp(r'\$(?=\d)'), '');
  t = t.replaceAll(r'$', 's');
  t = t.replaceAll(RegExp(r'\[[^\]]*\]'), ' ');
  t = t.replaceAll(RegExp(r'\b(?:feat\.?|ft\.?|featuring)\b.*$'), ' ');
  t = t.replaceAll(RegExp(r'\(\s*\)'), ' ');
  t = t.replaceAll(RegExp(r'[\(\[]\s*$'), ' ');
  t = t.replaceAll(RegExp(r'[‘’`]'), "'");
  t = t.replaceAll(RegExp(r"[^\w\s()'&]"), ' ');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t;
}

String _lyricsCoreTitle(String normalized) {
  return normalized
      .replaceAll(RegExp(r'\s*[\(\[].*?[\)\]]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// True only when [query] and [candidate] are the same song title.
/// Substring matches ("All Caps" ⊂ "Scene Three"? no; "All" ⊂ "All Caps"?
/// also no) are rejected so a different track cannot steal lyrics.
bool lyricsTitlesMatch(String query, String candidate) {
  final q = normalizeLyricsTitle(query);
  final c = normalizeLyricsTitle(candidate);
  if (q.isEmpty || c.isEmpty) return false;
  if (q == c) return true;
  final qCore = _lyricsCoreTitle(q);
  final cCore = _lyricsCoreTitle(c);
  if (qCore.isEmpty || cCore.isEmpty || qCore != cCore) return false;
  final qExtra = q.replaceAll(qCore, '').trim();
  final cExtra = c.replaceAll(cCore, '').trim();
  // Query named a specific cut the candidate does not have
  // ("Song (Interlude)" must not match "Song").
  if (qExtra.isNotEmpty && cExtra.isEmpty) return false;
  if (qExtra.isNotEmpty && cExtra.isNotEmpty && qExtra != cExtra) {
    return false;
  }
  return true;
}

String _normalizeLyricsArtist(String s) {
  var v = s.toLowerCase();
  v = v.replaceAll(RegExp(r'\$(?=\d)'), '');
  v = v.replaceAll(r'$', 's');
  return v;
}

/// Artists match when equal, or the shorter name is a full token in the
/// longer billing ("Madvillain" in "Madvillain & MF DOOM").
bool lyricsArtistsMatch(String query, String candidate) {
  final q = _normalizeLyricsArtist(cleanSongArtist(query)).trim();
  final c = _normalizeLyricsArtist(cleanSongArtist(candidate)).trim();
  if (q.isEmpty || c.isEmpty) return false;
  if (q == c) return true;
  final shorter = q.length <= c.length ? q : c;
  final longer = q.length <= c.length ? c : q;
  if (shorter.length < 2) return false;
  return RegExp('(^|[\\s&/,;+])${RegExp.escape(shorter)}(\$|[\\s&/,;+])')
      .hasMatch(longer);
}

bool lyricsIsAlternateRecording(String title, {String album = ''}) {
  final blob = '${title.toLowerCase()} ${album.toLowerCase()}';
  const alt = [
    'instrumental',
    'karaoke',
    'a cappella',
    'acapella',
    'minus one',
    'backing track',
  ];
  return alt.any(blob.contains);
}

bool lyricsDurationPlausible(int? querySeconds, num? candidateSeconds) {
  if (querySeconds == null || querySeconds <= 0) return true;
  if (candidateSeconds == null) return true;
  final candidate = candidateSeconds.round();
  if (candidate <= 0) return true;
  final diff = (candidate - querySeconds).abs();
  if (diff <= 12) return true;
  return diff / querySeconds <= 0.2;
}

int lyricsUniqueLineCount(LyricsResult result) {
  final seen = <String>{};
  void add(String raw) {
    final n = normalizeLyricsTitle(raw);
    if (n.isNotEmpty) seen.add(n);
  }

  for (final line in result.lines) {
    add(line.text);
  }
  if (seen.isEmpty) {
    for (final line in result.plainLyrics.split('\n')) {
      add(line);
    }
  }
  return seen.length;
}

int _lyricsNonEmptyLineCount(LyricsResult result) {
  final fromLines = result.lines.where((l) => l.text.trim().isNotEmpty).length;
  if (fromLines > 0) return fromLines;
  return result.plainLyrics
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .length;
}

/// Sample-hook / beat-only transcripts loop the same 4–8 lines. Real verses
/// do not. Used so "Overdue" does not keep Annie's "Anthonio" sample.
bool lyricsLooksLikeThinLoop(LyricsResult result) {
  if (result.isInstrumental) return false;
  final unique = lyricsUniqueLineCount(result);
  final total = _lyricsNonEmptyLineCount(result);
  if (total < 10) return false;
  return unique <= 8 && unique / total <= 0.45;
}

bool lyricsLooksLikePlaceholder(LyricsResult result) {
  final texts = <String>[
    for (final line in result.lines)
      if (line.text.trim().isNotEmpty) line.text.trim().toLowerCase(),
  ];
  if (texts.isEmpty) {
    texts.addAll(
      result.plainLyrics
          .split('\n')
          .map((l) => l.trim().toLowerCase())
          .where((l) => l.isNotEmpty),
    );
  }
  if (texts.isEmpty) return false;
  bool marker(String t) =>
      t == 'instrumental' ||
      t == '[instrumental]' ||
      t == '(instrumental)' ||
      t == '♪' ||
      t == '♫';
  return texts.every(marker);
}

/// True when a distinctive title actually appears in the lyric text.
/// Short/generic titles are skipped so they cannot veto a real match.
bool lyricsMentionsTitle(String title, LyricsResult result) {
  final core = _lyricsCoreTitle(normalizeLyricsTitle(cleanSongTitle(title)));
  if (core.length < 6) return false;
  if (RegExp(r'^(intro|outro|interlude|untitled|instrumental)$')
      .hasMatch(core)) {
    return false;
  }
  final blob = normalizeLyricsTitle(
    '${result.lines.map((l) => l.text).join(' ')} ${result.plainLyrics}',
  );
  return blob.contains(core);
}

/// Keep Lyrically/Apple text when word-by-word karaoke is off; drop
/// per-syllable timings so the UI stays line-synced.
LyricsResult lyricsForDisplayMode(
  LyricsResult result, {
  required bool wordByWord,
}) {
  if (wordByWord || !result.isWordSynced) return result;
  return LyricsResult(
    lines: [
      for (final line in result.lines)
        LyricLine(
          timeMs: line.timeMs,
          durationMs: line.durationMs,
          text: line.text,
          transliteration: line.transliteration,
        ),
    ],
    isSynced: result.isSynced,
    isWordSynced: false,
    plainLyrics: result.plainLyrics,
    isInstrumental: result.isInstrumental,
    source: result.source,
  );
}

/// One cache entry with its own time-to-live, so word-synced and
/// plain/line-synced lyrics can expire on different schedules.
class _LyricsCacheEntry {
  final LyricsResult value;
  final DateTime storedAt;
  final Duration ttl;
  _LyricsCacheEntry(this.value, this.storedAt, this.ttl);

  bool expired(DateTime now) => !now.isBefore(storedAt.add(ttl));
}

class LyricsRepository {
  /// Bounded LRU (insertion-ordered map): one entry per unique track
  /// incl. full karaoke syllable trees, so an unbounded map leaks
  /// across long sessions. 50 covers current + recent history;
  /// evicted tracks re-fetch on demand.
  static const _maxCacheEntries = 50;
  final Map<String, _LyricsCacheEntry> _cache = {};

  /// Race tuning (constructor-injectable for tests; production uses the
  /// native-parity defaults: 4s preferred head start, 12s total race).
  final Duration preferredHeadStart;
  final Duration raceTotal;

  /// Cache lifetime policy. Word-synced entries (full karaoke syllable
  /// trees) are expensive to refetch and stable, so they live long; plain
  /// and line-synced entries are cheap to refetch and go stale, so they
  /// expire quickly and revalidate instead of pinning all session.
  final Duration wordSyncedTtl;
  final Duration lineSyncedTtl;
  final DateTime Function() _now;

  /// Opt-in extra providers (genius / bini_lyrics); never part of the default
  /// 9-provider race unless explicitly enabled by the user.
  Set<String> extraProviderIds;

  LyricsRepository({
    this.preferredHeadStart = const Duration(seconds: 4),
    this.raceTotal = const Duration(seconds: 12),
    this.wordSyncedTtl = const Duration(hours: 24),
    this.lineSyncedTtl = const Duration(minutes: 30),
    DateTime Function()? now,
    this.extraProviderIds = const {},
  }) : _now = now ?? DateTime.now;

  void _store(String key, LyricsResult value) {
    final ttl = value.isWordSynced ? wordSyncedTtl : lineSyncedTtl;
    _cache
      ..remove(key)
      ..[key] = _LyricsCacheEntry(value, _now(), ttl);
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  LyricsResult? _lookup(String key) {
    final hit = _cache.remove(key);
    if (hit == null) return null;
    // Expired entries are dropped (revalidated by the caller) instead of
    // replaying a stale plain/line cut for the whole session.
    if (!hit.expired(_now())) {
      // Refresh recency.
      _cache[key] = hit;
      return hit.value;
    }
    return null;
  }

  String _key(String title, String artist, [String album = '']) =>
      '${title.toLowerCase()}|${artist.toLowerCase()}|${album.toLowerCase()}';

  /// Writes [lyrics] as an LRC sidecar next to [filePath] (`song.flac` →
  /// `song.lrc`). Only synced, non-empty lyrics are worth persisting.
  Future<bool> saveLocalLrc({
    required String filePath,
    required LyricsResult lyrics,
  }) async {
    if (!lyrics.isSynced || lyrics.lines.isEmpty) return false;
    if (filePath.isEmpty) return false;
    final sidecar = '${p.withoutExtension(filePath)}.lrc';
    try {
      await File(sidecar).writeAsString(formatLrc(lyrics.lines));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Loads a local `.lrc` sidecar for [filePath] when one exists.
  ///
  /// Both sidecar name forms are recognized and tried in a
  /// deterministic order: the canonical extension-stripped
  /// `<track>.lrc` (`saveLocalLrc` shape) first, then the
  /// DownloadManager's appended `<track.ext>.lrc`. A canonical file
  /// that is unreadable or yields no lyrics falls through to the
  /// appended form; when both parse the canonical wins.
  LyricsResult? _loadLocalLrcSidecar(String filePath) {
    if (filePath.isEmpty) return null;
    final canonical = '${p.withoutExtension(filePath)}.lrc';
    final appended = '$filePath.lrc';
    final candidates = [
      if (File(canonical).existsSync()) canonical,
      if (File(appended).existsSync()) appended,
    ];
    for (final candidate in candidates) {
      final result = _parseLocalLrcSidecar(candidate);
      if (result != null) return result;
    }
    return null;
  }

  LyricsResult? _parseLocalLrcSidecar(String sidecar) {
    try {
      final lines = parseLrc(File(sidecar).readAsStringSync());
      if (lines.isEmpty) return null;
      final result = LyricsResult(
        lines: lines,
        isSynced: true,
        plainLyrics: lines.map((l) => l.text).join('\n'),
        source: 'Local (.lrc)',
      );
      try {
        return normalizeKaraokeTimings(result);
      } catch (_) {
        return result;
      }
    } catch (_) {
      // Unreadable/invalid sidecar: try the next candidate.
      return null;
    }
  }

  Future<LyricsResult> getLyrics({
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
    void Function(LyricsResult partial)? onPartialResult,
  }) async {
    final preferred = LyricsProviderId.fromId(preferredProviderId);
    final excludes = excludeProviderIds.toSet();
    final sortedExcludes = excludes.toList()..sort();
    final extras = extraProviderIds.toList()..sort();
    // filePath is part of the key: adjacent sidecars are per-file, so
    // two copies of the same track must not share a cached result.
    final key =
        '${_key(title, artist, album)}|${durationSeconds ?? 0}|$wordByWord|${preferred.id}|${sortedExcludes.join(',')}|${filePath ?? ''}'
        '${extras.isEmpty ? '' : '|extra:${extras.join(',')}'}';
    if (!forceRefresh) {
      final cached = _lookup(key);
      // Empty results are never stored (see below), so any cache hit
      // is usable: serve it. Falling through here would refetch on
      // every rebuild and could overwrite a good entry with empty.
      if (cached != null) {
        onPartialResult?.call(cached);
        return lyricsForDisplayMode(cached, wordByWord: wordByWord);
      }
    }

    // Auto follows the v1.0.9 priority order, where the local sidecar
    // is the LAST resort behind every online tier.
    if (preferred == LyricsProviderId.auto) {
      return _getLyricsAuto(
        key: key,
        title: title,
        artist: artist,
        album: album,
        durationSeconds: durationSeconds,
        wordByWord: wordByWord,
        videoId: videoId,
        excludes: excludes,
        filePath: filePath,
        onPartialResult: onPartialResult,
      );
    }

    // Manual pick: local .lrc sidecar wins over any remote source, and
    // no network is touched at all when it parses (unchanged behavior).
    if (filePath != null && filePath.isNotEmpty) {
      final sidecar = _loadLocalLrcSidecar(filePath);
      if (sidecar != null) {
        _store(key, sidecar);
        onPartialResult?.call(sidecar);
        return lyricsForDisplayMode(sidecar, wordByWord: wordByWord);
      }
    }

    LyricsResult? lineFallback;
    final wantsAlt = lyricsIsAlternateRecording(title, album: album);

    LyricsResult? normalize(LyricsResult? result) {
      if (result == null || result.isEmpty) return null;
      try {
        return normalizeKaraokeTimings(result);
      } catch (_) {
        // Never drop lyrics over a normalization edge: fall back to
        // the un-normalized result.
        return result;
      }
    }

    bool plausible(LyricsResult result) =>
        result.isInstrumental ||
        lyricsPlausibleDuration(result.lines, durationSeconds);

    LyricsResult display(LyricsResult result) =>
        lyricsForDisplayMode(result, wordByWord: wordByWord);

    Future<LyricsResult?> attempt(String providerId) {
      if (excludes.contains(providerId)) return Future.value(null);
      return fetchFromProvider(
            providerId,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            videoId: videoId,
          )
          .timeout(const Duration(seconds: 10), onTimeout: () => null)
          .then<LyricsResult?>(
            (result) => normalize(result),
            onError: (_) => null,
          );
    }

    // Preferred LRCLIB goes first so the explicit choice is honored.
    // A word-sync hit from anywhere later still wins.
    var lrclibAttempted = false;
    LyricsResult? preferredFallback;
    if (preferred == LyricsProviderId.lrclib) {
      lrclibAttempted = true;
      final first = normalize(await attempt('lrclib'));
      if (first != null) {
        if (first.isWordSynced || (first.isInstrumental && wantsAlt)) {
          _store(key, first);
          return display(first);
        }
        if (plausible(first)) {
          preferredFallback = first;
          onPartialResult?.call(display(first));
        }
      }
    }

    // Preferred word provider gets a bounded head start in both modes.
    // Word mode short-circuits on word-sync; line mode keeps the hit
    // as the top fallback (display strips it to lines). A matching
    // instrumental wins everywhere; anything plausible is stashed.
    if (preferred.isWordProvider && !excludes.contains(preferred.id)) {
      LyricsResult? single;
      try {
        single = normalize(
          await fetchFromProvider(
            preferred.id,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            videoId: videoId,
          ).timeout(preferredHeadStart),
        );
      } on TimeoutException {
        single = null;
      } catch (_) {
        single = null;
      }
      if (single != null && plausible(single)) {
        if (single.isWordSynced && wordByWord) {
          _store(key, single);
          return display(single);
        }
        if (single.isInstrumental && wantsAlt) {
          _store(key, single);
          return display(single);
        }
        preferredFallback = single;
        onPartialResult?.call(display(single));
      }
    }

    Future<void> drainRace(List<Future<LyricsResult?>> pending) async {
      await for (final result in Stream.fromFutures(pending)) {
        if (result == null || result.isEmpty) continue;
        if (!plausible(result)) continue;
        if (result.isInstrumental && !wantsAlt) continue;
        final currentFallback = lineFallback;
        if (currentFallback == null ||
            isBetterCandidate(result, currentFallback, queryTitle: title)) {
          lineFallback = result;
          onPartialResult?.call(display(result));
        }
      }
    }

    if (wordByWord) {
      // Word race: fastest plausible word-sync wins; the first
      // plausible line result streams as a partial under the deadline.
      LyricsResult? raceWord;
      final pending = <Future<LyricsResult?>>[
        for (final id in const [
          'lrc_red',
          'apple_music',
          'better_lyrics',
          'kugou',
          'lyrics_plus',
          'unison',
          'simp_music',
          'lrclib',
        ])
          if (id != 'simp_music' || (videoId?.isNotEmpty ?? false))
            if (id != 'lrclib' || !lrclibAttempted) attempt(id),
        for (final id in extras)
          if (!const ['lrc_red', 'apple_music', 'better_lyrics', 'kugou', 'lyrics_plus', 'unison', 'simp_music', 'lrclib', 'musixmatch'].contains(id))
            attempt(id),
      ];
      if (!lrclibAttempted) lrclibAttempted = true;
      Future<void> runRace() async {
        await for (final result in Stream.fromFutures(pending)) {
          if (result == null || result.isEmpty) continue;
          if (raceWord != null) continue;
          if (result.isWordSynced && plausible(result)) {
            raceWord = result;
            return;
          }
          if (!plausible(result)) continue;
          if (result.isInstrumental && !wantsAlt) continue;
          final currentFallback = lineFallback;
          if (currentFallback == null ||
              isBetterCandidate(result, currentFallback, queryTitle: title)) {
            lineFallback = result;
            onPartialResult?.call(display(result));
          }
        }
      }

      try {
        await runRace().timeout(raceTotal);
      } on TimeoutException {
        // Collected partials still count below.
      }
      final won = raceWord;
      if (won != null) {
        _store(key, won);
        return display(won);
      }
    } else {
      // Line mode: Apple + LRCLIB race for line sources under the same
      // deadline (pre-port behavior), with the explicit pick above
      // outranking whatever they find.
      final pending = <Future<LyricsResult?>>[attempt('apple_music')];
      if (!lrclibAttempted) {
        lrclibAttempted = true;
        pending.add(attempt('lrclib'));
      }
      for (final id in extras) {
        if (!const [
          'lrc_red',
          'apple_music',
          'better_lyrics',
          'kugou',
          'lyrics_plus',
          'unison',
          'simp_music',
          'lrclib',
          'musixmatch',
        ].contains(id)) {
          pending.add(attempt(id));
        }
      }
      try {
        await drainRace(pending).timeout(raceTotal);
      } on TimeoutException {
        // Collected partials still count below.
      }
    }

    // Explicit choice outranks any other line-sync source.
    final preferredSettled = preferredFallback;
    if (preferredSettled != null) {
      _store(key, preferredSettled);
      return display(preferredSettled);
    }
    final lineSettled = lineFallback;
    if (lineSettled != null) {
      _store(key, lineSettled);
      return display(lineSettled);
    }
    // Extra line-sync catalogue after the race.
    final mxm = normalize(await attempt('musixmatch'));
    if (mxm != null && plausible(mxm)) {
      _store(key, mxm);
      return display(mxm);
    }

    // LRCLIB line fallback (skipped when already tried as preferred).
    if (!lrclibAttempted) {
      final lrc = normalize(await attempt('lrclib'));
      if (lrc != null) {
        _store(key, lrc);
        return display(lrc);
      }
    }
    // Nothing usable: return empty WITHOUT caching it, so a later
    // retry (or the next rebuild) actually refetches instead of
    // replaying this miss.
    return const LyricsResult.empty();
  }

  /// Auto resolution, ordered by the v1.0.9 priority rules:
  ///
  /// 1. any acceptable Apple Music result (top tier regardless of the
  ///    sync quality Apple served),
  /// 2. other word-synced lyrics,
  /// 3. other line-synced lyrics,
  /// 4. other plain lyrics,
  /// 5. the adjacent local `.lrc` sidecar.
  ///
  /// Eligible online providers race concurrently under the shared race
  /// deadline: `simp_music` only with a `videoId`, exclusions honored.
  /// A non-Apple result is provisional — streamed via
  /// `onPartialResult` while a better tier is still possible — and
  /// never finalizes while an eligible Apple attempt is pending (the
  /// race loop only completes once every attempt has settled, or the
  /// deadline expires). An excluded / empty / implausible Apple result
  /// does not gate the fallback tiers. Among collected candidates the
  /// tier order decides; ties use the existing same-tier
  /// `isBetterCandidate` comparator. Only when every remote source
  /// misses is the sidecar consulted, so manual picks keep their older
  /// sidecar-first path (`getLyrics`).
  Future<LyricsResult> _getLyricsAuto({
    required String key,
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    bool wordByWord = true,
    String? videoId,
    Set<String> excludes = const {},
    String? filePath,
    void Function(LyricsResult partial)? onPartialResult,
  }) async {
    final wantsAlt = lyricsIsAlternateRecording(title, album: album);

    LyricsResult? normalize(LyricsResult? result) {
      if (result == null || result.isEmpty) return null;
      try {
        return normalizeKaraokeTimings(result);
      } catch (_) {
        // Never drop lyrics over a normalization edge: fall back to
        // the un-normalized result.
        return result;
      }
    }

    bool plausible(LyricsResult result) =>
        result.isInstrumental ||
        lyricsPlausibleDuration(result.lines, durationSeconds);

    bool acceptable(LyricsResult result) =>
        plausible(result) && !(result.isInstrumental && !wantsAlt);

    LyricsResult display(LyricsResult result) =>
        lyricsForDisplayMode(result, wordByWord: wordByWord);

    Future<LyricsResult?> attempt(String providerId) {
      if (excludes.contains(providerId)) return Future.value(null);
      return fetchFromProvider(
            providerId,
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
            videoId: videoId,
          )
          .timeout(const Duration(seconds: 10), onTimeout: () => null)
          .then<LyricsResult?>(
            (result) => normalize(result),
            onError: (_) => null,
          );
    }

    // Tiers for non-Apple candidates: 1: other word-synced ·
    // 2: other line-synced · 3: plain. Apple itself (tier 0) is
    // classified by the provider id in the race events — never by an
    // arbitrary source label — so only the actual Apple provider gets
    // top-tier treatment.
    int tierOf(LyricsResult result) {
      if (result.isWordSynced) return 1;
      if (result.isSynced) return 2;
      return 3;
    }

    final pending = <Future<({String id, LyricsResult? result})>>[
      for (final id in const [
        'lrc_red',
        'apple_music',
        'better_lyrics',
        'kugou',
        'lyrics_plus',
        'unison',
        'simp_music',
        'lrclib',
        'musixmatch',
      ])
        if (id != 'simp_music' || (videoId?.isNotEmpty ?? false))
          attempt(id).then((result) => (id: id, result: result)),
      for (final id in extraProviderIds)
        if (id == geniusProviderId || id == biniLyricsProviderId)
          attempt(id).then((result) => (id: id, result: result)),
    ];

    LyricsResult? appleFinal;
    LyricsResult? best;
    // Musixmatch is demoted but kept in the race: it settles only when
    // no working provider produced a candidate.
    LyricsResult? mxmBest;

    Future<void> runRace() async {
      await for (final e in Stream.fromFutures(pending)) {
        final result = e.result;
        if (result == null || result.isEmpty || !acceptable(result)) {
          // Apple that returns nothing acceptable does not gate the
          // fallback tiers; the race simply keeps collecting.
          continue;
        }
        if (e.id == 'apple_music') {
          if (result.isWordSynced || result.isSynced) {
            appleFinal = result;
            return;
          }
          // Apple Music plain text must NOT abort the race; fall through so other
          // providers' synced candidates take precedence.
        }
        final isDemoted = e.id == 'musixmatch';
        final current = isDemoted ? mxmBest : best;
        bool displaces;
        if (current == null) {
          displaces = true;
        } else {
          // Tier order first, and the richness comparator only
          // adjudicates candidates in the SAME tier — it must never
          // promote a lower-tier plain cut over a collected
          // line-synced one.
          final newTier = tierOf(result);
          final curTier = tierOf(current);
          displaces =
              newTier < curTier ||
              (newTier == curTier &&
                  isBetterCandidate(result, current, queryTitle: title));
        }
        if (displaces) {
          if (isDemoted) {
            mxmBest = result;
          } else {
            best = result;
          }
          onPartialResult?.call(display(result));
        }
      }
    }

    try {
      await runRace().timeout(raceTotal);
    } on TimeoutException {
      // Collected partials still count; final selection below obeys
      // the tier order among the collected candidates (Apple pending
      // past the deadline no longer gates the fallback tiers).
    }
    final appleWinner = appleFinal;
    if (appleWinner != null) {
      _store(key, appleWinner);
      return display(appleWinner);
    }

    // Otherwise the best collected candidate finalizes — the tier
    // order already moved better candidates into [best] as they
    // arrived. Demoted `musixmatch` is only used when nothing else
    // matched, so it never displaces a working provider.
    final settled = best ?? mxmBest;
    if (settled != null) {
      _store(key, settled);
      return display(settled);
    }

    // Local `.lrc` sidecar is the Auto last resort: only after every
    // eligible remote source misses (both name forms are honored).
    if (filePath != null && filePath.isNotEmpty) {
      final sidecar = _loadLocalLrcSidecar(filePath);
      if (sidecar != null) {
        _store(key, sidecar);
        onPartialResult?.call(sidecar);
        return lyricsForDisplayMode(sidecar, wordByWord: wordByWord);
      }
    }

    // Nothing usable: return empty WITHOUT caching it, so a later
    // retry (or the next rebuild) actually refetches instead of
    // replaying this miss.
    return const LyricsResult.empty();
  }

  /// Single-provider dispatch. Subclasses (tests) override this one seam
  /// to stub providers without touching the network.
  Future<LyricsResult?> fetchFromProvider(
    String providerId, {
    required String title,
    required String artist,
    String album = '',
    int? durationSeconds,
    String? videoId,
  }) async {
    try {
      switch (providerId) {
        case 'lrc_red':
          return await fetchLrcRed(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          );
        case 'apple_music':
          return await _fetchAppleWordByWord(
            title,
            artist,
            album,
            durationSeconds,
          );
        case 'better_lyrics':
          return await fetchBetterLyrics(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          );
        case 'lyrics_plus':
          return await fetchLyricsPlus(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          );
        case 'unison':
          return await fetchUnison(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          );
        case 'kugou':
          return await fetchKugou(
            title: title,
            artist: artist,
            durationSeconds: durationSeconds,
          );
        case 'simp_music':
          final fetched = await fetchSimpMusic(
            videoId: videoId,
            durationSeconds: durationSeconds,
          );
          final lines = fetched?.lines;
          if (lines == null || lines.isEmpty) return null;
          if (!lyricsPlausibleDuration(lines, durationSeconds)) return null;
          final wordSynced = fetched!.wordSynced;
          return LyricsResult(
            lines: lines,
            isSynced: true,
            isWordSynced: wordSynced,
            plainLyrics: lines.map((l) => l.text).join('\n'),
            source: wordSynced
                ? 'Video-Match (Word-Sync)'
                : 'Video-Match (Line-Sync)',
          );
        case 'musixmatch':
          return await fetchMusixmatch(
            title: title,
            artist: artist,
            durationSeconds: durationSeconds,
          );
        case 'lrclib':
          return await _fetchLrclib(title, artist, album, durationSeconds);
        case geniusProviderId:
          return await fetchGenius(title: title, artist: artist);
        case biniLyricsProviderId:
          return await fetchBiniLyrics(
            title: title,
            artist: artist,
            album: album,
            durationSeconds: durationSeconds,
          );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Compares two lyrics candidates to decide if [newRes] should supersede [current].
  static bool isBetterCandidate(
    LyricsResult newRes,
    LyricsResult current, {
    String queryTitle = '',
  }) {
    // 1. True word-synced always beats non-word-synced
    if (newRes.isWordSynced && !current.isWordSynced) return true;
    if (!newRes.isWordSynced && current.isWordSynced) return false;

    // 2. Placeholder "Instrumental" / ♪ lines lose to real text
    final newPlaceholder = lyricsLooksLikePlaceholder(newRes);
    final curPlaceholder = lyricsLooksLikePlaceholder(current);
    if (!newPlaceholder && curPlaceholder) return true;
    if (newPlaceholder && !curPlaceholder) return false;

    // 3. Sample-hook loops lose to real verses (Overdue / Anthonio)
    final newThin = lyricsLooksLikeThinLoop(newRes);
    final curThin = lyricsLooksLikeThinLoop(current);
    if (!newThin && curThin) return true;
    if (newThin && !curThin) return false;

    // 4. Distinctive title mentioned in the lyric body
    if (queryTitle.trim().isNotEmpty) {
      final newMentions = lyricsMentionsTitle(queryTitle, newRes);
      final curMentions = lyricsMentionsTitle(queryTitle, current);
      if (newMentions && !curMentions) return true;
      if (!newMentions && curMentions) return false;
    }

    // 5. Mixed sync-kind comparison is decided ENTIRELY here: sync wins
    // unless the unsynced candidate is a packed full transcription —
    // at least twice as full (+120 chars) with high average line length
    // (Apple TTML emits one <p> per stanza), not a padded
    // one-phrase-per-line template. Same-kind pairs fall through to
    // length/richness rules below.
    if (newRes.isSynced != current.isSynced) {
      final newLen = lyricsBodyLength(newRes);
      final curLen = lyricsBodyLength(current);
      final newFuller =
          newLen - curLen >= 120 && newLen >= (curLen * 2).round();
      final curFuller =
          curLen - newLen >= 120 && curLen >= (newLen * 2).round();
      final curPacked =
          current.lines.isNotEmpty && curLen / current.lines.length >= 60;
      final newPacked =
          newRes.lines.isNotEmpty && newLen / newRes.lines.length >= 60;
      if (newRes.isSynced) return !(curPacked && curFuller);
      return newPacked && newFuller;
    }

    // 6. Complete text beats a shorter cut of the same sync kind
    final newLen = lyricsBodyLength(newRes);
    final curLen = lyricsBodyLength(current);
    if (newLen >= (curLen * 1.25).round() && newLen - curLen >= 120) {
      return true;
    }
    if (curLen >= (newLen * 1.25).round() && curLen - newLen >= 120) {
      return false;
    }

    // 7. Unique-line richness beats a padded loop with the same raw count
    final newUnique = lyricsUniqueLineCount(newRes);
    final curUnique = lyricsUniqueLineCount(current);
    if (newUnique >= (curUnique * 1.5).round() && newUnique - curUnique >= 4) {
      return true;
    }
    if (curUnique >= (newUnique * 1.5).round() && curUnique - newUnique >= 4) {
      return false;
    }

    // 8. Official curated sources (Apple Music) beat crowdsourced
    // user submissions (lrclib)
    final newIsCurated = newRes.source.toLowerCase().contains('apple');
    final curIsCurated = current.source.toLowerCase().contains('apple');
    if (newIsCurated && !curIsCurated) return true;
    if (!newIsCurated && curIsCurated) return false;

    // 9. Line count: substantially richer lyrics beat short transcripts
    if (newRes.lines.length >= (current.lines.length * 1.3).round()) {
      return true;
    }

    return false;
  }

  // -- LRCLIB ---------------------------------------------------------------

  Future<LyricsResult?> _fetchLrclib(
    String title,
    String artist,
    String album,
    int? durationSeconds,
  ) async {
    final cleanT = cleanSongTitle(title);
    final cleanA = cleanSongArtist(artist);
    final records = <String, Map<String, dynamic>>{};

    void addRecord(Map<String, dynamic> data) {
      final recTitle = (data['trackName'] ?? data['name'])?.toString() ?? '';
      final recArtist = data['artistName']?.toString() ?? '';
      if (!lyricsTitlesMatch(cleanT, recTitle) &&
          !lyricsTitlesMatch(title, recTitle)) {
        return;
      }
      if (!lyricsArtistsMatch(cleanA, recArtist) &&
          !lyricsArtistsMatch(artist, recArtist)) {
        return;
      }
      if (!lyricsDurationPlausible(durationSeconds, data['duration'] as num?)) {
        return;
      }
      if (!cleanT.toLowerCase().contains('instrumental') &&
          lyricsIsAlternateRecording(
            recTitle,
            album: data['albumName']?.toString() ?? '',
          )) {
        return;
      }
      final id =
          data['id']?.toString() ??
          '${recTitle.toLowerCase()}|${recArtist.toLowerCase()}|${data['albumName'] ?? ''}';
      records.putIfAbsent(id, () => data);
    }

    final attempts = [
      {'track_name': cleanT, 'artist_name': cleanA, 'album_name': album},
      {'track_name': cleanT, 'artist_name': cleanA},
      if (cleanT != title || cleanA != artist) ...[
        {'track_name': title, 'artist_name': artist, 'album_name': album},
        {'track_name': title, 'artist_name': artist},
      ],
      if (cleanA.contains(r'$')) ...[
        {
          'track_name': cleanT,
          'artist_name': cleanA.replaceAll(r'$', 's'),
          'album_name': album,
        },
        {'track_name': cleanT, 'artist_name': cleanA.replaceAll(r'$', 's')},
      ],
    ];
    for (final params in attempts) {
      final qp = Map<String, String>.fromEntries(
        params.entries
            .where((e) => e.value.trim().isNotEmpty)
            .map((e) => MapEntry(e.key, e.value)),
      );
      if (durationSeconds != null && durationSeconds > 0) {
        qp['duration'] = '$durationSeconds';
      }
      final data = await lyricsHttpGetJson(
        'https://lrclib.net/api/get',
        query: qp,
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
        },
      );
      if (data is Map<String, dynamic>) {
        addRecord(data);
      } else if (data is Map) {
        addRecord(Map<String, dynamic>.from(data));
      }
    }
    for (final hit in await _lrclibSearchHits(
      cleanT,
      cleanA,
      durationSeconds,
    )) {
      addRecord(hit);
    }
    if (cleanT != title || cleanA != artist) {
      for (final hit in await _lrclibSearchHits(
        title,
        artist,
        durationSeconds,
      )) {
        addRecord(hit);
      }
    }

    LyricsResult? best;
    for (final record in records.values) {
      final parsed = _lrclibRecordToResult(record, queryTitle: cleanT);
      if (parsed == null || parsed.isEmpty) continue;
      if (best == null || isBetterCandidate(parsed, best, queryTitle: cleanT)) {
        best = parsed;
      }
    }
    return best;
  }

  LyricsResult? _lrclibRecordToResult(
    Map<String, dynamic> record, {
    required String queryTitle,
  }) {
    final recordName =
        (record['trackName'] ?? record['name'])?.toString() ?? '';
    final isInstrumentalRecord =
        record['instrumental'] == true ||
        recordName.toLowerCase().contains('(instrumental)') ||
        recordName.toLowerCase().contains('[instrumental]');
    if (isInstrumentalRecord) {
      if (!queryTitle.toLowerCase().contains('instrumental')) {
        return null;
      }
      return const LyricsResult(isInstrumental: true, source: 'lrclib');
    }
    final synced = record['syncedLyrics']?.toString() ?? '';
    LyricsResult? parsed;
    if (synced.isNotEmpty) {
      final lines = parseLrc(synced);
      if (lines.isNotEmpty) {
        // Word-sync only for real inline word stamps (enhanced LRC):
        // parseLrc interpolates display syllables into every line,
        // which must never count as word timing.
        final wordSynced = parseEnhancedLrc(synced).isNotEmpty;
        parsed = LyricsResult(
          lines: lines,
          isSynced: true,
          isWordSynced: wordSynced,
          plainLyrics: record['plainLyrics']?.toString() ?? '',
          source: 'lrclib',
        );
      }
    }
    if (parsed == null) {
      final plain = record['plainLyrics']?.toString() ?? '';
      if (plain.isNotEmpty) {
        parsed = LyricsResult(
          lines: plain
              .split('\n')
              .map((l) => LyricLine(timeMs: 0, text: l.trim()))
              .where((l) => l.text.isNotEmpty)
              .toList(),
          plainLyrics: plain,
          source: 'lrclib',
        );
      }
    }
    if (parsed == null || parsed.isEmpty) return null;
    if (lyricsLooksLikePlaceholder(parsed) &&
        !queryTitle.toLowerCase().contains('instrumental')) {
      return null;
    }
    if (!parsed.isSynced && !parsed.isWordSynced) {
      final unpacked = expandPackedLyricLines(parsed.lines);
      if (unpacked.length > parsed.lines.length) {
        return LyricsResult(
          lines: unpacked,
          isSynced: false,
          isWordSynced: false,
          plainLyrics: parsed.plainLyrics,
          source: parsed.source,
        );
      }
    }
    return parsed;
  }

  Future<List<Map<String, dynamic>>> _lrclibSearchHits(
    String title,
    String artist, [
    int? durationSeconds,
  ]) async {
    try {
      final data = await lyricsHttpGetJson(
        'https://lrclib.net/api/search',
        query: {'q': '$artist $title'},
        headers: {
          'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
        },
      );
      final list = data is List ? data : const [];
      final wantsAlt = lyricsIsAlternateRecording(title);
      final hits = <Map<String, dynamic>>[];
      for (final item in list) {
        if (item is! Map<String, dynamic>) continue;
        final recTitle = (item['trackName'] ?? item['name'])?.toString() ?? '';
        final recArtist = item['artistName']?.toString() ?? '';
        if (!lyricsTitlesMatch(title, recTitle)) continue;
        if (!lyricsArtistsMatch(artist, recArtist)) continue;
        if (!wantsAlt &&
            lyricsIsAlternateRecording(
              recTitle,
              album: item['albumName']?.toString() ?? '',
            )) {
          continue;
        }
        if (!lyricsDurationPlausible(
          durationSeconds,
          item['duration'] as num?,
        )) {
          continue;
        }
        hits.add(item);
      }
      return hits;
    } catch (_) {
      return const [];
    }
  }

  // -- Apple Music word-by-word (lyrics.paxsenix.org) --------------------------

  /// Apple's word-by-word (syllable-timed) lyrics via lyrics.paxsenix.org.
  ///
  /// The endpoint requires an Apple Music track ID, resolved through the
  /// iTunes Search API (catalog IDs match), preferring a result whose artist
  /// and duration line up with the playing track.
  Future<LyricsResult?> _fetchAppleWordByWord(
    String title,
    String artist,
    String album,
    int? durationSeconds,
  ) async {
    final cleanT = cleanSongTitle(title);
    final cleanA = cleanSongArtist(artist);
    var trackIds = await _resolveAppleTrackIds(cleanT, cleanA, durationSeconds);
    if (trackIds.isEmpty && (cleanT != title || cleanA != artist)) {
      trackIds = await _resolveAppleTrackIds(title, artist, durationSeconds);
    }
    if (trackIds.isEmpty) return null;
    // Try the best-scoring candidates in order — different album pressings of
    // the same song have separate catalog IDs and not all carry lyrics.
    LyricsResult? fallback;
    for (final trackId in trackIds.take(3)) {
      try {
        final data = await lyricsHttpGetJson(
          'https://lyrics.paxsenix.org/apple-music/lyrics',
          query: {'id': trackId},
          headers: {'User-Agent': 'YesPlayMusic', 'Accept': 'application/json'},
        );
        final parsed = parseAppleWordByWord(
          data is Map<String, dynamic> ? data : const {},
        );
        if (parsed == null || parsed.isEmpty) continue;
        if (lyricsLooksLikePlaceholder(parsed) ||
            lyricsLooksLikeThinLoop(parsed)) {
          fallback ??= parsed;
          continue;
        }
        return parsed;
      } catch (_) {}
    }
    return fallback;
  }

  /// iTunes Search API → Apple Music catalog track IDs, best match first.
  ///
  /// Identity is strict: the candidate must be the same title and artist.
  /// Instrumental / karaoke / a-cappella albums and titles are skipped
  /// unless the query itself asks for them. Covers and other songs on the
  /// same album are never used just because the artist matched.
  Future<List<String>> _resolveAppleTrackIds(
    String title,
    String artist,
    int? durationSeconds,
  ) async {
    try {
      // iTunes answers with Content-Type: text/javascript — fetch the raw
      // body and decode it manually.
      final body = await lyricsHttpGet(
        'https://itunes.apple.com/search',
        query: {
          'term': '$artist $title',
          'media': 'music',
          'entity': 'song',
          'limit': '10',
        },
        headers: {'User-Agent': 'YesPlayMusic'},
      );
      final decoded = body == null ? null : jsonDecode(body);
      final results = decoded is Map<String, dynamic>
          ? decoded['results']
          : null;
      if (results is! List || results.isEmpty) return const [];

      final wantsAlt = lyricsIsAlternateRecording(title);
      final targetMs = (durationSeconds ?? 0) * 1000;

      final scored = <(String id, int score)>[];
      for (final item in results) {
        if (item is! Map<String, dynamic>) continue;
        final id = item['trackId']?.toString() ?? '';
        if (id.isEmpty) continue;
        final rawTitle = item['trackName']?.toString() ?? '';
        final rawArtist = item['artistName']?.toString() ?? '';
        final album = item['collectionName']?.toString() ?? '';
        if (!wantsAlt && lyricsIsAlternateRecording(rawTitle, album: album)) {
          continue;
        }
        if (!lyricsTitlesMatch(title, rawTitle)) continue;
        if (!lyricsArtistsMatch(artist, rawArtist)) continue;

        var score = 10;
        final ms = (item['trackTimeMillis'] as num?)?.toInt() ?? 0;
        if (targetMs > 0 && ms > 0) {
          final diff = (ms - targetMs).abs();
          if (diff > 25000 && diff / targetMs > 0.25) continue;
          if (diff <= 4000) {
            score += 3;
          } else if (diff <= 10000) {
            score += 1;
          }
        }
        scored.add((id, score));
      }
      // Stable sort keeps iTunes relevance order among equal scores.
      scored.sort((a, b) => b.$2.compareTo(a.$2));
      return scored.map((e) => e.$1).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Parse the paxsenix Apple payload (`content[]` lines with per-word
  /// `text`/`timestamp`/`duration`/`part`) into [LyricLine]s.
  ///
  /// `part: true` marks a word fragment that continues into the next one
  /// without a space ("conver" + "sation" → "conversation"). Syllable text
  /// carries no added spaces — the karaoke view's `groupSyllablesIntoWords`
  /// re-derives word boundaries against the full line text.
  ///
  /// Syllables are attached ONLY for true word-by-word (`type: "Syllable"`)
  /// payloads. Line-synced payloads (`type: "Line"`) ship one whole-line
  /// "word" per line; keeping it would suppress the karaoke wipe, so those
  /// lines stay syllable-free and the adapter interpolates per-word timing.
  static LyricsResult? parseAppleWordByWord(Map<String, dynamic> json) {
    final content = json['content'];
    if (content is! List || content.isEmpty) return null;
    final type = json['type']?.toString().toLowerCase() ?? '';
    final parsed =
        <
          ({
            int start,
            int duration,
            String text,
            List<LyricSyllable> syllables,
          })
        >[];
    var sawMultiWordLine = false;
    for (final item in content) {
      if (item is! Map<String, dynamic>) continue;
      final start = parseLyricTimestampMs(item['timestamp']);
      final end = parseLyricTimestampMs(item['endtime']);
      final parsedDuration = parseLyricTimestampMs(item['duration']);
      final duration = parsedDuration > 0
          ? parsedDuration
          : (end - start).clamp(0, 1 << 31);
      final isBackground = item['background'] == true;
      final rawWords = item['text'];
      if (rawWords is! List) continue;
      final words = rawWords.whereType<Map<String, dynamic>>().toList();
      if (words.isEmpty) continue;
      if (words.length > 1) sawMultiWordLine = true;
      final syllables = <LyricSyllable>[];
      final buf = StringBuffer();
      for (var i = 0; i < words.length; i++) {
        final w = words[i];
        final wt = w['text']?.toString() ?? '';
        if (wt.isEmpty) continue;
        final ws = w.containsKey('timestamp')
            ? parseLyricTimestampMs(w['timestamp'])
            : start;
        final wd = parseLyricTimestampMs(w['duration']);
        final isPart = w['part'] == true;
        syllables.add(
          LyricSyllable(
            timeMs: ws,
            durationMs: wd,
            text: wt,
            isBackground: isBackground,
          ),
        );
        buf.write(wt);
        if (!isPart && i < words.length - 1) buf.write(' ');
      }
      final text = buf.toString().trim();
      if (text.isEmpty) continue;
      parsed.add((
        start: start,
        duration: duration,
        text: text,
        syllables: syllables,
      ));
    }
    if (parsed.isEmpty) return null;
    final timed = parsed.any((p) => p.start > 0 || p.duration > 0);
    final wordSynced = timed && (type == 'syllable' || sawMultiWordLine);
    final rawLines = [
      for (final p in parsed)
        LyricLine(
          timeMs: p.start,
          durationMs: p.duration,
          text: p.text,
          syllables: wordSynced ? p.syllables : const [],
        ),
    ];
    List<LyricLine> lines;
    if (timed) {
      final indexed = [
        for (var i = 0; i < rawLines.length; i++) (i, rawLines[i]),
      ];
      indexed.sort((a, b) {
        final c = a.$2.timeMs.compareTo(b.$2.timeMs);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
      lines = [for (final e in indexed) e.$2];
    } else {
      // Keep source order. Sorting equal 0-timestamps shuffles verses.
      lines = expandPackedLyricLines(rawLines);
    }
    return LyricsResult(
      lines: lines,
      isSynced: timed,
      isWordSynced: wordSynced,
      plainLyrics: json['plain']?.toString() ?? '',
      source: 'Apple Music',
    );
  }
}
