import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/menus.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/pages/playlist.dart';
import 'package:yesplaymusic/pages/playlist_transfer.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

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
  void Function(String)? onAdvanced;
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
  setUp(() {
    _clean();
    AppState.engineFactory = _Engine.new;
  });
  tearDown(() {
    AppState.engineFactory = AudioEngine.new;
    _clean();
  });

  testWidgets('local playlist page persists per-playlist sort override', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final pl = app.createLocalPlaylist('Sorted');
    app.open(AppState.remoteRoute('playlist', 'local', pl.id));

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.byType(PlaylistPage), findsOneWidget);
    final l = lookupAppLocalizations(const Locale('en'));

    await t.tap(find.text(l.sortTitleAZ));
    await _frames(t);
    expect(app.localPlaylist(pl.id)!.sortOverride, 'title');
    await t.tap(find.text(l.sortTitleAZ));
    await _frames(t);
    expect(app.localPlaylist(pl.id)!.sortOverride, 'titleDesc');
    await t.tap(find.text(l.sortDefault));
    await _frames(t);
    expect(app.localPlaylist(pl.id)!.sortOverride, isNull);

    await t.tap(find.text(l.sortAlbumAZ));
    await _frames(t);
    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    expect(reloaded.localPlaylist(pl.id)!.sortOverride, 'album');
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('local playlist menus expose pin, cover and export actions', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final pl = app.createLocalPlaylist('Menu List');
    final l = lookupAppLocalizations(const Locale('en'));
    late BuildContext ctx;
    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox();
          },
        ),
      ),
    );
    final model = app.localPlaylistModel(app.localPlaylist(pl.id)!);
    final labels = [
      for (final group in remotePlaylistMenu(ctx, 'local', model).groups)
        for (final item in group) item.label,
    ];
    expect(labels, contains(l.menuPinPlaylist));
    expect(labels, contains(l.menuChangeCover));
    expect(labels, contains(l.menuExportM3u));
    expect(labels, contains(l.menuExportCsv));
    expect(labels, contains(l.menuRenamePlaylist));
    expect(labels, contains(l.menuDeletePlaylist));
  });

  testWidgets('Library playlists tab shows import M3U entry for local source', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    app.open('/library/playlists');
    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.byKey(const ValueKey('playlist-import-m3u')), findsOneWidget);
  });

  testWidgets('import report shows summary and caps skipped titles at 50', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    late BuildContext ctx;
    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox();
          },
        ),
      ),
    );
    final l = lookupAppLocalizations(const Locale('en'));
    showPlaylistImportReport(
      ctx,
      title: 'Mix',
      added: 3,
      skipped: [for (var i = 0; i < 60; i++) 'Skipped $i'],
    );
    await _frames(t);
    expect(find.text(l.playlistImportTitle('Mix')), findsOneWidget);
    expect(find.text(l.playlistImportSummary(3, 60)), findsOneWidget);
    expect(find.text(l.playlistImportSkipped), findsOneWidget);
    expect(find.text('Skipped 0'), findsOneWidget);
    expect(find.text('Skipped 49'), findsOneWidget);
    expect(find.text('Skipped 50'), findsNothing);
  });
}
