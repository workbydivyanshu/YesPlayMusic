import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/menus.dart';
import 'package:yesplaymusic/motion.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/folders.dart';
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/shortcuts.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary()
    ..tracks = [
      Track(
        title: 'Alpha Song',
        artist: 'Artist A',
        album: 'Album A',
        cover: '',
        seconds: 100,
      ),
      Track(
        title: 'Beta Song',
        artist: 'Artist B',
        album: 'Album B',
        cover: '',
        seconds: 120,
      ),
    ];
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

Future<void> _frames(WidgetTester t, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  setUpAll(prepareEnv);
  setUp(() => AppState.engineFactory = () => _Engine());
  tearDown(() => AppState.engineFactory = AudioEngine.new);

  testWidgets(
    'command palette opens on Ctrl+K, filters, selects, and Esc closes',
    (t) async {
      t.view.physicalSize = const Size(1440, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.pluginsLoaded = true;
      final l = lookupAppLocalizations(const Locale('en'));
      final handler = ShortcutHandler(app);
      handler.attach();
      addTearDown(handler.detach);

      await t.pumpWidget(
        appFor(app, child: const Shell(), locale: const Locale('en')),
      );
      await _frames(t);

      // Open with Ctrl+K (Linux primary modifier is control).
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _frames(t, 4);
      expect(app.commandPaletteOpen, isTrue);
      expect(find.byKey(const ValueKey('command-palette')), findsOneWidget);

      // Filter to stats and select with Enter.
      await t.enterText(find.byType(EditableText).first, 'stats');
      await _frames(t, 3);
      expect(find.text(l.navStats), findsOneWidget);
      await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await _frames(t, 4);
      expect(app.commandPaletteOpen, isFalse);
      expect(app.path, '/stats');

      // Reopen, filter song from library, and toggle theme via palette.
      app.openCommandPalette();
      await _frames(t, 3);
      await t.enterText(find.byType(EditableText).first, 'toggle theme');
      await _frames(t, 3);
      await t.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await t.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await _frames(t, 3);
      expect(app.theme, AppTheme.sageCream);

      app.openCommandPalette();
      await _frames(t, 3);
      await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await _frames(t, 3);
      expect(app.commandPaletteOpen, isFalse);

      // Filtering a track shows a playable entry.
      app.openCommandPalette();
      await _frames(t, 3);
      await t.enterText(find.byType(EditableText).first, 'Alpha');
      await _frames(t, 3);
      expect(find.text('Alpha Song'), findsOneWidget);
      await t.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await _frames(t, 3);
      expect(app.commandPaletteOpen, isFalse);
      app.applyTheme();
      await t.pump(const Duration(seconds: 2));
    },
  );

  testWidgets(
    'reduce motion combines OS and pref and is exposed in Appearance',
    (t) async {
      t.view.physicalSize = const Size(1440, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = AppState();
      addTearDown(app.dispose);
      final l = lookupAppLocalizations(const Locale('en'));
      await t.pumpWidget(
        appFor(app, child: const SettingsPage(), locale: const Locale('en')),
      );
      await _frames(t);
      expect(find.text(l.settingsReduceMotion), findsOneWidget);
      expect(find.text(l.settingsReduceMotionHint), findsOneWidget);
      expect(find.byKey(const ValueKey('autoeq-choose')), findsOneWidget);
      expect(find.text(l.settingsAutoEq), findsOneWidget);

      await t.tap(find.text(l.settingsAbout));
      await _frames(t, 12);
      expect(
        find.byKey(const ValueKey('about-export-diagnostics')),
        findsOneWidget,
      );
      expect(find.text(l.aboutExportDiagnostics), findsOneWidget);

      bool seen = false;
      await t.pumpWidget(
        MediaQuery(
          data: withReduceMotion(
            const MediaQueryData(disableAnimations: false),
            true,
          ),
          child: Builder(
            builder: (context) {
              seen = MediaQuery.disableAnimationsOf(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen, isTrue);
      final osOn = withReduceMotion(
        const MediaQueryData(disableAnimations: true),
        false,
      );
      expect(osOn.disableAnimations, isTrue);
      final off = withReduceMotion(
        const MediaQueryData(disableAnimations: false),
        false,
      );
      expect(off.disableAnimations, isFalse);
    },
  );

  testWidgets(
    'local track menu exposes Hide this track; excluded panel restores',
    (t) async {
      t.view.physicalSize = const Size(1440, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.hiddenTracks = ['local:/music/song.flac'];
      final l = lookupAppLocalizations(const Locale('en'));
      late BuildContext ctx;
      await t.pumpWidget(
        appFor(
          app,
          locale: const Locale('en'),
          child: Column(
            children: [
              Builder(
                builder: (context) {
                  ctx = context;
                  return const SizedBox();
                },
              ),
              const Expanded(child: FoldersBody()),
            ],
          ),
        ),
      );
      app.sources.add(_LocalSourceStub());
      final track = Track.of(
        const m.Track(
          id: '/music/song.flac',
          name: 'Hidden Song',
          source: 'local',
          duration: 1000,
        ),
      );
      final spec = trackMenu(ctx, track);
      final labels = [
        for (final g in spec.groups)
          for (final i in g) i.label,
      ];
      expect(labels, contains(l.menuHideTrack));
      await _frames(t);
      expect(find.text(l.hiddenTracksSection), findsOneWidget);
      expect(find.text('Hidden Song'), findsNothing); // no local library loaded
      expect(
        find.byKey(const ValueKey('hidden-unhide-local:/music/song.flac')),
        findsOneWidget,
      );
    },
  );

  test(
    'Linux runner has single-instance socket activation and stale recovery',
    () {
      final src = File('linux/runner/my_application.cc').readAsStringSync();
      expect(src, contains('yesplaymusic.sock'));
      expect(src, contains('XDG_RUNTIME_DIR'));
      expect(src, contains('claim_single_instance'));
      expect(src, contains('instance_socket_cb'));
      expect(src, contains('unlink(path)'));
      expect(src, contains('restore_main_window(self, "", TRUE)'));
      expect(src, contains('*exit_status = 0'));
    },
  );
}

class _LocalSourceStub extends Source {
  @override
  final m.SourceInfo info = const m.SourceInfo(id: 'local', name: 'local');
  @override
  final Set<String> ops = {Op.stream};
  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///song.flac', type: 'flac');
}
