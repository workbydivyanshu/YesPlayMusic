import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/folders.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/pages/playlist.dart';
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/toggle.dart' show Toggle;

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _FoldersApp extends AppState {
  _FoldersApp({required this.folders, required List<Track> tracks}) {
    library.tracks = tracks;
  }

  final List<String> folders;

  @override
  List<String> get musicFolders => folders;

  @override
  final SourceLibrary library = SourceLibrary();
}

class _RemoteStubSource extends Source {
  @override
  m.SourceInfo get info => const m.SourceInfo(id: 'demo', name: 'Demo');

  @override
  Set<String> get ops => const {Op.library};
}

Track _localTrack(String filePath, {String cover = ''}) => Track.of(
  m.Track(
    id: filePath,
    name: p.basenameWithoutExtension(filePath),
    source: 'local',
    duration: 180000,
    artists: const [m.Artist(id: 'a1', name: 'Artist')],
    album: m.Album(id: 'al1', name: 'Album', imageUrl: cover),
  ),
);

File _prefsFile() => File(p.join(AppState.supportDir(), 'prefs.json'));

void _clearFolderPref() {
  final f = _prefsFile();
  if (!f.existsSync()) return;
  final map = jsonDecode(f.readAsStringSync()) as Map;
  map.remove('showLibraryFolders');
  map.remove('source');
  f.writeAsStringSync(jsonEncode(map));
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUpAll(prepareEnv);
  setUp(_clearFolderPref);
  tearDown(_clearFolderPref);

  test(
    'localMusicFolders deduplicates overlapping roots, groups direct root files, and sorts deterministically',
    () {
      const rootOuter = '/music';
      const rootInner = '/music/sub';
      final tracks = [
        _localTrack('/music/sub/AlbumX/02.flac'),
        _localTrack('/music/sub/AlbumX/01.flac', cover: '/covers/albumx.jpg'),
        _localTrack('/music/root_direct.mp3'),
        _localTrack('/music/beta/01.flac'),
        _localTrack('/music/Alpha/01.flac', cover: '/covers/alpha.jpg'),
        // Non-local tracks and files outside roots are ignored.
        Track.of(const m.Track(id: 'remote-1', name: 'Remote', source: 'demo')),
        _localTrack('/elsewhere/stray.mp3'),
      ];

      final folders = localMusicFolders([rootOuter, rootInner], tracks);
      expect(folders.map((f) => f.path).toList(), [
        '/music/sub/AlbumX',
        '/music/Alpha',
        '/music/beta',
        '/music',
      ]);
      // /music/sub/AlbumX must be claimed only by rootInner (longest-first).
      expect(
        folders[0].tracks.map((t) => t.ref!.id).toList(),
        ['/music/sub/AlbumX/01.flac', '/music/sub/AlbumX/02.flac'],
      );
      expect(folders[0].cover, '/covers/albumx.jpg');
      expect(folders[3].name, 'music');
      expect(folders[3].tracks.single.ref!.id, '/music/root_direct.mp3');
    },
  );

  testWidgets('SettingsPage Appearance section toggles and persists showLibraryFolders', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState()..clearQueue();
    addTearDown(app.dispose);
    expect(app.showLibraryFolders, isFalse);

    await t.pumpWidget(
      appFor(app, locale: const Locale('en'), child: const SettingsPage()),
    );
    await _settle(t);

    expect(find.text('Show folders in Library'), findsOneWidget);
    final labelPos = t.getCenter(find.text('Show folders in Library'));
    final lyricsPos = t.getCenter(find.text('Lyrics'));
    // Toggle belongs in Appearance, strictly above the Lyrics section.
    expect(labelPos.dy, lessThan(lyricsPos.dy));

    final row = find.ancestor(
      of: find.text('Show folders in Library'),
      matching: find.byType(Row),
    );
    await t.tap(find.descendant(of: row.first, matching: find.byType(Toggle)));
    await _settle(t);

    expect(app.showLibraryFolders, isTrue);
    final reloaded = AppState()..clearQueue();
    addTearDown(reloaded.dispose);
    expect(reloaded.showLibraryFolders, isTrue);
  });

  testWidgets(
    'LibraryPage gates Folders tab on local+enabled, hides Coverflow on folders, opens FolderDetailPage, and plays/shuffles',
    (t) async {
      t.view.physicalSize = const Size(1440, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final app = _FoldersApp(
        folders: ['/library/music'],
        tracks: [
          _localTrack('/library/music/Jazz/02.flac'),
          _localTrack('/library/music/Jazz/01.flac'),
        ],
      )..clearQueue();
      addTearDown(app.dispose);

      // Hidden by default and falls back to Albums on /library/folders.
      app.open('/library/folders');
      await t.pumpWidget(appFor(app, locale: const Locale('en')));
      await _settle(t);
      expect(find.text('Folders'), findsNothing);
      expect(find.byType(FoldersBody), findsNothing);
      expect(find.byKey(const Key('library-coverflow')), findsOneWidget);

      // Enable showLibraryFolders -> tab appears in local mode and Coverflow hides.
      app.setShowLibraryFolders(true);
      await _settle(t);
      expect(find.text('Folders'), findsOneWidget);
      expect(find.byType(FoldersBody), findsOneWidget);
      expect(find.byKey(const Key('library-coverflow')), findsNothing);
      expect(find.text('Jazz'), findsOneWidget);
      expect(find.text('2 tracks · music'), findsOneWidget);

      // Right-click menu offers Play & Shuffle; Play button queues folder tracks.
      final card = find.byKey(const ValueKey('folder-card-/library/music/Jazz'));
      await t.tap(
        card,
        buttons: kSecondaryMouseButton,
      );
      await _settle(t);
      expect(find.text('Play'), findsOneWidget);
      expect(find.text('Shuffle'), findsOneWidget);
      await t.tap(find.text('Play'));
      await _settle(t);
      expect(app.queueFrom, 'folder:/library/music/Jazz');
      expect(app.queueName, 'Jazz');
      expect(app.queue, hasLength(2));

      // Clicking the folder card opens FolderDetailPage -> PlaylistPage.
      await t.tap(card);
      await _settle(t);
      expect(
        app.path,
        '/folder/${Uri.encodeComponent('/library/music/Jazz')}',
      );
      expect(find.byType(FolderDetailPage), findsOneWidget);
      expect(find.byType(PlaylistPage), findsOneWidget);

      // Switching to a remote plugin hides Folders tab again.
      app.sources.add(_RemoteStubSource());
      app.setSource('demo');
      app.open('/library/folders');
      await _settle(t);
      expect(find.text('Folders'), findsNothing);
      expect(find.byType(FoldersBody), findsNothing);

      await t.pump(const Duration(seconds: 3));
    },
  );

  testWidgets('FoldersBody renders empty message when no folders contain tracks', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _FoldersApp(folders: const ['/empty'], tracks: const [])
      ..clearQueue();
    addTearDown(app.dispose);
    app.setShowLibraryFolders(true);

    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'folders'),
      ),
    );
    await _settle(t);
    expect(find.text('No folders with music'), findsOneWidget);
  });
}
