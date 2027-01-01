import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LyricsSource extends Source {
  _LyricsSource(this.lrc);
  final String lrc;
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'local', name: 'local');
  @override
  final Set<String> ops = {Op.stream, Op.lyrics};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
  @override
  Future<m.Lyrics> lyrics(String id) async => m.Lyrics(lrc: lrc);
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
  void Function()? onAudioDevicesChanged;
  @override
  String? queuedKey;
  @override
  Duration duration = Duration.zero;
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
  Future<void> setRate(double rate) async {}
  @override
  Future<List<({String id, String name})>> audioDevices() async => const [];
  @override
  Future<void> setAudioDevice(String deviceId) async {}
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

void main() {
  setUpAll(prepareEnv);
  late AppState app;
  final prefs = File(p.join(AppState.supportDir(), 'prefs.json'));

  setUp(() {
    if (prefs.existsSync()) prefs.deleteSync();
    AppState.engineFactory = () => _Engine();
    app = AppState();
    app.clearQueue();
    app.sources.add(_LyricsSource('[00:01.00]First line\n[00:03.00]Second line'));
    app.playList([
      Track.of(
        const m.Track(
          id: 's9',
          name: 'S9 Song',
          source: 'local',
          duration: 60000,
        ),
      ),
    ]);
    app.openNowPlaying(NpTab.lyrics);
  });
  tearDown(() {
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
  });

  Future<void> frames(WidgetTester t, [int n = 10]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  double controlsOpacity(WidgetTester t, Finder f) {
    final anim = find.ancestor(
      of: f,
      matching: find.byType(AnimatedOpacity),
    );
    return t.widget<AnimatedOpacity>(anim.first).opacity;
  }

  testWidgets('lyric auto-hide hides player controls after 10s idle, wakes on pointer',
      (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));
    app.setLyricAutoHide(true);
    await t.pumpWidget(appFor(app, locale: const Locale('en')));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 400));
    final topLabel = find.text(l.npTitle).first;
    expect(controlsOpacity(t, topLabel), 1);

    await t.pump(const Duration(seconds: 9));
    expect(controlsOpacity(t, topLabel), 1);
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 300));
    expect(controlsOpacity(t, topLabel), 0);

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(500, 500));
    await mouse.moveTo(const Offset(520, 520));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(controlsOpacity(t, topLabel), 1);
    await mouse.removePointer();
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('auto-hide is off by default', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));
    expect(app.lyricAutoHide, isFalse);
    await t.pumpWidget(appFor(app, locale: const Locale('en')));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump(const Duration(milliseconds: 400));
    final topLabel = find.text(l.npTitle).first;
    await t.pump(const Duration(seconds: 12));
    expect(controlsOpacity(t, topLabel), 1);
  });

  testWidgets('lyrics header has share button and control dialog exposes scale/auto-hide',
      (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));
    await t.pumpWidget(appFor(app, locale: const Locale('en')));
    await t.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 40 && !app.hasLyrics; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(app.hasLyrics, isTrue);
    await frames(t);
    expect(find.byKey(const ValueKey('lyrics-share')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('np-seg-more')));
    await frames(t, 4);
    await t.tap(find.text(l.lyricsControlTitle));
    await frames(t, 4);
    expect(find.text(l.lyricsTextScale), findsOneWidget);
    expect(find.text(l.lyricsAutoHide), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
  });
}
