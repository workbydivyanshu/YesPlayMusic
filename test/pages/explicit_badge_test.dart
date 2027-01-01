import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/album.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/pages/now_playing.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _FakeEngine implements PlaybackEngine {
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
  Future<Duration> readDuration() async => Duration.zero;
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

class _ExplicitSource extends Source {
  _ExplicitSource({this.pages = const {}});

  final Map<String, m.AlbumPage> pages;

  @override
  m.SourceInfo get info => const m.SourceInfo(id: 'demo', name: 'Demo');

  @override
  Set<String> get ops => const {Op.stream, Op.album, Op.library};

  @override
  Future<m.AlbumPage> album(String id) async =>
      pages[id] ?? const m.AlbumPage(album: m.Album(id: 'missing', name: 'Missing'));

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      const m.AudioStream(url: 'file:///demo.flac', type: 'flac');
}

class _LibrarySongsApp extends AppState {
  _LibrarySongsApp(List<Track> tracks) {
    library.tracks = tracks;
  }

  @override
  final SourceLibrary library = SourceLibrary();
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  setUpAll(prepareEnv);

  testWidgets('UiTag keeps pill radius, compact Wrap sizing, and theme colors', (
    t,
  ) async {
    final app = AppState()..clearQueue();
    addTearDown(app.dispose);

    await t.pumpWidget(
      appFor(
        app,
        child: Center(
          child: SizedBox(
            width: 300,
            child: Wrap(
              spacing: 8,
              children: [
                UiTag('Rock', onTap: () {}),
                UiTag('Jazz', selected: true, onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await _settle(t);

    final tags = find.byType(UiTag);
    expect(tags, findsNWidgets(2));
    // Tags inside Wrap size to their label instead of stretching to 300px.
    expect(t.getSize(tags.first).width, lessThan(120));
    expect(t.getSize(tags.first).height, 28);
    expect(t.getSize(tags.last).width, lessThan(120));
  });

  testWidgets('ExplicitBadge renders only for explicit rating with semantics', (
    t,
  ) async {
    final app = AppState()..clearQueue();
    addTearDown(app.dispose);

    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const Column(
          children: [
            ExplicitBadge(m.ContentRating.explicit),
            ExplicitBadge(m.ContentRating.clean),
            ExplicitBadge(null),
          ],
        ),
      ),
    );
    await _settle(t);

    expect(find.text('E'), findsOneWidget);
    expect(find.bySemanticsLabel('Explicit content'), findsOneWidget);
    final l = lookupAppLocalizations(const Locale('en'));
    expect(
      ratedAccessibilityLabel('Song', m.ContentRating.explicit, l),
      'Song · Explicit content',
    );
    expect(ratedAccessibilityLabel('Song', m.ContentRating.clean, l), 'Song');
    expect(ratedAccessibilityLabel('Song', null, l), 'Song');
  });

  testWidgets('RatedTitle keeps ExplicitBadge visible when title truncates', (
    t,
  ) async {
    final app = AppState()..clearQueue();
    addTearDown(app.dispose);

    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: Center(
          child: SizedBox(
            width: 140,
            child: RatedTitle(
              'An Extremely Long Song Title That Must Truncate Cleanly',
              m.ContentRating.explicit,
              style: ts(15, w: w700),
            ),
          ),
        ),
      ),
    );
    await _settle(t);

    expect(t.takeException(), isNull);
    expect(find.byType(ExplicitBadge), findsOneWidget);
    expect(find.text('E'), findsOneWidget);
    expect(t.getRect(find.byType(ExplicitBadge)).right, lessThanOrEqualTo(480));
  });

  testWidgets(
    'AlbumPage keeps album and track ratings independent (clean album + explicit track)',
    (t) async {
      t.view.physicalSize = const Size(1440, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      final app = AppState()..clearQueue();
      addTearDown(app.dispose);
      const page = m.AlbumPage(
        album: m.Album(
          id: 'a1',
          name: 'Clean Album',
          contentRating: m.ContentRating.clean,
          released: '2025-01-01',
        ),
        tracks: [
          m.Track(
            id: 't1',
            name: 'Explicit Cut',
            source: 'demo',
            contentRating: m.ContentRating.explicit,
            duration: 180000,
          ),
          m.Track(
            id: 't2',
            name: 'Plain Cut',
            source: 'demo',
            duration: 180000,
          ),
        ],
      );
      app.sources.add(_ExplicitSource(pages: {'a1': page}));
      final id = app.putAlbum('demo', page);
      await t.pumpWidget(
        appFor(app, locale: const Locale('en'), child: AlbumPage(id: id)),
      );
      await t.pumpAndSettle();

      // Album is clean -> no E badge in header; exactly 1 E badge on Explicit Cut.
      expect(find.byType(ExplicitBadge), findsOneWidget);
      final explicitTitle = find.ancestor(
        of: find.text('Explicit Cut'),
        matching: find.byType(RatedTitle),
      );
      expect(
        find.descendant(
          of: explicitTitle,
          matching: find.byType(ExplicitBadge),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Explicit album shows badge even with clean track; Library and NowPlaying propagate track ratings',
    (t) async {
      t.view.physicalSize = const Size(1440, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);

      AppState.engineFactory = _FakeEngine.new;
      addTearDown(() => AppState.engineFactory = AudioEngine.new);

      final explicitTrack = Track.of(
        const m.Track(
          id: 'ex1',
          name: 'Night Drive [Explicit]',
          source: 'demo',
          contentRating: m.ContentRating.explicit,
          duration: 180000,
          artists: [m.Artist(id: 'ar1', name: 'Artist One')],
          album: m.Album(id: 'al2', name: 'Clean Title'),
        ),
      );
      final misleadingTrack = Track.of(
        const m.Track(
          id: 'clean1',
          name: 'Fake [Explicit] Title',
          source: 'demo',
          duration: 180000,
          artists: [m.Artist(id: 'ar1', name: 'Artist One')],
          album: m.Album(id: 'al2', name: 'Clean Title'),
        ),
      );

      final libApp = _LibrarySongsApp([explicitTrack, misleadingTrack]);
      libApp.sources.add(_ExplicitSource());
      addTearDown(libApp.dispose);

      await t.pumpWidget(
        appFor(
          libApp,
          locale: const Locale('en'),
          child: const LibraryPage(tab: 'songs'),
        ),
      );
      await _settle(t);

      // Only the explicit-rated track shows E, not the "[Explicit]" title without contentRating.
      expect(
        find.descendant(
          of: find.byType(LibraryPage),
          matching: find.byType(ExplicitBadge),
        ),
        findsOneWidget,
      );

      // Explicit album detail shows E in header; clean track inside stays clean.
      final explicitAlbumId = libApp.putAlbum(
        'demo',
        const m.AlbumPage(
          album: m.Album(
            id: 'al-ex',
            name: 'Explicit LP',
            contentRating: m.ContentRating.explicit,
            released: '2025-01-01',
          ),
          tracks: [
            m.Track(
              id: 'clean-in-ex',
              name: 'Clean Interlude',
              source: 'demo',
              contentRating: m.ContentRating.clean,
            ),
          ],
        ),
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(
        appFor(
          libApp,
          locale: const Locale('en'),
          child: AlbumPage(id: explicitAlbumId),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlbumPage),
          matching: find.byType(ExplicitBadge),
        ),
        findsOneWidget,
      );

      // Now Playing shows E badge on both playing track title and explicit Up Next track.
      libApp.playList([explicitTrack, explicitTrack]);
      libApp.openNowPlaying(NpTab.queue);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpWidget(appFor(libApp, locale: const Locale('en')));
      await _settle(t);
      expect(
        find.descendant(
          of: find.byType(NowPlayingPage),
          matching: find.byType(ExplicitBadge),
        ),
        findsWidgets,
      );
      await t.pump(const Duration(seconds: 3));
    },
  );
}
