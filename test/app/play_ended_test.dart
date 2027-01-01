import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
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

/// Records playEnded / scrobble broadcasts like a reporting plugin would.
class _Reporter extends Source {
  @override
  final info = const m.SourceInfo(id: 'reporter', name: 'Reporter');
  @override
  final ops = {Op.playEnded, Op.scrobble};

  final ended = <({String id, int playedMs})>[];
  final scrobbled = <String>[];

  @override
  Future<void> playEnded(
    m.Track track, {
    required DateTime startedAt,
    required int playedMs,
  }) async {
    ended.add((id: track.id, playedMs: playedMs));
  }

  @override
  Future<void> scrobble(
    m.Track track, {
    required DateTime startedAt,
    required int playedMs,
  }) async {
    scrobbled.add(track.id);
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

Track _track(String id, {int durationMs = 213000}) => Track.of(
  m.Track(
    id: id,
    name: 'Song $id',
    source: 'music',
    artists: const [m.Artist(id: 'a', name: 'Artist')],
    album: const m.Album(id: 'al', name: 'Album'),
    duration: durationMs,
  ),
);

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
  late _Reporter reporter;

  setUp(() {
    engine = _Engine();
    AppState.engineFactory = () => engine;
    app = AppState();
    app.clearQueue();
    app.sources.add(_Music());
    reporter = _Reporter();
    app.sources.add(reporter);
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
  });

  /// Drive the fake engine to [sec], retrying until the position is accepted
  /// (the async track load may not have finished on the first reports).
  Future<void> driveAt(double sec) async {
    for (var i = 0; i < 200; i++) {
      engine.at(sec);
      if ((app.position - sec).abs() < 0.001) return;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('position $sec was never accepted');
  }

  Future<void> startPlaying(Track t) async {
    app.playList([t]);
    await _until(
      () => app.track.key == t.key && app.playing,
      why: 'track did not start',
    );
  }

  test('manual skip reports final listened time once; queue clear reports the next track once', () async {
    app.playList([_track('1'), _track('2')]);
    await _until(
      () => app.track.ref?.id == '1' && app.playing,
      why: 'first track did not start',
    );
    await driveAt(1);
    await driveAt(2);
    await driveAt(3);
    await driveAt(4);
    app.next();
    await _until(
      () => app.track.ref?.id == '2',
      why: 'second track did not load',
    );
    // The previous listen finishes when the new track's first position lands.
    await driveAt(1);
    expect(reporter.ended, [(id: '1', playedMs: 3000)]);
    expect(reporter.scrobbled, isEmpty);

    await driveAt(2);
    app.clearQueue();
    expect(reporter.ended, [
      (id: '1', playedMs: 3000),
      (id: '2', playedMs: 1000),
    ]);
    app.clearQueue();
    expect(
      reporter.ended,
      hasLength(2),
      reason: 'clearing again reports nothing',
    );
  });

  test(
    'repeat-one plays emit distinct playEnded events with actual listened ms',
    () async {
      app.setRepeatMode(RepeatMode.one);
      await startPlaying(_track('1'));
      await driveAt(1);
      await driveAt(2);
      await driveAt(3);
      await driveAt(4);
      engine.onCompleted?.call();
      expect(reporter.ended, [(id: '1', playedMs: 3000)]);

      await driveAt(1);
      await driveAt(2);
      await driveAt(3);
      engine.onCompleted?.call();
      expect(reporter.ended, [
        (id: '1', playedMs: 3000),
        (id: '1', playedMs: 2000),
      ]);
    },
  );

  test('short track reports playEnded but never scrobbles', () async {
    await startPlaying(_track('1', durationMs: 20000));
    await driveAt(1);
    await driveAt(2);
    await driveAt(3);
    await driveAt(4);
    await driveAt(5);
    await driveAt(6);
    app.clearQueue();
    expect(reporter.ended, [(id: '1', playedMs: 5000)]);
    expect(reporter.scrobbled, isEmpty);
  });
}
