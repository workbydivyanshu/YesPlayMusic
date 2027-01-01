// On-device listening log: <supportDir>/playlog.json
//
// Schema: {"version":1,"events":[...]} with at most 10,000 events (oldest
// dropped first). All statistics are derived from this list; there is no
// separate aggregate store.

import 'dart:convert';
import 'dart:io';

import 'atomic_file.dart';

class PlayEvent {
  const PlayEvent({
    required this.ts,
    required this.key,
    required this.title,
    required this.artist,
    required this.album,
    required this.source,
    required this.durationSec,
    required this.listenedSec,
  });

  /// Wall-clock time (UTC epoch milliseconds) when the event fired.
  final int ts;
  final String key, title, artist, album, source;
  final double durationSec, listenedSec;

  Map<String, Object?> toJson() => {
    'ts': ts,
    'key': key,
    'title': title,
    'artist': artist,
    'album': album,
    'source': source,
    'durationSec': durationSec,
    'listenedSec': listenedSec,
  };

  static PlayEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final ts = raw['ts'];
    final key = raw['key'];
    final duration = raw['durationSec'];
    final listened = raw['listenedSec'];
    if (ts is! num || key is! String || key.isEmpty) return null;
    if (duration is! num || listened is! num) return null;
    return PlayEvent(
      ts: ts.toInt(),
      key: key,
      title: raw['title'] is String ? raw['title'] as String : '',
      artist: raw['artist'] is String ? raw['artist'] as String : '',
      album: raw['album'] is String ? raw['album'] as String : '',
      source: raw['source'] is String ? raw['source'] as String : '',
      durationSec: duration.toDouble(),
      listenedSec: listened.toDouble(),
    );
  }
}

class PlayLogStore {
  PlayLogStore(this.path);

  final String path;

  static const schemaVersion = 1;
  static const maxEvents = 10000;

  List<PlayEvent> load() {
    try {
      final f = File(path);
      if (!f.existsSync()) return [];
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map || j['version'] != schemaVersion || j['events'] is! List) {
        return [];
      }
      final out = <PlayEvent>[];
      for (final raw in j['events'] as List) {
        final e = PlayEvent.fromJson(raw);
        if (e != null) out.add(e);
      }
      if (out.length > maxEvents) out.removeRange(0, out.length - maxEvents);
      return out;
    } catch (_) {
      return [];
    }
  }

  void save(List<PlayEvent> events) {
    final tail = events.length > maxEvents
        ? events.sublist(events.length - maxEvents)
        : events;
    atomicWriteStringSync(
      path,
      jsonEncode({
        'version': schemaVersion,
        'events': [for (final e in tail) e.toJson()],
      }),
    );
  }
}

/// A grouped top-list entry (top track / artist / album).
class PlayGroup {
  PlayGroup({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.album,
    required this.plays,
    required this.lastTs,
  });

  final String id;
  String title, subtitle, album;
  int plays;
  int lastTs;
}

List<PlayGroup> _topGroups(
  List<PlayEvent> events, {
  required String Function(PlayEvent e) id,
  required String Function(PlayEvent e) title,
  required String Function(PlayEvent e) subtitle,
  required String Function(PlayEvent e) album,
  int limit = 10,
}) {
  final map = <String, PlayGroup>{};
  // Events are appended chronologically; walk in order so the latest event
  // supplies the display labels and wins ties.
  for (final e in events) {
    final k = id(e);
    final g = map[k];
    if (g == null) {
      map[k] = PlayGroup(
        id: k,
        title: title(e),
        subtitle: subtitle(e),
        album: album(e),
        plays: 1,
        lastTs: e.ts,
      );
    } else {
      g
        ..plays += 1
        ..title = title(e)
        ..subtitle = subtitle(e)
        ..album = album(e)
        ..lastTs = e.ts;
    }
  }
  final list = map.values.toList()
    ..sort((a, b) {
      final c = b.plays.compareTo(a.plays);
      return c != 0 ? c : b.lastTs.compareTo(a.lastTs);
    });
  return list.take(limit).toList();
}

List<PlayGroup> topTracks(List<PlayEvent> events, {int limit = 10}) =>
    _topGroups(
      events,
      id: (e) => e.key,
      title: (e) => e.title,
      subtitle: (e) => e.artist,
      album: (e) => e.album,
      limit: limit,
    );

List<PlayGroup> topArtists(List<PlayEvent> events, {int limit = 10}) =>
    _topGroups(
      events,
      id: (e) => e.artist,
      title: (e) => e.artist,
      subtitle: (_) => '',
      album: (e) => e.album,
      limit: limit,
    );

List<PlayGroup> topAlbums(List<PlayEvent> events, {int limit = 10}) =>
    _topGroups(
      events,
      id: (e) => e.album,
      title: (e) => e.album,
      subtitle: (e) => e.artist,
      album: (_) => '',
      limit: limit,
    );

double totalListenedSeconds(List<PlayEvent> events) =>
    events.fold(0.0, (sum, e) => sum + e.listenedSec);

/// Plays per local calendar day for the last 30 days (oldest first, today last).
List<({DateTime day, int plays})> last30DayPlays(
  List<PlayEvent> events, {
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  final today = DateTime(current.year, current.month, current.day);
  final days = [
    for (var i = 29; i >= 0; i--) today.subtract(Duration(days: i)),
  ];
  final counts = <int, int>{};
  for (final e in events) {
    final local = DateTime.fromMillisecondsSinceEpoch(e.ts);
    final day = DateTime(local.year, local.month, local.day);
    final idx = days.indexWhere(
      (d) =>
          d.year == day.year && d.month == day.month && d.day == day.day,
    );
    if (idx >= 0) counts[idx] = (counts[idx] ?? 0) + 1;
  }
  return [
    for (final (i, d) in days.indexed) (day: d, plays: counts[i] ?? 0),
  ];
}

/// Latest [limit] events, newest first.
List<PlayEvent> recentEvents(List<PlayEvent> events, {int limit = 100}) {
  final indexed = events.indexed.toList()
    ..sort((a, b) {
      final c = b.$2.ts.compareTo(a.$2.ts);
      return c != 0 ? c : b.$1.compareTo(a.$1);
    });
  return [for (final (_, e) in indexed.take(limit)) e];
}
