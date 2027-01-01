import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _Music extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'local', name: 'local');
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

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

Track _localTrack(String id) => Track.of(
  m.Track(id: id, name: 'Song $id', source: 'local', duration: 100000),
);

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(prepareEnv);

  setUp(() {
    toast.value = null;
  });

  testWidgets('queue panel has lock toggle, filter, save, and play-at index', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    AppState.engineFactory = _Engine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);

    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_Music());
    app.clearQueue();
    app.playList([
      _localTrack('1'),
      _localTrack('2'),
      _localTrack('3'),
      _localTrack('4'),
    ]);
    app.openNowPlaying(NpTab.queue);

    await t.pumpWidget(appFor(app, locale: const Locale('en')));
    await _frames(t);
    final l = lookupAppLocalizations(const Locale('en'));

    expect(find.byKey(const ValueKey('queue-lock')), findsOneWidget);
    expect(find.byKey(const ValueKey('queue-save')), findsOneWidget);
    expect(
      t.widget<FilterPill>(find.byType(FilterPill)).placeholder,
      l.queueFilterPlaceholder,
    );
    expect(find.text('Song 2'), findsOneWidget);
    expect(find.text('Song 3'), findsOneWidget);

    // Up-next filter view works while locked or unlocked.
    await t.enterText(find.byType(EditableText), 'Song 3');
    await _frames(t);
    expect(find.text('Song 3'), findsWidgets);
    expect(find.text('Song 2'), findsNothing);
    await t.enterText(find.byType(EditableText), '');
    await _frames(t);

    // Lock, then save the queue as a local playlist from the panel.
    await t.tap(find.byKey(const ValueKey('queue-lock')));
    await _frames(t);
    expect(app.queueLocked, isTrue);

    await t.tap(find.byKey(const ValueKey('queue-save')));
    await _frames(t);
    expect(find.text(l.queueSavePlaylist), findsWidgets);
    await t.enterText(find.byType(EditableText).last, 'Saved Queue');
    await _frames(t);
    await t.tap(find.text(l.actionSave).last);
    await _frames(t);
    expect(app.localPlaylists.map((p) => p.title), contains('Saved Queue'));
    expect(
      app.localPlaylists.last.trackKeys,
      ['local:1', 'local:2', 'local:3', 'local:4'],
    );

    // Play-at index stays allowed while locked: single click on a queue row.
    await t.tap(find.text('Song 3'));
    await _frames(t);
    expect(app.queueLocked, isTrue);
    expect(app.index, 2);

    await t.tap(find.byKey(const ValueKey('queue-lock')));
    await _frames(t);
    expect(app.queueLocked, isFalse);
    app.playQueueAt(2);
    expect(app.index, 2);
    await t.pump(const Duration(seconds: 2)); // expire toast timers
  });

  testWidgets('single-click play is blocked while the queue is locked', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    AppState.engineFactory = _Engine.new;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    final alpha = Track.of(
      const m.Track(id: 'alpha', name: 'Alpha', source: 'local', duration: 1000),
    );
    app.library.tracks = [alpha];
    app.sources.add(_Music());
    app.playList([_localTrack('seed')]);
    app.toggleQueueLock();
    final before = [for (final x in app.queue) x.key];

    await t.pumpWidget(
      appFor(app, child: const LibraryPage(tab: 'songs'), locale: const Locale('en')),
    );
    await _frames(t);
    final center = t.getCenter(find.text('Alpha'));
    await t.tapAt(center);
    await _frames(t);

    expect([for (final x in app.queue) x.key], before);
    expect(toast.value, L.queueLocked);
    await t.pump(const Duration(seconds: 2));
  });
}
