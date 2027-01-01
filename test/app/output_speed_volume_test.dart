import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/system_volume.dart';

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
  int opens = 0;
  final rates = <double>[];
  final eqs = <EqSettings>[];
  final deviceCalls = <String>[];
  List<({String id, String name})> devices = [];
  String audioDevice = '';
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
  }) async {
    opens++;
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
  Future<void> setEq(EqSettings s) async => eqs.add(s);
  @override
  Future<void> setRate(double rate) async => rates.add(rate);
  @override
  Future<List<({String id, String name})>> audioDevices() async => devices;
  @override
  Future<void> setAudioDevice(String deviceId) async {
    audioDevice = deviceId;
    deviceCalls.add(deviceId);
  }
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

File _prefs() => File(p.join(AppState.supportDir(), 'prefs.json'));
void _clean() {
  final f = _prefs();
  if (f.existsSync()) f.deleteSync();
}

Future<void> _until(bool Function() done, {String? why}) async {
  for (var i = 0; i < 200; i++) {
    if (done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail(why ?? 'condition not reached');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(_clean);
  tearDown(_clean);

  test('parseAudioDevices handles mpv audio-device-list JSON', () {
    final list = parseAudioDevices(
      jsonEncode([
        {'name': 'auto', 'description': 'Autoselect device'},
        {'name': 'alsa/out', 'description': 'ALSA Output'},
        {'name': 'broken'},
        'nope',
      ]),
    );
    expect(list.map((d) => d.id), ['auto', 'alsa/out', 'broken']);
    expect(list.first.name, 'Autoselect device');
    expect(list[2].name, 'broken');
    expect(parseAudioDevices('not json'), isEmpty);
    expect(parseAudioDevices('{}'), isEmpty);
  });

  test('playback rate clamps, persists and is restored across tracks', () async {
    final engine = _Engine();
    AppState.engineFactory = () => engine;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    final app = AppState();
    addTearDown(app.dispose);
    expect(app.playbackRate, 1.0);

    app.setPlaybackRate(1.5);
    expect((jsonDecode(_prefs().readAsStringSync()) as Map)['playbackRate'], 1.5);
    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.playbackRate, 1.5);
    restarted.setPlaybackRate(99);
    expect(restarted.playbackRate, 2.0);
    restarted.setPlaybackRate(0.01);
    expect(restarted.playbackRate, 0.5);
    restarted.setPlaybackRate(double.nan);
    expect(restarted.playbackRate, 1.0);
    restarted.setPlaybackRate(1.25);

    app.sources.add(_Music());
    app.clearQueue();
    app.setPlaybackRate(1.25);
    app.playList([
      Track.of(
        const m.Track(id: 'a', name: 'A', source: 'music', duration: 1000),
      ),
      Track.of(
        const m.Track(id: 'b', name: 'B', source: 'music', duration: 1000),
      ),
    ]);
    await _until(() => engine.opens > 0);
    expect(engine.rates, contains(1.25));
    app.next();
    await _until(() => engine.opens > 1);
    // Speed property is engine-global and persists across the track change.
    expect(engine.rates.last, 1.25);
    app.clearQueue();
  });

  test('saved audio device missing from list falls back to auto and clears pref', () async {
    AppState.engineFactory = () => _Engine();
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    _prefs()
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'audioDevice': 'gone'}));
    final engine = _Engine()..devices = [(id: 'a', name: 'Device A')];
    AppState.engineFactory = () => engine;
    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_Music());
    app.playList([Track.of(
      const m.Track(id: 'a', name: 'A', source: 'music', duration: 1000),
    )]);
    await _until(() => engine.opens > 0);
    expect(app.audioDevice, 'gone');

    await app.refreshAudioDevices();
    expect(app.audioDevice, '');
    expect((jsonDecode(_prefs().readAsStringSync()) as Map)['audioDevice'], '');
    expect(engine.audioDevice, '');
    expect(app.audioDevices.single.id, 'a');

    // Selecting a valid device applies it.
    app.setAudioDevice('a');
    expect(engine.audioDevice, 'a');
    expect((jsonDecode(_prefs().readAsStringSync()) as Map)['audioDevice'], 'a');
    await app.refreshAudioDevices();
    expect(app.audioDevice, 'a');
    expect(engine.audioDevice, 'a');
    app.clearQueue();
  });

  test('device-loss observer auto-pauses playback and clears the device', () async {
    final engine = _Engine()
      ..devices = [(id: 'a', name: 'A'), (id: 'b', name: 'B')];
    AppState.engineFactory = () => engine;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_Music());
    app.playList([Track.of(
      const m.Track(id: '1', name: 'One', source: 'music', duration: 1000),
    )]);
    await _until(() => engine.opens > 0);
    await app.refreshAudioDevices();
    app.setAudioDevice('a');
    expect(app.playing, isTrue);
    expect(engine.audioDevice, 'a');

    // The device disappears from mpv's list; observer fires.
    engine.devices = [(id: 'b', name: 'B')];
    engine.onAudioDevicesChanged!.call();
    await _until(() => !app.playing);
    expect(app.audioDevice, '');
    expect(engine.audioDevice, '');
    expect((jsonDecode(_prefs().readAsStringSync()) as Map)['audioDevice'], '');
    app.clearQueue();
  });

  test('pactl output parsing fixtures', () {
    expect(
      parsePactlVolumePercent(
        'Volume: front-left: 65536 / 100% / 0.00 dB,   front-right: 65536 / 100% / 0.00 dB\n        balance 0.00\n',
      ),
      100,
    );
    expect(
      parsePactlVolumePercent(
        'Volume: front-left: 32768 /  50% / -18.06 dB,   front-right: 32768 /  50% / -18.06 dB',
      ),
      50,
    );
    expect(parsePactlVolumePercent('no volume line'), isNull);
    expect(parsePactlMute('Mute: yes\n'), isTrue);
    expect(parsePactlMute('Mute: no\n'), isFalse);
    expect(parsePactlMute(''), isNull);
  });

  test('system volume sends pactl commands through the fake runner', () async {
    final calls = <List<String>>[];
    Future<ProcessResult> run(String exe, List<String> args) async {
      calls.add([exe, ...args]);
      if (args.first == 'get-default-sink') {
        return ProcessResult(0, 0, 'alsa_output.default\n', '');
      }
      return ProcessResult(0, 0, '', '');
    }

    final sv = SystemVolume(run: run);
    expect(await sv.probe(), isTrue);
    expect(sv.available, isTrue);
    await sv.setVolumePercent(150);
    await sv.setVolumePercent(42);
    await sv.setMute(true);
    await sv.setMute(false);
    expect(calls, [
      ['pactl', 'get-default-sink'],
      ['pactl', 'set-sink-volume', '@DEFAULT_SINK@', '100%'],
      ['pactl', 'set-sink-volume', '@DEFAULT_SINK@', '42%'],
      ['pactl', 'set-sink-mute', '@DEFAULT_SINK@', '1'],
      ['pactl', 'set-sink-mute', '@DEFAULT_SINK@', '0'],
    ]);

    final failing = SystemVolume(run: (exe, args) async {
      if (args.first == 'get-default-sink') {
        return ProcessResult(1, 1, '', 'no server');
      }
      return ProcessResult(0, 0, '', '');
    });
    expect(await failing.probe(), isFalse);
    expect(failing.available, isFalse);
  });

  test('AppState system volume toggle routes slider and mute to pactl', () async {
    final calls = <List<String>>[];
    Future<ProcessResult> run(String exe, List<String> args) async {
      calls.add([exe, ...args]);
      if (args.first == 'get-default-sink') {
        return ProcessResult(0, 0, 'sink0\n', '');
      }
      return ProcessResult(0, 0, '', '');
    }

    final app = AppState();
    addTearDown(app.dispose);
    app.systemVolumeController = SystemVolume(run: run);
    await app.probeSystemVolume();
    expect(app.systemVolumeAvailable, isTrue);
    expect(app.systemVolume, isFalse);

    app.setVolume(0.3);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(calls.where((c) => c[1] == 'set-sink-volume'), isEmpty);

    app.setSystemVolume(true);
    expect((jsonDecode(_prefs().readAsStringSync()) as Map)['systemVolume'], true);
    app.setVolume(0.42);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      calls.any(
        (c) =>
            c.length == 4 &&
            c[0] == 'pactl' &&
            c[1] == 'set-sink-volume' &&
            c[2] == '@DEFAULT_SINK@' &&
            c[3] == '42%',
      ),
      isTrue,
      reason: '$calls',
    );
    app.toggleMute();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      calls.any(
        (c) =>
            c.length == 4 &&
            c[1] == 'set-sink-mute' &&
            c[2] == '@DEFAULT_SINK@' &&
            c[3] == '1',
      ),
      isTrue,
      reason: '$calls',
    );
    app.toggleMute();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      calls.any(
        (c) =>
            c.length == 4 &&
            c[1] == 'set-sink-mute' &&
            c[2] == '@DEFAULT_SINK@' &&
            c[3] == '0',
      ),
      isTrue,
      reason: '$calls',
    );
  });
}
