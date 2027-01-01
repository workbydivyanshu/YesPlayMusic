import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/common.dart' show LineTabs;
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

class _WholeCatalogSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'whole', name: 'Whole');

  @override
  final ops = {Op.library, Op.isLiked};

  @override
  Future<m.SearchResult> library(m.SearchKind kind, {int offset = 0}) async {
    if (kind != m.SearchKind.tracks || offset > 0) {
      return const m.SearchResult(more: false);
    }
    return const m.SearchResult(
      tracks: [
        m.Track(id: 'w1', name: 'Whole One', duration: 1000),
        m.Track(id: 'w2', name: 'Whole Two', duration: 1000),
        m.Track(id: 'w3', name: 'Whole Three', duration: 1000),
      ],
      more: false,
    );
  }

  @override
  Future<Map<String, bool>> isLiked(List<String> ids) async => {
    for (final id in ids) id: id == 'w2',
  };
}

class _LikedEndpointSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'likedonly', name: 'LikedOnly');

  @override
  final ops = {Op.liked};

  @override
  Future<m.TrackPage> liked({int offset = 0}) async => offset > 0
      ? const m.TrackPage()
      : const m.TrackPage(
          tracks: [
            m.Track(id: 'l1', name: 'Fav One', duration: 1000),
            m.Track(id: 'l2', name: 'Fav Two', duration: 1000),
          ],
        );
}

File _file(String name) => File(p.join(AppState.supportDir(), name));
void _clean() {
  for (final name in ['prefs.json', 'liked.json']) {
    final f = _file(name);
    if (f.existsSync()) f.deleteSync();
  }
  final dir = Directory(AppState.supportDir());
  if (dir.existsSync()) {
    for (final e in dir.listSync()) {
      if (p.basename(e.path).startsWith('liked.json.corrupt-')) {
        e.deleteSync();
      }
    }
  }
}

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

Track _t(String title) =>
    Track(title: title, artist: 'Artist', cover: '', seconds: 180);

void main() {
  setUpAll(prepareEnv);
  setUp(_clean);
  tearDown(_clean);

  testWidgets('Liked tab shows only liked tracks, header order/count, and plays '
      'with queueFrom=liked', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final a = _t('Song A'), b = _t('Song B'), c = _t('Song C');
    app.library.tracks = [a, b, c];
    app.liked.addAll([a.key, c.key]);
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);

    expect(app.path, '/library/liked');
    final tabs = t.widget<LineTabs>(find.byType(LineTabs));
    expect(
      [for (final it in tabs.items) it.$1].take(5).toList(),
      ['Songs', 'Liked', 'Albums', 'Playlists', 'Artists'],
    );
    expect(tabs.items[0].$2, '3');
    expect(tabs.items[1].$2, '2');

    expect(find.text('Song A'), findsOneWidget);
    expect(find.text('Song B'), findsNothing);
    expect(find.text('Song C'), findsOneWidget);

    // Play pill starts the liked-filtered queue with from id "liked".
    t.widget<PlayPill>(find.byType(PlayPill)).onTap!();
    await t.pump();
    expect(app.queue.map((x) => x.title), ['Song A', 'Song C']);
    expect(app.queueFrom, 'liked');
    app.clearQueue();
  });

  testWidgets('unliking a track removes it from the Liked tab live', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final a = _t('Alpha'), b = _t('Beta');
    app.library.tracks = [a, b];
    app.liked.addAll([a.key, b.key]);
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.text('Alpha'), findsOneWidget);

    app.toggleLike(a);
    await _frames(t);
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('empty liked state uses its localized message', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    app.library.tracks = [_t('Unliked')];
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);

    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.libraryNoLiked), findsOneWidget);
    expect(find.text('Unliked'), findsNothing);
  });

  testWidgets('filter and multi-select bulk bar apply in the Liked tab', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final a = _t('Alpha One'), b = _t('Beta Two');
    app.library.tracks = [a, b];
    app.liked.addAll([a.key, b.key]);
    app.clearQueue();
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);

    await t.enterText(find.byType(EditableText), 'ALPHA');
    await _frames(t);
    expect(find.text('Alpha One'), findsOneWidget);
    expect(find.text('Beta Two'), findsNothing);

    await t.enterText(find.byType(EditableText), '');
    await _frames(t);
    // Single tap plays from that row and does not reveal the bulk bar.
    await t.tap(find.text('Alpha One'));
    await _frames(t);
    expect(app.queue.map((x) => x.title), ['Alpha One', 'Beta Two']);
    expect(app.index, 0);
    expect(find.byKey(const ValueKey('songs-bulk-bar')), findsNothing);

    // Ctrl/meta tap selects the row and reveals the bulk bar without playing.
    app.clearQueue();
    await _frames(t);
    final toggleKey = Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await t.sendKeyDownEvent(toggleKey);
    await t.tap(find.text('Alpha One'));
    await t.sendKeyUpEvent(toggleKey);
    await _frames(t);
    expect(app.queue, isEmpty);
    expect(find.byKey(const ValueKey('songs-bulk-bar')), findsOneWidget);
  });

  testWidgets('Liked scroll position uses its own restoration segment', (
    t,
  ) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    final tracks = [for (var i = 0; i < 120; i++) _t('Track $i')];
    app.library.tracks = tracks;
    app.liked.addAll(tracks.map((t) => t.key));

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    app.open('/library/songs');
    await _frames(t);
    final songs = t.widget<ListView>(find.byType(ListView)).controller!;
    await t.drag(find.byType(ListView), const Offset(0, -500));
    await _frames(t);
    final songsOffset = songs.offset;
    expect(songsOffset, greaterThan(100));

    app.replace('/library/liked');
    await _frames(t);
    final liked = t.widget<ListView>(find.byType(ListView)).controller!;
    expect(liked.offset, 0);

    app.replace('/library/songs');
    await _frames(t);
    expect(
      t.widget<ListView>(find.byType(ListView)).controller!.offset,
      closeTo(songsOffset, 0.5),
    );
  });

  testWidgets('remote whole-catalog source filters by isLiked into Liked tab', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_WholeCatalogSource());
    app.pluginsLoaded = true;
    app.setSource('whole');
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Whole Two'), findsOneWidget);
    expect(find.text('Whole One'), findsNothing);
    expect(find.text('Whole Three'), findsNothing);
    expect(app.liked, contains('whole:w2'));
    final raw = jsonDecode(_file('liked.json').readAsStringSync()) as Map;
    expect(raw['keys'], contains('whole:w2'));
  });

  testWidgets('fake source with liked() only seeds and shows the Liked tab', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    app.sources.add(_LikedEndpointSource());
    app.pluginsLoaded = true;
    app.setSource('likedonly');
    app.open('/library/liked');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Fav One'), findsOneWidget);
    expect(find.text('Fav Two'), findsOneWidget);
    expect(app.liked, containsAll(['likedonly:l1', 'likedonly:l2']));
  });
}
