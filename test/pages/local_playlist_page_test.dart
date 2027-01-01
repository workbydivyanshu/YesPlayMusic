import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/pages/playlist.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import '../music/local_source_test.dart' show wav;
import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _FakeEngine implements PlaybackEngine {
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

void _clean() {
  final dir = Directory(AppState.supportDir());
  if (!dir.existsSync()) return;
  for (final e in dir.listSync()) {
    final n = p.basename(e.path);
    if (n == 'playlists.json' || n.startsWith('playlists.json.tmp')) {
      try {
        e.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(prepareEnv);
  late Directory music;

  setUp(() {
    _clean();
    music = Directory.systemTemp.createTempSync('ypm_lplist_page_');
    AppState.engineFactory = _FakeEngine.new;
  });
  tearDown(() {
    AppState.engineFactory = AudioEngine.new;
    _clean();
    if (music.existsSync()) music.deleteSync(recursive: true);
  });

  testWidgets('local playlist is listed in Library, opens, and plays', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    wav(
      p.join(music.path, 'a.wav'),
      info: {'INAM': 'First Track', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    wav(
      p.join(music.path, 'b.wav'),
      info: {'INAM': 'Second Track', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    final app = AppState();
    addTearDown(app.dispose);
    app.clearQueue();
    await t.runAsync(() => app.loadLibrary(folders: [music.path]));
    app.pluginsLoaded = true;
    app.setSource('local');
    final tracks = [
      for (final e in app.local!.entries) Track.of(app.local!.track(e)),
    ];
    final pl = app.createLocalPlaylist(
      'Offline Mix',
      trackKeys: [for (final tr in tracks) tr.key],
    );

    app.open('/library/playlists');
    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);

    expect(find.text('Offline Mix'), findsOneWidget);
    final path = AppState.remoteRoute('playlist', 'local', pl.id);
    app.open(path);
    await _frames(t);
    expect(find.byType(PlaylistPage), findsOneWidget);
    expect(find.text('Offline Mix'), findsWidgets);
    expect(find.text('First Track'), findsOneWidget);
    expect(find.text('Second Track'), findsOneWidget);

    // Play pill starts the local playlist queue from the store.
    t.widget<PlayPill>(find.byType(PlayPill).first).onTap!();
    await t.pump();
    expect(app.queueFrom, 'playlist:local/${pl.id}');
    expect(app.queue.map((x) => x.title), ['First Track', 'Second Track']);
    app.clearQueue();

    // Play from a row (double-tap) queues from that track's index.
    await t.tap(find.text('Second Track'));
    await t.pump(const Duration(milliseconds: 60));
    await t.tap(find.text('Second Track'));
    await _frames(t);
    expect(app.queueFrom, 'playlist:local/${pl.id}');
    expect(app.queue.map((x) => x.title), ['First Track', 'Second Track']);
    expect(app.index, 1);
    app.clearQueue();
  });

  testWidgets('local playlist rename/delete are available and persisted', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final pl = app.createLocalPlaylist('Original');
    app.open(AppState.remoteRoute('playlist', 'local', pl.id));
    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.byType(PlaylistPage), findsOneWidget);

    expect(await app.renamePlaylist('local', pl.id, 'Renamed'), isTrue);
    await _frames(t);
    expect(find.text('Renamed'), findsWidgets);

    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    expect(reloaded.localPlaylist(pl.id)!.title, 'Renamed');

    expect(await app.deletePlaylist('local', pl.id, 'Renamed'), isTrue);
    await _frames(t);
    final afterDelete = AppState();
    addTearDown(afterDelete.dispose);
    expect(afterDelete.hasLocalPlaylist(pl.id), isFalse);
    await t.pump(const Duration(seconds: 2)); // let toast timers expire
  });
}
