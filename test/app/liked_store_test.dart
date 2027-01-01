import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/liked_store.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';

class _LikedOnlySource extends Source {
  @override
  final info = const m.SourceInfo(id: 'likedonly', name: 'LikedOnly');

  @override
  final ops = {Op.liked};

  @override
  Future<m.TrackPage> liked({int offset = 0}) async => offset > 0
      ? const m.TrackPage()
      : const m.TrackPage(
          tracks: [
            m.Track(id: '1', name: 'Liked One', duration: 1000),
            m.Track(id: '2', name: 'Liked Two', duration: 1000),
          ],
        );
}

class _IsLikedSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'isliked', name: 'IsLiked');

  @override
  final ops = {Op.isLiked};

  @override
  Future<Map<String, bool>> isLiked(List<String> ids) async => {
    for (final id in ids) id: true,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String likedPath() => p.join(AppState.supportDir(), 'liked.json');
  void clean() {
    final dir = Directory(AppState.supportDir());
    if (!dir.existsSync()) return;
    for (final e in dir.listSync()) {
      final n = p.basename(e.path);
      if (n == 'liked.json' || n.startsWith('liked.json.')) {
        try {
          e.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }

  setUp(clean);
  tearDown(clean);

  test('store round-trips schema and writes atomically', () {
    final store = LikedStore(likedPath());
    store.save(['a:1', 'b:2']);
    expect(store.load(), {'a:1', 'b:2'});
    final raw = jsonDecode(File(likedPath()).readAsStringSync()) as Map;
    expect(raw['version'], 1);
    expect(raw['keys'], ['a:1', 'b:2']);
    final leftovers = Directory(
      p.dirname(likedPath()),
    ).listSync().where((e) => p.basename(e.path).contains('.tmp'));
    expect(leftovers, isEmpty);
  });

  test('corrupt file is renamed and loads as empty', () {
    final f = File(likedPath())..parent.createSync(recursive: true);
    f.writeAsStringSync('{broken');
    final store = LikedStore(likedPath());
    expect(store.load(), isEmpty);
    expect(f.existsSync(), isFalse);
    final corrupt = Directory(p.dirname(likedPath())).listSync().where(
      (e) => p.basename(e.path).startsWith('liked.json.corrupt-'),
    );
    expect(corrupt, hasLength(1));
  });

  test('toggleLike persists across a new AppState (restart equivalent)', () {
    final app = AppState();
    final t = Track.of(
      const m.Track(id: 's1', name: 'Song', source: 'local', duration: 1000),
    );
    app.toggleLike(t);
    expect(app.liked, contains(t.key));
    expect(
      (jsonDecode(File(likedPath()).readAsStringSync()) as Map)['keys'],
      contains(t.key),
    );
    final restarted = AppState();
    addTearDown(() {
      app.dispose();
      restarted.dispose();
    });
    expect(restarted.liked, contains(t.key));
    restarted.toggleLike(t);
    expect(restarted.liked, isNot(contains(t.key)));
    final again = AppState();
    addTearDown(again.dispose);
    expect(again.liked, isNot(contains(t.key)));
  });

  test('checkLiked merges source state into persisted likes', () async {
    final app = AppState();
    final src = _IsLikedSource();
    app.sources.add(src);
    addTearDown(app.dispose);
    final t = Track.of(
      const m.Track(id: 'i1', name: 'Song', source: 'isliked', duration: 1000),
    );
    await app.checkLiked([t]);
    expect(app.liked, contains(t.key));
    final raw = jsonDecode(File(likedPath()).readAsStringSync()) as Map;
    expect(raw['keys'], contains(t.key));
  });

  test(
    'Op.liked-only catalog seeds likes and persists (fallback, no isLiked)',
    () async {
      final app = AppState();
      app.pluginsLoaded = true;
      app.sources.add(_LikedOnlySource());
      app.setSource('likedonly');
      addTearDown(() => app.dispose());

      final lib = app.library!;
      for (var i = 0; i < 50 && lib.tracks.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(lib.tracks, hasLength(2));
      expect(app.liked, contains('likedonly:1'));
      expect(app.liked, contains('likedonly:2'));
      final raw = jsonDecode(File(likedPath()).readAsStringSync()) as Map;
      expect(raw['keys'], containsAll(['likedonly:1', 'likedonly:2']));

      final restarted = AppState();
      addTearDown(restarted.dispose);
      expect(restarted.liked, contains('likedonly:1'));
      expect(restarted.liked, contains('likedonly:2'));
    },
  );
}
