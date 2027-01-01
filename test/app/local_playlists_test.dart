import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/local_playlist_store.dart';
import 'package:yesplaymusic/state.dart';

import '../music/local_source_test.dart' show wav;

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
  final covers = Directory(p.join(dir.path, 'playlist-covers'));
  if (covers.existsSync()) covers.deleteSync(recursive: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory music;
  setUp(() {
    _clean();
    music = Directory.systemTemp.createTempSync('ypm_lplists_');
  });
  tearDown(() {
    _clean();
    if (music.existsSync()) music.deleteSync(recursive: true);
  });

  test('local playlist CRUD round-trips across store reload', () async {
    wav(
      p.join(music.path, 'a.wav'),
      info: {'INAM': 'Alpha', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    wav(
      p.join(music.path, 'b.wav'),
      info: {'INAM': 'Beta', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    final app = AppState();
    addTearDown(app.dispose);
    await app.loadLibrary(folders: [music.path]);
    app.pluginsLoaded = true;
    final entries = app.local!.entries;
    expect(entries, hasLength(2));
    final t1 = Track.of(app.local!.track(entries[0]));
    final t2 = Track.of(app.local!.track(entries[1]));

    final pl = app.createLocalPlaylist('Road Trip', trackKeys: [t1.key, t2.key]);
    expect(app.hasLocalPlaylist(pl.id), isTrue);
    expect(app.playlists.map((x) => x.name), ['Road Trip']);
    expect(app.playlists.single.trackCount, 2);
    expect(app.savedPlaylists, contains('local/${pl.id}'));

    // move / remove / add via existing AppState API
    expect(await app.movePlaylistTrack('local', pl.id, 0, 1), isTrue);
    expect(pl.trackKeys, [t2.key, t1.key]);
    expect(await app.removeFromPlaylist(t1, pl.id), isTrue);
    expect(pl.trackKeys, [t2.key]);
    await app.addToPlaylist(t1, app.playlists.single);
    expect(pl.trackKeys, [t2.key, t1.key]);

    // pin / sortOverride persist
    expect(app.setLocalPlaylistPinned(pl.id, true), isTrue);
    expect(app.setLocalPlaylistSortOverride(pl.id, 'title'), isTrue);

    // rename and reload via a fresh AppState
    expect(await app.renamePlaylist('local', pl.id, 'Renamed'), isTrue);
    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    final got = reloaded.localPlaylist(pl.id)!;
    expect(got.title, 'Renamed');
    expect(got.trackKeys, [t2.key, t1.key]);
    expect(got.pinned, isTrue);
    expect(got.sortOverride, 'title');
    expect(reloaded.localPlaylistModel(got).name, 'Renamed');

    // create via track API (local source)
    await app.createPlaylistWith(t1, 'From Menu');
    expect(app.localPlaylists.map((x) => x.title), contains('From Menu'));
    final second = app.localPlaylists.firstWhere((x) => x.title == 'From Menu');
    expect(second.trackKeys, [t1.key]);

    // delete persists
    expect(await app.deletePlaylist('local', pl.id, 'Renamed'), isTrue);
    final afterDelete = AppState();
    addTearDown(afterDelete.dispose);
    expect(afterDelete.hasLocalPlaylist(pl.id), isFalse);
    expect(afterDelete.savedPlaylists, isNot(contains('local/${pl.id}')));
  });

  test('cover copy stores under playlist-covers; missing file falls back', () {
    final app = AppState();
    addTearDown(app.dispose);
    final pl = app.createLocalPlaylist('Covered', trackKeys: const []);
    final src = File(p.join(music.path, 'cover.png'))
      ..writeAsBytesSync([1, 2, 3, 4]);
    final copied = app.setLocalPlaylistCover(pl.id, src.path);
    expect(copied, isNotNull);
    expect(p.basename(copied!), '${pl.id}.png');
    expect(
      p.dirname(copied),
      p.join(AppState.supportDir(), 'playlist-covers'),
    );
    expect(File(copied).readAsBytesSync(), [1, 2, 3, 4]);
    expect(app.localPlaylistCover(pl), copied);

    // Missing source path leaves cover unchanged.
    expect(app.setLocalPlaylistCover(pl.id, p.join(music.path, 'nope.png')), isNull);
    expect(pl.coverFile, copied);

    // Stored file disappears: model falls back to no cover image.
    File(copied).deleteSync();
    expect(app.localPlaylistCover(pl), '');
    expect(app.localPlaylistModel(pl).imageUrl, '');

    // Clearing cover removes the stored reference.
    final src2 = File(p.join(music.path, 'cover2.jpg'))
      ..writeAsBytesSync([9, 9]);
    final copied2 = app.setLocalPlaylistCover(pl.id, src2.path)!;
    expect(app.setLocalPlaylistCover(pl.id, null), isNull);
    expect(pl.coverFile, isNull);
    expect(File(copied2).existsSync(), isFalse);
  });

  test('store schema is version 1 with pinned fields', () {
    final path = p.join(music.path, 'playlists.json');
    final store = LocalPlaylistStore(path);
    final pl = LocalPlaylist(
      id: 'p1',
      title: 'Test',
      trackKeys: const ['local:/a'],
      pinned: true,
      coverFile: null,
      sortOverride: null,
      createdAt: 123,
    );
    store.save([pl]);
    final raw = File(path).readAsStringSync();
    expect(
      raw,
      contains('"version":1'),
    );
    expect(
      raw,
      contains(
        '"id":"p1","title":"Test","trackKeys":["local:/a"],"pinned":true,'
        '"coverFile":null,"sortOverride":null,"createdAt":123',
      ),
    );
    final loaded = store.load();
    expect(loaded.single.id, 'p1');
    expect(loaded.single.pinned, isTrue);
  });

}
