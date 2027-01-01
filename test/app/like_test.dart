import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/misc.dart' show toast;

/// like 什么时候返回由测试决定。
class _LikeSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'likes', name: 'Likes');

  @override
  final ops = {Op.like};

  final calls = <bool>[];
  final pending = <Completer<void>>[];

  @override
  Future<void> like(String id, bool on) {
    calls.add(on);
    final c = Completer<void>();
    pending.add(c);
    return c.future;
  }
}

/// 只读源：能播（stream）但不支持改喜欢状态（no Op.like）。
class _ReadOnlySource extends Source {
  @override
  final info = const m.SourceInfo(id: 'readonly', name: 'Readonly');

  @override
  final ops = {Op.stream};

  final likeCalls = <bool>[];

  @override
  Future<void> like(String id, bool on) async {
    likeCalls.add(on);
  }
}

/// 只支持查询已喜欢状态的源。
class _IsLikedSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'isliked', name: 'IsLiked');

  @override
  final ops = {Op.isLiked};

  var calls = 0;

  @override
  Future<Map<String, bool>> isLiked(List<String> ids) async {
    calls++;
    return {for (final id in ids) id: true};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  late _LikeSource src;
  final t = Track.of(
    const m.Track(id: 's1', name: 'Song', source: 'likes', duration: 1000),
  );

  setUp(() {
    toast.value = null;
    app = AppState();
    src = _LikeSource();
    app.sources.add(src);
  });
  tearDown(() => app.dispose());

  test('toggleLike: 请求没回来时再点不理', () async {
    app.toggleLike(t);
    expect(app.liked, contains(t.key));
    app.toggleLike(t);
    app.toggleLike(t);
    expect(src.calls, [true]);
    expect(app.liked, contains(t.key));

    src.pending.single.complete();
    await pumpEventQueue();
    app.toggleLike(t);
    expect(src.calls, [true, false]);
    expect(app.liked, isNot(contains(t.key)));
    src.pending.last.complete();
    await pumpEventQueue();
  });

  group('toggleLike: read-only source', () {
    late _ReadOnlySource ro;
    final roTrack = Track.of(
      const m.Track(
        id: 'r1',
        name: 'Readonly Song',
        source: 'readonly',
        duration: 1000,
      ),
    );

    setUp(() {
      ro = _ReadOnlySource();
      app.sources.add(ro);
    });

    test('unliked track stays unliked and surfaces the read-only toast', () {
      app.toggleLike(roTrack);
      expect(app.liked, isNot(contains(roTrack.key)));
      expect(toast.value, L.toastLikesReadOnly);
      expect(ro.likeCalls, isEmpty);
    });

    test('already-liked track stays liked and surfaces the toast', () {
      app.liked.add(roTrack.key);
      app.toggleLike(roTrack);
      expect(app.liked, contains(roTrack.key));
      expect(toast.value, L.toastLikesReadOnly);
      expect(ro.likeCalls, isEmpty);
    });
  });

  test('toggleLike: 本地歌曲（ref 为空）照常点亮', () {
    final local = Track(
      title: 'Local Song',
      artist: 'Local Artist',
      cover: '',
      seconds: 60,
    );
    app.toggleLike(local);
    expect(app.liked, contains(local.key));
    expect(toast.value, isNull);
    app.toggleLike(local);
    expect(app.liked, isNot(contains(local.key)));
  });

  test("toggleLike: 'local' 源的歌曲照常点亮", () {
    final local = Track.of(
      const m.Track(
        id: '/music/song.flac',
        name: 'Local Song',
        source: 'local',
        duration: 1000,
      ),
    );
    app.toggleLike(local);
    expect(app.liked, contains(local.key));
    expect(toast.value, isNull);
  });

  test('toggleLike: 失败回滚后可以再点', () async {
    app.toggleLike(t);
    src.pending.single.completeError(SourceError(SourceErrorKind.failed, 'x'));
    await pumpEventQueue();
    expect(app.liked, isNot(contains(t.key)));
    app.toggleLike(t);
    expect(src.calls, [true, true]);
    src.pending.last.complete();
    await pumpEventQueue();
  });

  group('source-change cleanup and bounds', () {
    Track likedTrack(String id) => Track.of(
      m.Track(id: id, name: 'Song $id', source: 'isliked', duration: 1000),
    );

    test('checkLiked re-queries after switching source and back', () async {
      final s = _IsLikedSource();
      app.sources.add(s);
      final tr = likedTrack('q1');
      await app.checkLiked([tr]);
      expect(s.calls, 1);
      await app.checkLiked([tr]);
      expect(s.calls, 1);

      app.setSource('local');
      app.setSource('isliked');
      await app.checkLiked([tr]);
      expect(s.calls, 2);
    });

    test('likeKnown cache is LRU-bounded', () async {
      final s = _IsLikedSource();
      app.sources.add(s);
      final tracks = [for (var i = 0; i <= 8000; i++) likedTrack('k$i')];
      await app.checkLiked(tracks);
      expect(s.calls, 1);
      // The oldest key was evicted, so asking for it again re-queries the source.
      await app.checkLiked([tracks.first]);
      expect(s.calls, 2);
      // A recent key is still remembered.
      await app.checkLiked([tracks.last]);
      expect(s.calls, 2);
    });

    test('remote album cache is cleared on source change', () {
      app.putAlbum(
        'isliked',
        const m.AlbumPage(album: m.Album(id: 'alb', name: 'Album')),
      );
      expect(app.albumOf('@isliked/alb'), isNotNull);
      app.setSource('isliked');
      expect(app.albumOf('@isliked/alb'), isNull);
    });
  });
}
