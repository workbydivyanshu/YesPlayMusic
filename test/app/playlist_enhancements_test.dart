import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/playlist_io.dart';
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
    music = Directory.systemTemp.createTempSync('ypm_pl_enh_');
  });
  tearDown(() {
    _clean();
    if (music.existsSync()) music.deleteSync(recursive: true);
  });

  test('pinned playlists sort first, then manual order; persists', () {
    final app = AppState();
    addTearDown(app.dispose);
    final p1 = app.createLocalPlaylist('One');
    final p2 = app.createLocalPlaylist('Two');
    final p3 = app.createLocalPlaylist('Three');
    expect(app.playlists.map((x) => x.name), ['One', 'Two', 'Three']);

    app.setLocalPlaylistPinned(p3.id, true);
    expect(app.playlists.map((x) => x.name), ['Three', 'One', 'Two']);
    app.setLocalPlaylistPinned(p1.id, true);
    // Pinned group preserves manual/store order.
    expect(app.playlists.map((x) => x.name), ['One', 'Three', 'Two']);
    app.setLocalPlaylistPinned(p2.id, true);
    expect(app.playlists.map((x) => x.name), ['One', 'Two', 'Three']);
    app.setLocalPlaylistPinned(p3.id, false);
    expect(app.playlists.map((x) => x.name), ['One', 'Two', 'Three']);
    app.setLocalPlaylistPinned(p1.id, false);
    app.setLocalPlaylistPinned(p2.id, false);

    // Pin p2 and verify reload keeps it pinned and first.
    app.setLocalPlaylistPinned(p2.id, true);
    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    expect(reloaded.playlists.map((x) => x.name).first, 'Two');
    expect(reloaded.localPlaylist(p2.id)!.pinned, isTrue);
    expect(p1.id, isNot(p2.id));
  });

  test('all local playlist fields persist (cover, sortOverride, pinned)', () {
    final app = AppState();
    addTearDown(app.dispose);
    final pl = app.createLocalPlaylist('Full', trackKeys: const ['local:/a']);
    final src = File(p.join(music.path, 'pic.jpg'))..writeAsBytesSync([7, 8]);
    final cover = app.setLocalPlaylistCover(pl.id, src.path)!;
    app.setLocalPlaylistPinned(pl.id, true);
    app.setLocalPlaylistSortOverride(pl.id, 'albumDesc');

    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    final got = reloaded.localPlaylist(pl.id)!;
    expect(got.title, 'Full');
    expect(got.trackKeys, ['local:/a']);
    expect(got.pinned, isTrue);
    expect(got.coverFile, cover);
    expect(got.sortOverride, 'albumDesc');
    expect(reloaded.localPlaylistModel(got).imageUrl, cover);
  });

  test('M3U import handles BOM, absolute + relative paths and unmatched', () async {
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
    final entries = app.local!.entries;
    final byName = {for (final e in entries) p.basename(e.path): e};
    final aPath = byName['a.wav']!.path;
    final m3u =
        '\uFEFF#EXTM3U\r\n'
        '#EXTINF:42,Artist - Alpha\r\n'
        '$aPath\r\n'
        '#EXTINF:42,Artist - Beta\r\n'
        'b.wav\r\n'
        '#EXTINF:99,Missing Artist - Missing Song\r\n'
        'nope.wav\r\n';
    final outcome = await app.importM3u(
      m3u,
      baseDir: music.path,
      title: 'Trip',
    );
    expect(outcome.added, 2);
    expect(outcome.skipped, ['Missing Artist - Missing Song']);
    expect(outcome.playlist, isNotNull);
    expect(outcome.playlist!.title, 'Trip');
    expect(outcome.playlist!.trackKeys, ['local:$aPath', 'local:${byName['b.wav']!.path}']);
    final reloaded = AppState();
    addTearDown(reloaded.dispose);
    expect(reloaded.localPlaylist(outcome.playlist!.id)!.trackKeys, hasLength(2));
  });

  test('M3U export uses absolute paths local / urls remote; import round-trips', () async {
    wav(
      p.join(music.path, 'one.wav'),
      info: {'INAM': 'One', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    final app = AppState();
    addTearDown(app.dispose);
    await app.loadLibrary(folders: [music.path]);
    final path = app.local!.entries.single.path;
    final local = Track.of(app.local!.track(app.local!.entries.single));
    final remote = Track.of(
      const m.Track(
        id: 'r1',
        name: 'Remote Song',
        source: 'demo',
        url: 'https://example.com/stream/r1.mp3',
        duration: 30000,
        artists: [m.Artist(id: 'a', name: 'Demo')],
      ),
    );
    final m3u = buildPlaylistM3u([local, remote]);
    expect(m3u, contains('#EXTM3U'));
    expect(m3u, contains('#EXTINF:${local.seconds},Artist - One'));
    expect(m3u, contains(path));
    expect(m3u, contains('https://example.com/stream/r1.mp3'));

    final outcome = await app.importM3u(m3u, baseDir: music.path, title: 'Round');
    expect(outcome.added, 1);
    expect(outcome.playlist!.trackKeys, [local.key]);
    expect(outcome.skipped, contains('Demo - Remote Song'));
  });

  test('CSV export has pinned columns and escapes cells', () {
    final local = Track.of(
      const m.Track(
        id: '/music/a,b.flac',
        name: 'Hello, "World"',
        source: 'local',
        duration: 65000,
        artists: [m.Artist(id: 'a', name: 'A, B')],
        album: m.Album(id: 'al', name: 'Al"bum'),
      ),
    );
    final remote = Track.of(
      const m.Track(
        id: 'r1',
        name: 'Remote',
        source: 'demo',
        duration: 42000,
        url: 'https://example.com/x.mp3',
        artists: [m.Artist(id: 'd', name: 'Demo')],
        album: m.Album(id: 'al2', name: 'Album'),
      ),
    );
    final csv = buildPlaylistCsv([local, remote]);
    final lines = csv.trimRight().split('\n');
    expect(lines.first, 'title,artist,album,durationSec,path');
    expect(
      lines[1],
      '"Hello, ""World""","A, B","Al""bum",65,"/music/a,b.flac"',
    );
    expect(lines[2], 'Remote,Demo,Album,42,https://example.com/x.mp3');
  });
}
