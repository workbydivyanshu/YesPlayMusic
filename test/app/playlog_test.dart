import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/playlog.dart';
import 'package:yesplaymusic/state.dart';

class _Music extends Source {
  @override
  final info = const m.SourceInfo(id: 'music', name: 'Music');
  @override
  final ops = {Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///music/$id.flac', type: 'flac');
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
  String? queuedKey;
  @override
  void Function()? onAudioDevicesChanged;
  @override
  Duration duration = Duration.zero;

  void at(double seconds) {
    onPosition?.call(Duration(milliseconds: (seconds * 1000).round()));
  }

  void complete() => onCompleted?.call();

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
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<List<({String id, String name})>> audioDevices() async =>
      const <({String id, String name})>[];
  @override
  Future<void> setAudioDevice(String deviceId) async {}
}

Track _track(String id, {int durationMs = 100000, String? artist, String? album}) =>
    Track.of(
      m.Track(
        id: id,
        name: 'Song $id',
        source: 'music',
        artists: [m.Artist(id: 'a', name: artist ?? 'Artist')],
        album: m.Album(id: 'al', name: album ?? 'Album'),
        duration: durationMs,
      ),
    );

File _logFile() => File(p.join(AppState.supportDir(), 'playlog.json'));
void _clean() {
  if (_logFile().existsSync()) _logFile().deleteSync();
}

Future<void> _until(bool Function() done, {String? why}) async {
  for (var i = 0; i < 200; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail(why ?? 'condition was not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  late _Engine engine;
  setUp(() {
    _clean();
    engine = _Engine();
    AppState.engineFactory = () => engine;
    app = AppState();
    app.clearQueue();
    app.sources.add(_Music());
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
    _clean();
  });

  Future<void> driveAt(double sec) async {
    for (var i = 0; i < 200; i++) {
      engine.at(sec);
      if ((app.position - sec).abs() < 0.001) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('position $sec was never accepted');
  }

  Future<void> start(Track t) async {
    app.playList([t]);
    await _until(
      () => app.track.key == t.key && app.playing,
      why: 'track did not start',
    );
    // Wait for engine open to complete and _engineOnTrack to be true.
    await driveAt(0);
  }

  test('fires once at 50% with ts near the crossing time', () async {
    final t = _track('1');
    await start(t);
    for (var s = 1; s <= 49; s++) {
      await driveAt(s.toDouble());
    }
    expect(app.playEvents, isEmpty);

    final before = DateTime.now().millisecondsSinceEpoch;
    await driveAt(50);
    final after = DateTime.now().millisecondsSinceEpoch;
    expect(app.playEvents, hasLength(1));
    final e = app.playEvents.single;
    expect(e.key, t.key);
    expect(e.title, 'Song 1');
    expect(e.artist, 'Artist');
    expect(e.album, 'Album');
    expect(e.durationSec, 100);
    expect(e.listenedSec, closeTo(50, 0.01));
    expect(e.ts, inInclusiveRange(before, after));
    expect(e.source, 'music');

    await driveAt(60);
    engine.complete();
    expect(app.playEvents, hasLength(1));
    expect(
      (jsonDecode(_logFile().readAsStringSync()) as Map)['version'],
      1,
    );
  });

  test('seek past 50% without accumulation does not fire', () async {
    await start(_track('1'));
    await driveAt(1);
    await driveAt(2);
    await driveAt(80); // forward jump > 2s: reset baseline, add 0
    expect(app.playEvents, isEmpty);
    expect(app.position, 80);
    await driveAt(81);
    expect(app.playEvents, isEmpty);
  });

  test('natural end fires below 50%; manual skip does not', () async {
    await start(_track('1'));
    await driveAt(1);
    await driveAt(2);
    await driveAt(3);
    engine.complete();
    expect(app.playEvents, hasLength(1));
    expect(app.playEvents.single.listenedSec, closeTo(3, 0.01));

    app.playList([_track('2'), _track('3')]);
    await _until(() => app.track.ref?.id == '2' && app.playing);
    await driveAt(1);
    await driveAt(2);
    app.next();
    await _until(() => app.track.ref?.id == '3' && app.playing);
    expect(app.playEvents, hasLength(1)); // no event for skipped track 2
  });

  test('repeat-one loop is a new play-through and refires', () async {
    app.repeatMode = RepeatMode.one;
    final t = _track('1');
    await start(t);
    for (var s = 1; s <= 50; s++) {
      await driveAt(s.toDouble());
    }
    expect(app.playEvents, hasLength(1));

    engine.complete(); // repeat one: seek(0) + play, accumulator resets
    await driveAt(0);
    for (var s = 1; s <= 50; s++) {
      await driveAt(s.toDouble());
    }
    expect(app.playEvents, hasLength(2));
  });

  test('duration 0 only fires on natural end', () async {
    final t = _track('1', durationMs: 0);
    await start(t);
    await driveAt(1);
    await driveAt(2);
    expect(app.playEvents, isEmpty);
    engine.complete();
    expect(app.playEvents, hasLength(1));
    expect(app.playEvents.single.durationSec, 0);
    expect(app.playEvents.single.listenedSec, closeTo(2, 0.01));
  });

  test('2x speed position deltas accumulate content-seconds', () async {
    await start(_track('1'));
    // 2 content-seconds per 1s wall sample (2x speed) reaches 50s after 25 steps.
    for (var s = 2; s <= 50; s += 2) {
      await driveAt(s.toDouble());
    }
    expect(app.playEvents, hasLength(1));
    expect(app.playEvents.single.listenedSec, closeTo(50, 0.01));
  });

  test('restored position initializes baseline, prior partial not credited', () async {
    final t = _track('1');
    app.queue = [t];
    app.index = 0;
    app.position = 60;
    app.playing = false;
    app.play();
    await _until(() => app.playing && app.track.key == t.key);
    await driveAt(60);
    await driveAt(61);
    engine.complete();
    expect(app.playEvents, hasLength(1));
    expect(app.playEvents.single.listenedSec, closeTo(1, 0.01));
  });

  test('clearPlaylog wipes events and the store', () async {
    await start(_track('1'));
    await driveAt(1);
    await driveAt(2);
    engine.complete();
    expect(app.playEvents, hasLength(1));
    app.clearPlaylog();
    expect(app.playEvents, isEmpty);
    final raw = jsonDecode(_logFile().readAsStringSync()) as Map;
    expect(raw['events'], isEmpty);
  });

  test('store caps events at 10,000 dropping oldest', () {
    final events = [
      for (var i = 0; i < 10001; i++)
        PlayEvent(
          ts: 1000 + i,
          key: 'k$i',
          title: 'T$i',
          artist: 'A',
          album: 'B',
          source: 'music',
          durationSec: 100,
          listenedSec: 50,
        ),
    ];
    final store = PlayLogStore(p.join(Directory.systemTemp.path, 'ypm_playlog_cap.json'));
    addTearDown(() {
      if (File(store.path).existsSync()) File(store.path).deleteSync();
    });
    store.save(events);
    final loaded = store.load();
    expect(loaded, hasLength(10000));
    expect(loaded.first.key, 'k1');
    expect(loaded.last.key, 'k10000');
  });

  test('aggregates: top 10, ties by most recent, 30-day local bars, history', () {
    PlayEvent ev(int ts, String key, String artist, String album,
            {double listened = 10}) =>
        PlayEvent(
          ts: ts,
          key: key,
          title: 'T $key',
          artist: artist,
          album: album,
          source: 'music',
          durationSec: 100,
          listenedSec: listened,
        );
    final base = DateTime(2026, 1, 10, 12).millisecondsSinceEpoch;
    final events = [
      ev(base, 'a', 'Art1', 'Alb1'),
      ev(base + 1000, 'b', 'Art1', 'Alb2'),
      ev(base + 2000, 'a', 'Art1', 'Alb1'),
      ev(base + 3000, 'b', 'Art2', 'Alb1'),
    ];
    final tracks = topTracks(events);
    expect(tracks.map((g) => g.id), ['b', 'a']); // tie 2:2, b more recent
    expect(tracks.first.plays, 2);
    final artists = topArtists(events);
    expect(artists.first.id, 'Art1');
    expect(artists.first.plays, 3);
    final albums = topAlbums(events);
    expect(albums.first.id, 'Alb1');
    expect(albums.first.plays, 3);
    expect(totalListenedSeconds(events), 40);

    final now = DateTime(2026, 2, 1, 23, 30);
    final today = DateTime(now.year, now.month, now.day);
    final localYesterday = today.subtract(const Duration(days: 1));
    final localOld = today.subtract(const Duration(days: 29));
    final tooOld = today.subtract(const Duration(days: 30));
    final barEvents = [
      ev(today.add(const Duration(hours: 1)).millisecondsSinceEpoch, 'x', 'A', 'B'),
      ev(today.add(const Duration(hours: 2)).millisecondsSinceEpoch, 'y', 'A', 'B'),
      ev(localYesterday.add(const Duration(hours: 3)).millisecondsSinceEpoch, 'z', 'A', 'B'),
      ev(localOld.add(const Duration(hours: 4)).millisecondsSinceEpoch, 'o', 'A', 'B'),
      ev(tooOld.add(const Duration(hours: 5)).millisecondsSinceEpoch, 'p', 'A', 'B'),
    ];
    final bars = last30DayPlays(barEvents, now: now);
    expect(bars, hasLength(30));
    expect(bars.last.day, today);
    expect(bars.last.plays, 2);
    expect(bars[28].plays, 1);
    expect(bars.first.plays, 1);
    final history = recentEvents(events);
    expect(history.first.key, 'b');
    expect(history.first.ts, base + 3000);
    expect(recentEvents(events, limit: 2), hasLength(2));
  });
}
