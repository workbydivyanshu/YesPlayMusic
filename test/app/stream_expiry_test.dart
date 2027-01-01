import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';

class _StubSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'music', name: 'Music');
  @override
  final ops = {Op.stream};

  final results = <m.AudioStream>[];
  var calls = 0;

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async {
    calls++;
    if (results.isEmpty) throw StateError('no stream queued');
    return results.length == 1 ? results.first : results.removeAt(0);
  }
}

class _Reporter extends Source {
  @override
  final info = const m.SourceInfo(id: 'reporter', name: 'Reporter');
  @override
  final ops = {Op.playEnded};

  final ended = <({String id, int playedMs})>[];

  @override
  Future<void> playEnded(
    m.Track track, {
    required DateTime startedAt,
    required int playedMs,
  }) async {
    ended.add((id: track.id, playedMs: playedMs));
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
  String? queuedKey;
  @override
  void Function()? onAudioDevicesChanged;
  @override
  Duration duration = Duration.zero;

  final opens =
      <({String url, Map<String, String> headers, Duration? start})>[];

  void at(double seconds) {
    onDuration?.call(const Duration(seconds: 213));
    onPosition?.call(Duration(milliseconds: (seconds * 1000).round()));
  }

  @override
  Future<void> open(
    m.AudioStream s, {
    required String key,
    bool play = true,
    Duration? start,
    String rg = 'no',
    double gainDb = 0,
  }) async {
    opens.add((url: s.url, headers: s.headers, start: start));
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

m.AudioStream _http(
  String url, {
  int? expiresAt,
  Map<String, String> headers = const {},
  String type = 'mp3',
}) =>
    m.AudioStream(url: url, type: type, headers: headers, expiresAt: expiresAt);

int _past() => DateTime.now().millisecondsSinceEpoch - 60000;
int _future(int seconds) =>
    DateTime.now().millisecondsSinceEpoch + seconds * 1000;

Track _track(String id) => Track.of(
  m.Track(
    id: id,
    name: 'Song $id',
    source: 'music',
    artists: const [m.Artist(id: 'a', name: 'Artist')],
    album: const m.Album(id: 'al', name: 'Album'),
    duration: 213000,
  ),
);

Future<void> _until(bool Function() done, {String? why}) async {
  for (var i = 0; i < 300; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail(why ?? 'condition was not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  late _Engine engine;
  late _StubSource src;
  late _Reporter reporter;

  setUp(() {
    AppState.prefetchDelay = const Duration(milliseconds: 1200);
    engine = _Engine();
    AppState.engineFactory = () => engine;
    app = AppState();
    app.clearQueue();
    src = _StubSource();
    app.sources.add(src);
    reporter = _Reporter();
    app.sources.add(reporter);
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
    AppState.prefetchDelay = const Duration(milliseconds: 1200);
  });

  Future<void> driveAt(double sec) async {
    for (var i = 0; i < 200; i++) {
      engine.at(sec);
      if ((app.position - sec).abs() < 0.001) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('position $sec was never accepted');
  }

  Future<void> playUntil(Track t) => _until(
    () => app.track.key == t.key && app.playing && engine.opens.isNotEmpty,
    why: 'track did not start',
  );

  test(
    'expired stream from the source is renewed once before opening',
    () async {
      src.results.addAll([
        _http('https://example.com/old.mp3', expiresAt: _past()),
        _http('https://example.com/new.mp3', headers: {'X-Fresh': '1'}),
      ]);
      final t = _track('1');
      app.playList([t]);
      await playUntil(t);
      expect(src.calls, 2);
      expect(engine.opens.map((o) => o.url), ['https://example.com/new.mp3']);
      expect(engine.opens.single.headers, {'X-Fresh': '1'});
    },
  );

  test('an already-expired renewal fails instead of looping', () async {
    src.results.add(_http('https://example.com/old.mp3', expiresAt: _past()));
    app.playList([_track('1')]);
    await _until(() => !app.playing, why: 'playback did not stop');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(engine.opens, isEmpty);
    expect(src.calls, greaterThanOrEqualTo(2));
    final calls = src.calls;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(src.calls, calls, reason: 'no renewal loop after failure');
  });

  test('seek renews an expired stream once, preserving position and listen session', () async {
    final deadline = _future(1);
    src.results.addAll([
      _http('https://example.com/first.mp3', expiresAt: deadline),
      _http('https://example.com/second.mp3', headers: {'X-Fresh': '2'}),
    ]);
    final t = _track('1');
    app.playList([t]);
    await playUntil(t);
    await driveAt(1);
    await driveAt(2);
    await _until(
      () => DateTime.now().millisecondsSinceEpoch >= deadline,
      why: 'stream did not expire',
    );
    app.seekTo(30);
    await _until(() => engine.opens.length == 2, why: 'stream not renewed');
    expect(engine.opens[1].url, 'https://example.com/second.mp3');
    expect(engine.opens[1].headers, {'X-Fresh': '2'});
    expect(engine.opens[1].start, const Duration(seconds: 30));

    await driveAt(30);
    await driveAt(31);
    await driveAt(32);
    app.clearQueue();
    // 1s before the seek + 2s after = 3s listened; the 28s jump is not listening.
    expect(reporter.ended, [(id: '1', playedMs: 3000)]);
  });

  test('completed local cache bypasses expiry renewal', () async {
    // Seed a completed download in the cache's on-disk layout (the test
    // binding's mock HttpClient cannot do real loopback downloads here).
    final key = '${app.cacheSpace('music')}/1';
    final stem = p.join(
      app.audioCache.dir,
      key.split('/').first,
      sha1.convert(utf8.encode(key)).toString().substring(0, 24),
    );
    File('$stem.mp3')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    File('$stem.json').writeAsStringSync(
      jsonEncode({
        'v': 1,
        'key': key,
        'file': p.basename('$stem.mp3'),
        'at': DateTime.now().millisecondsSinceEpoch,
        'type': 'mp3',
      }),
    );
    final cached = await app.audioCache.get(key);
    expect(cached, isNotNull);
    expect(cached!.url, startsWith('file:'));
    expect(cached.isExpired(), isFalse);

    src.results.add(_http('https://example.com/unused.mp3'));
    final t = _track('1');
    app.playList([t]);
    await playUntil(t);
    expect(src.calls, 0, reason: 'cached file plays without asking the source');
    expect(engine.opens.single.url, startsWith('file:'));
  });

  test('expired preloaded stream is bypassed for a fresh resolve', () async {
    AppState.prefetchDelay = const Duration(milliseconds: 10);
    final deadline = _future(1);
    src.results.addAll([
      _http('https://example.com/t1.m3u8', type: 'm3u8'),
      _http(
        'https://example.com/t2-old.m3u8',
        type: 'm3u8',
        expiresAt: deadline,
      ),
      _http('https://example.com/t2-new.m3u8', type: 'm3u8'),
    ]);
    // Unique ids: the completed-cache test seeded track '1' in the shared
    // per-process audio cache, which would shadow this load.
    final t1 = _track('pre1');
    app.playList([t1, _track('pre2')]);
    await playUntil(t1);
    await driveAt(1);
    await _until(() => src.calls >= 2, why: 'next track was not prefetched');
    await _until(
      () => DateTime.now().millisecondsSinceEpoch >= deadline,
      why: 'preloaded stream did not expire',
    );
    app.next();
    await _until(
      () => engine.opens.length == 2,
      why: 'second track did not open',
    );
    expect(engine.opens.map((o) => o.url), [
      'https://example.com/t1.m3u8',
      'https://example.com/t2-new.m3u8',
    ]);
    expect(src.calls, 3);
  });
}
