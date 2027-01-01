import 'package:flutter_test/flutter_test.dart';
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
  var failAfterFirst = false;
  var calls = 0;

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async {
    calls++;
    if (failAfterFirst && calls > 1) throw StateError('source down');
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

  final opens = <({String url, Duration? start})>[];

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
    opens.add((url: s.url, start: start));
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

m.AudioStream _stream(String url) =>
    m.AudioStream(url: url, type: 'mp3', headers: {'X-Url': url});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  late _Engine engine;
  late _StubSource src;
  late _Reporter reporter;

  setUp(() {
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

  test('interruption reopens once at the confirmed position and keeps the listen session', () async {
    src.results.addAll([
      _stream('https://example.com/one.mp3'),
      _stream('https://example.com/two.mp3'),
    ]);
    final t = _track('1');
    app.playList([t]);
    await playUntil(t);
    await driveAt(1);
    await driveAt(2);

    engine.onInterrupted!(2500);
    await _until(() => engine.opens.length == 2, why: 'stream not reopened');
    expect(engine.opens[1].url, 'https://example.com/two.mp3');
    expect(engine.opens[1].start, const Duration(milliseconds: 2500));
    expect(reporter.ended, isEmpty, reason: 'recovery must not end the play');

    await driveAt(3);
    await driveAt(4);
    app.clearQueue();
    // 1s before the interruption + 2s after = 3s of one continuous listen.
    expect(reporter.ended, [(id: '1', playedMs: 3000)]);
  });

  test(
    'a second interruption on the same listen advances instead of looping',
    () async {
      src.results.addAll([
        _stream('https://example.com/one.mp3'),
        _stream('https://example.com/two.mp3'),
      ]);
      final t = _track('1');
      app.playList([t]);
      await playUntil(t);
      await driveAt(1);
      await driveAt(2);

      engine.onInterrupted!(2000);
      await _until(() => engine.opens.length == 2, why: 'stream not reopened');
      await driveAt(3);
      engine.onInterrupted!(3000);
      await _until(
        () => reporter.ended.isNotEmpty,
        why: 'exhausted recovery did not advance',
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(engine.opens, hasLength(2), reason: 'no further reopen attempts');
      expect(reporter.ended, [(id: '1', playedMs: 2000)]);
    },
  );

  test('recovery failure surfaces as completion instead of looping', () async {
    src.results.add(_stream('https://example.com/one.mp3'));
    src.failAfterFirst = true;
    final t = _track('1');
    app.playList([t]);
    await playUntil(t);
    await driveAt(1);
    await driveAt(2);

    engine.onInterrupted!(2000);
    await _until(
      () => reporter.ended.isNotEmpty,
      why: 'failed recovery did not advance',
    );
    expect(reporter.ended, [(id: '1', playedMs: 1000)]);
    expect(engine.opens, hasLength(1));
  });

  test('natural repeat-one completion restores the single recovery budget for the next loop', () async {
    src.results.addAll([
      _stream('https://example.com/one.mp3'),
      _stream('https://example.com/two.mp3'),
      _stream('https://example.com/three.mp3'),
    ]);
    final t = _track('1');
    app.playList([t]);
    await playUntil(t);
    app.setRepeatMode(RepeatMode.one);

    await driveAt(1);
    await driveAt(2);
    engine.onInterrupted!(2500);
    await _until(() => engine.opens.length == 2, why: 'first loop not reopened');
    await driveAt(3);
    await driveAt(4);

    // Natural end of loop 1 reports final listen and starts loop 2 with a fresh budget.
    engine.onCompleted!();
    await _until(() => reporter.ended.length == 1, why: 'loop 1 did not end');
    expect(reporter.ended.single, (id: '1', playedMs: 3000));

    await driveAt(1);
    await driveAt(2);
    engine.onInterrupted!(2200);
    await _until(() => engine.opens.length == 3, why: 'second loop did not reopen');
    expect(engine.opens[2].url, 'https://example.com/three.mp3');
    expect(engine.opens[2].start, const Duration(milliseconds: 2200));

    // Loop 2 still allows only one recovery.
    await driveAt(3);
    engine.onInterrupted!(3100);
    await _until(() => reporter.ended.length == 2, why: 'loop 2 exhaustion did not settle');
    expect(engine.opens, hasLength(3));
  });
}
