import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/misc.dart' show toast;

class _Music extends Source {
  @override
  final info = const m.SourceInfo(id: 'music', name: 'Music');
  @override
  final ops = {Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///music/$id.flac', type: 'flac');
}

class _PlaylistPlugin extends Source {
  @override
  final info = const m.SourceInfo(id: 'plug', name: 'Plug');
  @override
  final ops = {Op.createPlaylist, Op.addToPlaylist, Op.stream};

  final created = <String>[];
  final added = <(String, List<String>)>[];

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///plug/$id.flac', type: 'flac');

  @override
  Future<m.Playlist> createPlaylist(String name) async {
    created.add(name);
    return m.Playlist(id: 'p-${created.length}', name: name, mine: true);
  }

  @override
  Future<void> addToPlaylist(String id, List<String> trackIds) async {
    added.add((id, List.of(trackIds)));
  }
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

Track _t(String id, {String source = 'music'}) => Track.of(
  m.Track(id: id, name: 'Song $id', source: source, duration: 100000),
);

List<String> _titles(AppState a) => [for (final t in a.queue) t.title];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState app;
  setUp(() {
    toast.value = null;
    AppState.engineFactory = _Engine.new;
    app = AppState();
    app.clearQueue();
    app.sources.add(_Music());
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    app.dispose();
    AppState.engineFactory = AudioEngine.new;
    toast.value = null;
  });

  void expectBlocked(String label, void Function() op) {
    toast.value = null;
    final before = _titles(app);
    op();
    expect(_titles(app), before, reason: '$label must leave queue unchanged');
    expect(toast.value, L.queueLocked, reason: label);
    toast.value = null;
  }

  test('locked queue blocks every mutating and replacing action', () {
    app.playList([_t('1'), _t('2'), _t('3')]);
    app.toggleQueueLock();
    expect(app.queueLocked, isTrue);
    final shuffleBefore = app.shuffle;

    expectBlocked('playList', () => app.playList([_t('x')]));
    expectBlocked('playTrack', () => app.playTrack(_t('x')));
    expectBlocked('addNext', () => app.addNext(_t('x')));
    expectBlocked('addToQueue', () => app.addToQueue(_t('x')));
    expectBlocked('addAllToQueue', () => app.addAllToQueue([_t('x')]));
    expectBlocked('removeQueueAt', () => app.removeQueueAt(1));
    expectBlocked('moveQueueTrack', () => app.moveQueueTrack(0, 2));
    expectBlocked('toggleShuffle', app.toggleShuffle);
    expect(app.shuffle, shuffleBefore);
    expectBlocked('clearQueue', app.clearQueue);
  });

  test('manual next/prev, play-at index and save-to-playlist stay allowed', () async {
    app.playList([_t('1'), _t('2'), _t('3', source: 'local')]);
    app.toggleQueueLock();

    app.playQueueAt(2);
    expect(app.index, 2);
    app.prev();
    expect(app.index, 1);
    app.next();
    expect(app.index, 2);
    expect(_titles(app), ['Song 1', 'Song 2', 'Song 3']);

    // Save queue as playlist while locked (local store path).
    final localT = Track.of(
      const m.Track(id: '/a.flac', name: 'Local A', source: 'local', duration: 1000),
    );
    final app2 = AppState();
    addTearDown(app2.dispose);
    app2.clearQueue();
    app2.playList([localT]);
    app2.toggleQueueLock();
    expect(app2.queueLocked, isTrue);
    expect(await app2.saveQueueAsPlaylist('Locked Save'), isTrue);
    expect(app2.localPlaylists.map((p) => p.title), contains('Locked Save'));
    expect(app2.localPlaylists.last.trackKeys, [localT.key]);
  });

  test('unlock re-enables changes; lock is session-only', () {
    app.playList([_t('1'), _t('2')]);
    app.toggleQueueLock();
    app.removeQueueAt(1);
    expect(app.queue, hasLength(2));
    app.toggleQueueLock();
    expect(app.queueLocked, isFalse);
    app.removeQueueAt(1);
    expect(_titles(app), ['Song 1']);

    app.toggleQueueLock();
    final other = AppState();
    addTearDown(other.dispose);
    expect(other.queueLocked, isFalse);
  });

  test('moveQueueTrack reorders and keeps the current entry', () {
    app.playList([_t('a'), _t('b'), _t('c')]);
    app.playQueueAt(0);
    app.moveQueueTrack(0, 2);
    expect(_titles(app), ['Song b', 'Song c', 'Song a']);
    expect(app.index, 2);

    app.playQueueAt(1); // c
    app.moveQueueTrack(0, 2);
    expect(_titles(app), ['Song c', 'Song a', 'Song b']);
    expect(app.index, 0);
  });

  test('saveQueueAsPlaylist uses plugin ops for a plugin source', () async {
    final plug = _PlaylistPlugin();
    app.sources.add(plug);
    app.pluginsLoaded = true;
    app.setSource('plug');
    final t1 = _t('1', source: 'plug');
    final t2 = _t('2', source: 'plug');
    app.playList([t1, t2]);
    expect(await app.saveQueueAsPlaylist('Queue List'), isTrue);
    expect(plug.created, ['Queue List']);
    expect(plug.added, hasLength(1));
    expect(plug.added.single.$1, 'p-1');
    expect(plug.added.single.$2, ['1', '2']);
  });
}
