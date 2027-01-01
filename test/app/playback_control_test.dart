import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/plugin_settings.dart';
import 'package:yesplaymusic/pages/plugin_ui.dart';
import 'package:yesplaymusic/plugin/manifest.dart';
import 'package:yesplaymusic/plugin/plugin_source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import '../pages/pages_smoke_test.dart' show appFor, prepareEnv;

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

const _controlJs = '''
export async function play() { return await host.player.play(); }
export async function pause() { return await host.player.pause(); }
export async function slowPlay() {
  await new Promise((r) => setTimeout(r, 150));
  return await host.player.play();
}
''';

String _writeControlPlugin(
  String dir, {
  List<String> player = const ['control', 'state'],
  String version = '1.0.0',
}) {
  File(p.join(dir, 'plugin.json'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      jsonEncode({
        'id': 'control.test',
        'name': 'Control Fixture',
        'version': version,
        'main': 'index.js',
        'permissions': {'player': player},
      }),
    );
  File(p.join(dir, 'index.js')).writeAsStringSync(_controlJs);
  return dir;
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

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEnv);

  late AppState app;
  late _Engine engine;
  late String fixtureDir;
  const id = 'control.test';

  PluginSource plugin() => app.plugins.singleWhere((s) => s.id == id);

  setUp(() async {
    engine = _Engine();
    AppState.engineFactory = () => engine;
    app = AppState();
    app.clearQueue();
    app.sources.add(_Music());
    fixtureDir = _writeControlPlugin(p.join(AppState.pluginsDir(), id));
    await app.loadPlugins();
    // prefs 文件在同一测试进程里共享：每例从无授权开始（若上例留了授权先撤销）。
    if (app.allowPlayback.contains(id)) {
      await app.setAllowPlayback(id, false);
    }
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
    try {
      Directory(fixtureDir).deleteSync(recursive: true);
    } catch (_) {}
  });

  test('default denied even when the manifest declares control', () async {
    expect(plugin().manifest.player, contains('control'));
    expect(app.isPlaybackAllowed(id), isFalse);
    app.playList([_track('1')]);
    app.pause();
    await expectLater(plugin().invoke('play'), throwsA(anything));
    expect(app.playing, isFalse);
  });

  test(
    'granted play/pause are not toggles and respect current state',
    () async {
      await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
      expect(app.isPlaybackAllowed(id), isTrue);

      app.playList([_track('1')]);
      app.pause();
      await plugin().invoke('play');
      expect(app.playing, isTrue);
      await plugin().invoke('play');
      expect(
        app.playing,
        isTrue,
        reason: 'play when playing must not toggle off',
      );
      await plugin().invoke('pause');
      expect(app.playing, isFalse);
      await plugin().invoke('pause');
      expect(app.playing, isFalse);
    },
  );

  test('revoke is immediate for an in-flight play request', () async {
    await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
    app.playList([_track('1')]);
    app.pause();

    final slow = plugin().invoke('slowPlay');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await app.setAllowPlayback(id, false);
    await expectLater(slow, throwsA(anything));
    expect(app.playing, isFalse);
    expect(app.isPlaybackAllowed(id), isFalse);
  });

  test(
    'grant requires the shown manifest instance and control declared',
    () async {
      final other = PluginManifest.parse(
        jsonEncode({
          'id': id,
          'name': 'Control Fixture',
          'version': '1.0.0',
          'main': 'index.js',
          'permissions': {
            'player': ['control', 'state'],
          },
        }),
      );
      await expectLater(
        app.setAllowPlayback(id, true, expectedManifest: other),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('permission not granted'),
          ),
        ),
      );
      expect(app.isPlaybackAllowed(id), isFalse);
    },
  );

  test('grant persists across AppState instances via prefs', () async {
    await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
    final app2 = AppState();
    try {
      expect(app2.allowPlayback, contains(id));
      expect(app2.isPlaybackAllowed(id), isTrue);
    } finally {
      app2.dispose();
    }
  });

  test(
    'failed revoke save blocks control for the rest of the session',
    () async {
      await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
      // prefs.json is now written atomically (temp file + rename in the same
      // directory), so a read-only file no longer blocks the save; make the
      // directory non-writable to exercise the same save-failure path.
      final dir = Directory(AppState.supportDir());
      await Process.run('chmod', ['555', dir.path]);
      try {
        await expectLater(app.setAllowPlayback(id, false), throwsA(anything));
        // 写盘失败后 prefs 里可能还留着授权，但本会话必须继续阻断。
        expect(app.isPlaybackAllowed(id), isFalse);
      } finally {
        await Process.run('chmod', ['755', dir.path]);
      }
      await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
      expect(app.isPlaybackAllowed(id), isTrue);
    },
  );

  test('same-origin update keeps the grant; cross-origin and control-drop clear it; uninstall clears it', () async {
    final tmp = Directory.systemTemp.createTempSync('ypm_control_retain_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final dirA = _writeControlPlugin(p.join(tmp.path, 'a'));
    final dirB = _writeControlPlugin(p.join(tmp.path, 'b'));

    await app.uninstallPlugin(id, plugin().dir);
    expect(app.allowPlayback, isNot(contains(id)));

    final pkgA = await app.fetchPluginFolder(dirA);
    await app.installPluginPackage(pkgA);
    expect(app.allowPlayback, isNot(contains(id)), reason: 'fresh install');
    await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
    expect(app.isPlaybackAllowed(id), isTrue);

    _writeControlPlugin(dirA, version: '1.1.0');
    await app.syncLocalPlugin(id);
    expect(plugin().manifest.info.version, '1.1.0');
    expect(
      app.isPlaybackAllowed(id),
      isTrue,
      reason: 'same-origin update keeps the grant',
    );

    final pkgB = await app.fetchPluginFolder(dirB);
    await app.installPluginPackage(pkgB);
    expect(
      app.allowPlayback,
      isNot(contains(id)),
      reason: 'different local folder replaces, grant cleared',
    );

    await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
    _writeControlPlugin(dirB, player: const ['state'], version: '1.1.0');
    await app.syncLocalPlugin(id);
    expect(
      app.allowPlayback,
      isNot(contains(id)),
      reason: 'manifest dropping control clears the grant',
    );

    // Re-adding a permission is a permissionsGrow on sync (the UI shows a
    // review dialog); the direct install below is that confirmed path.
    _writeControlPlugin(dirB, version: '1.2.0');
    await app.installPluginPackage(await app.fetchPluginFolder(dirB));
    await app.setAllowPlayback(id, true, expectedManifest: plugin().manifest);
    await app.uninstallPlugin(id, plugin().dir);
    expect(app.allowPlayback, isNot(contains(id)), reason: 'uninstall clears');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('settings toggle grants after save and revokes on save', (
    t,
  ) async {
    await t.runAsync(() async {
      app.playList([_track('1')]);
    });
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final probe = GlobalKey();
    await t.pumpWidget(
      appFor(
        app,
        child: SizedBox.expand(key: probe),
        locale: const Locale('zh'),
      ),
    );
    await _frames(t);

    showPluginSettings(
      probe.currentContext!,
      plugin().manifest,
      plugin().dir,
      running: plugin(),
    );
    await _frames(t);
    expect(find.text('允许播放和暂停'), findsOneWidget);
    final toggle = find.descendant(
      of: find.ancestor(
        of: find.text('允许播放和暂停'),
        matching: find.byType(PermRow),
      ),
      matching: find.byType(Toggle),
    );
    expect(t.widget<Toggle>(toggle).value, isFalse);

    await t.tap(toggle);
    await t.pump();
    expect(t.widget<Toggle>(toggle).value, isTrue);
    await t.tap(find.text('保存'));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await _frames(t);
    expect(app.isPlaybackAllowed(id), isTrue);

    showPluginSettings(
      probe.currentContext!,
      plugin().manifest,
      plugin().dir,
      running: plugin(),
    );
    await _frames(t);
    final toggle2 = find.descendant(
      of: find.ancestor(
        of: find.text('允许播放和暂停'),
        matching: find.byType(PermRow),
      ),
      matching: find.byType(Toggle),
    );
    expect(t.widget<Toggle>(toggle2).value, isTrue);
    await t.tap(toggle2);
    await t.pump();
    expect(t.widget<Toggle>(toggle2).value, isFalse);
    await t.tap(find.text('保存'));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await _frames(t);
    expect(app.isPlaybackAllowed(id), isFalse);
    expect(t.takeException(), isNull);
    // Flush the saved-toast timer and AppState debounce timers.
    await t.pump(const Duration(seconds: 2));
  });
}
