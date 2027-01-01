import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../pages/pages_smoke_test.dart' show appFor, prepareEnv;

import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/plugin/plugin_source.dart';
import 'package:yesplaymusic/state.dart';

class _Music extends Source {
  @override
  final info = const m.SourceInfo(id: 'music', name: 'Music');
  @override
  final ops = {Op.stream, Op.lyrics};

  final lyricsById = <String, m.Lyrics>{};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///music/$id.flac', type: 'flac');

  @override
  Future<m.Lyrics> lyrics(String id) async =>
      lyricsById[id] ?? const m.Lyrics();
}

class _LocalFake extends Source {
  @override
  final info = const m.SourceInfo(id: 'local', name: 'Local');
  @override
  final ops = {Op.lyrics, Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file://$id', type: 'flac');

  @override
  Future<m.Lyrics> lyrics(String id) async =>
      const m.Lyrics(lrc: '[00:01.00]sidecar line');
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

const _providerJs = '''
let calls = 0;
export async function lookupLyrics({ title }) {
  calls++;
  if (title === 'Provider Song') return { format: 'text', text: 'provider line one\\nprovider line two' };
  if (title === 'Timed Song') return { lrc: '[00:01.00]timed line\\n[00:03.00]second line' };
  if (title === 'Local Song') return { format: 'text', text: 'provider should not win' };
  return null;
}
export function lookupCalls() { return calls; }
''';

Track _track(String id, String title, {String source = 'music'}) => Track.of(
  m.Track(
    id: id,
    name: title,
    source: source,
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
  setUpAll(prepareEnv);

  late AppState app;
  late _Music music;
  late String fixtureDir;
  const pluginId = 'lyrics.test';

  PluginSource plugin() => app.plugins.singleWhere((s) => s.id == pluginId);

  setUp(() async {
    AppState.engineFactory = _Engine.new;
    app = AppState();
    app.clearQueue();
    music = _Music();
    app.sources.add(music);
    if (app.sources['local'] == null) {
      app.sources.add(_LocalFake());
    }
    fixtureDir = p.join(AppState.pluginsDir(), pluginId);
    Directory(fixtureDir).createSync(recursive: true);
    File(p.join(fixtureDir, 'plugin.json')).writeAsStringSync(
      jsonEncode({
        'id': pluginId,
        'name': 'LyricsFX',
        'version': '1.0.0',
        'main': 'index.js',
      }),
    );
    File(p.join(fixtureDir, 'index.js')).writeAsStringSync(_providerJs);
    await app.loadPlugins();
    if (app.lyricsProvider.isNotEmpty) {
      app.setLyricsProvider('');
    }
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
    AppState.prefetchDelay = const Duration(milliseconds: 1200);
    try {
      Directory(fixtureDir).deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> playUntilLyrics(Track t) async {
    app.playList([t]);
    await _until(
      () => app.track.key == t.key && app.lyricLines.isNotEmpty,
      why: 'lyrics did not settle',
    );
  }

  test('selected provider wins for online tracks; untimed lines do not anchor or seek', () async {
    expect(app.lyricsProviderPlugins.map((s) => s.id), [pluginId]);
    music.lyricsById['src1'] = const m.Lyrics(lrc: '[00:01.00]source line');
    app.setLyricsProvider(pluginId);
    await playUntilLyrics(_track('src1', 'Provider Song'));

    expect(app.lyricLines.map((l) => l.text), [
      'provider line one',
      'provider line two',
    ]);
    final snapshot = app.playerLyricsSnapshot()['lyrics'] as Map;
    expect(snapshot['untimed'], isTrue);

    app.position = 5;
    expect(app.lyricAnchorIndex, -1);
    app.seekLyric(0);
    expect(app.position, 5);
    expect(await plugin().invoke('lookupCalls'), 1);
  });

  test('timed provider lyrics anchor and seek normally', () async {
    app.setLyricsProvider(pluginId);
    await playUntilLyrics(_track('src9', 'Timed Song'));
    expect(app.lyricLines.map((l) => l.text), ['timed line', 'second line']);
    final snapshot = app.playerLyricsSnapshot()['lyrics'] as Map;
    expect(snapshot.containsKey('untimed'), isFalse);

    app.position = 2;
    expect(app.lyricAnchorIndex, 0);
    app.seekLyric(1);
    expect(app.position, 3);
  });

  test('provider miss falls back to the track source lyrics', () async {
    music.lyricsById['src1'] = const m.Lyrics(lrc: '[00:01.00]source line');
    app.setLyricsProvider(pluginId);
    await playUntilLyrics(_track('src1', 'Other Song'));
    expect(app.lyricLines.map((l) => l.text), ['source line']);
  });

  test('local sidecar wins and the provider is not consulted', () async {
    app.setLyricsProvider(pluginId);
    await playUntilLyrics(
      _track('/music/local.flac', 'Local Song', source: 'local'),
    );
    expect(app.lyricLines.map((l) => l.text), ['sidecar line']);
    expect(await plugin().invoke('lookupCalls'), 0);
  });

  test('changing the provider reloads lyrics without seeking', () async {
    music.lyricsById['src1'] = const m.Lyrics(lrc: '[00:01.00]source line');
    await playUntilLyrics(_track('src1', 'Provider Song'));
    expect(app.lyricLines.single.text, 'source line');

    app.position = 42;
    app.setLyricsProvider(pluginId);
    await _until(
      () =>
          app.lyricLines.isNotEmpty &&
          app.lyricLines.first.text == 'provider line one',
      why: 'provider lyrics did not reload',
    );
    expect(app.position, 42);
  });

  test('provider lookups never run during prefetch', () async {
    AppState.prefetchDelay = const Duration(milliseconds: 10);
    music.lyricsById['cur'] = const m.Lyrics(lrc: '[00:01.00]current line');
    music.lyricsById['next'] = const m.Lyrics(
      lrc: '[00:01.00]next source line',
    );
    app.setLyricsProvider(pluginId);
    app.playList([
      _track('cur', 'Other Song'),
      _track('next', 'Provider Song'),
    ]);
    await _until(
      () => app.track.ref?.id == 'cur' && app.lyricLines.isNotEmpty,
      why: 'current lyrics did not settle',
    );
    expect(await plugin().invoke('lookupCalls'), 1);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(
      await plugin().invoke('lookupCalls'),
      1,
      reason: 'the queued Provider Song must not trigger a provider lookup',
    );
  });

  testWidgets('settings shows the lyrics source picker', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(appFor(app));
    app.open('/settings');
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 80));
    }
    await t.scrollUntilVisible(find.text('歌词来源'), 160);
    await t.pump();
    expect(find.text('歌词来源'), findsOneWidget);
    expect(find.text('歌曲原有歌词'), findsOneWidget);

    await t.tap(find.text('歌曲原有歌词'));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('LyricsFX'), findsOneWidget);
    await t.tap(find.text('LyricsFX'));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 80));
    }
    expect(app.lyricsProvider, pluginId);
    expect(t.takeException(), isNull);
    // Flush AppState debounce / toast timers before the test ends.
    await t.pump(const Duration(seconds: 3));
  });

  test('provider choice persists in prefs', () async {
    app.setLyricsProvider(pluginId);
    final prefs = jsonDecode(
      File(p.join(AppState.supportDir(), 'prefs.json')).readAsStringSync(),
    ) as Map<String, Object?>;
    expect(prefs['lyricsProvider'], pluginId);
    final app2 = AppState();
    try {
      expect(app2.lyricsProvider, pluginId);
    } finally {
      app2.dispose();
    }
  });
}
