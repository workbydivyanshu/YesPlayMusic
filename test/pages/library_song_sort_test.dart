import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/pages/common.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

Track _track(
  String title, {
  String artist = '',
  String album = '',
  DateTime? added,
  int seconds = 180,
}) => Track(
  title: title,
  artist: artist,
  album: album,
  cover: '',
  seconds: seconds,
  added: added,
);

List<String> _titles(List<Track> tracks) => [for (final t in tracks) t.title];

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

void main() {
  setUpAll(prepareEnv);

  group('sortedLibraryTracks', () {
    test('sorts added time newest first with deterministic fallbacks', () {
      final same = DateTime(2024, 1, 1);
      final input = [
        _track('undated A'),
        _track('same A', added: same),
        _track('old', added: DateTime(2020, 1, 2)),
        _track('undated B'),
        _track('new', added: DateTime(2026, 1, 1)),
        _track('same B', added: same),
      ];
      final original = _titles(input);

      final sorted = sortedLibraryTracks(input, LibrarySongSort.added);

      expect(_titles(sorted), [
        'new',
        'same A',
        'same B',
        'old',
        'undated A',
        'undated B',
      ]);
      expect(_titles(input), original, reason: 'sorting must not mutate input');
    });

    test('sorts titles A-Z case-insensitively and groups section initials', () {
      final sorted = sortedLibraryTracks([
        _track('delta'),
        _track('Bravo'),
        _track('alpha'),
        _track('Charlie'),
      ], LibrarySongSort.title);

      expect(_titles(sorted), ['alpha', 'Bravo', 'Charlie', 'delta']);
      expect(sortInitial(' alpha'), 'A');
      expect(sortInitial('99 Red Balloons'), '#');
      expect(sortInitial(''), '#');
    });

    test('sorts artists and albums case-insensitively by their own fields', () {
      final input = [
        _track('one', artist: 'charlie', album: 'Beta'),
        _track('two', artist: 'Alpha', album: 'Gamma'),
        _track('three', artist: 'bravo', album: 'alpha'),
      ];

      expect(_titles(sortedLibraryTracks(input, LibrarySongSort.artist)), [
        'two',
        'three',
        'one',
      ]);
      expect(_titles(sortedLibraryTracks(input, LibrarySongSort.album)), [
        'three',
        'one',
        'two',
      ]);
    });

    test('keeps input order for identical A-Z keys', () {
      final sorted = sortedLibraryTracks([
        _track('SameTitle', artist: 'first'),
        _track('sametitle', artist: 'second'),
      ], LibrarySongSort.title);

      expect([for (final t in sorted) t.artist], ['first', 'second']);
    });

    test('descending sorts Z-A while preserving tie input order', () {
      final sorted = sortedLibraryTracks(
        [_track('alpha'), _track('Charlie'), _track('Bravo'), _track('delta')],
        LibrarySongSort.title,
        descending: true,
      );
      expect(_titles(sorted), ['delta', 'Charlie', 'Bravo', 'alpha']);

      final input = [
        _track('one', artist: 'charlie', album: 'Beta'),
        _track('two', artist: 'Alpha', album: 'Gamma'),
        _track('three', artist: 'bravo', album: 'alpha'),
      ];
      expect(
        _titles(
          sortedLibraryTracks(input, LibrarySongSort.artist, descending: true),
        ),
        ['one', 'three', 'two'],
      );
      expect(
        _titles(
          sortedLibraryTracks(input, LibrarySongSort.album, descending: true),
        ),
        ['two', 'one', 'three'],
      );

      final tied = sortedLibraryTracks(
        [
          _track('SameTitle', artist: 'first'),
          _track('sametitle', artist: 'second'),
        ],
        LibrarySongSort.title,
        descending: true,
      );
      expect([for (final t in tied) t.artist], ['first', 'second']);
    });

    test('descending does not change Date Added newest-first order', () {
      final sorted = sortedLibraryTracks(
        [
          _track('old', added: DateTime(2020)),
          _track('new', added: DateTime(2026)),
        ],
        LibrarySongSort.added,
        descending: true,
      );
      expect(_titles(sorted), ['new', 'old']);
    });

    test('sorts duration with unknown last both ways and stable ties', () {
      final input = [
        _track('unknown A', seconds: 0),
        _track('short', seconds: 60),
        _track('long', seconds: 300),
        _track('tie A', seconds: 120),
        _track('tie B', seconds: 120),
        _track('negative', seconds: -5),
      ];
      final original = _titles(input);
      expect(_titles(sortedLibraryTracks(input, LibrarySongSort.duration)), [
        'short',
        'tie A',
        'tie B',
        'long',
        'unknown A',
        'negative',
      ]);
      expect(
        _titles(
          sortedLibraryTracks(
            input,
            LibrarySongSort.duration,
            descending: true,
          ),
        ),
        ['long', 'tie A', 'tie B', 'short', 'unknown A', 'negative'],
      );
      expect(_titles(input), original, reason: 'sorting must not mutate input');
    });
  });

  testWidgets('duration sort tab orders shortest first and toggles to longest', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.selectSongSort(LibrarySongSort.added);
    app.library.tracks = [
      _track('Long', seconds: 300),
      _track('Unknown', seconds: 0),
      _track('Short', seconds: 60),
      _track('Mid', seconds: 120),
    ];
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'songs'),
      ),
    );
    await tester.pumpAndSettle();

    double topOf(String text) => tester.getTopLeft(find.text(text).first).dy;
    void expectOrder(List<String> titles) {
      for (var i = 0; i < titles.length - 1; i++) {
        expect(
          topOf(titles[i]),
          lessThan(topOf(titles[i + 1])),
          reason: '${titles[i]} should appear above ${titles[i + 1]}',
        );
      }
    }

    expectOrder(['Long', 'Unknown', 'Short', 'Mid']);

    await tester.tap(find.text('Shortest First'));
    await tester.pumpAndSettle();
    expect(app.songSort, LibrarySongSort.duration);
    expect(app.songSortDescending, isFalse);
    expectOrder(['Short', 'Mid', 'Long', 'Unknown']);

    await tester.tap(find.text('Shortest First'));
    await tester.pumpAndSettle();
    expect(find.text('Longest First'), findsOneWidget);
    expect(app.songSortDescending, isTrue);
    expectOrder(['Long', 'Mid', 'Short', 'Unknown']);

    await tester.tap(find.text('Date Added'));
    await tester.pumpAndSettle();
    expect(app.songSort, LibrarySongSort.added);
    expect(app.songSortDescending, isFalse);
    expectOrder(['Long', 'Unknown', 'Short', 'Mid']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('song sort tabs reorder the library list and letter rail', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      _track('Charlie', artist: 'Zed', album: 'Middle', added: DateTime(2020)),
      _track('Bravo', artist: 'Amy', album: 'Top', added: DateTime(2024)),
      _track('Alpha', artist: 'Ben', album: 'First', added: DateTime(2026)),
    ];
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'songs'),
      ),
    );
    await tester.pumpAndSettle();

    double topOf(String text) => tester.getTopLeft(find.text(text).first).dy;
    void expectOrder(List<String> titles) {
      for (var i = 0; i < titles.length - 1; i++) {
        expect(
          topOf(titles[i]),
          lessThan(topOf(titles[i + 1])),
          reason: '${titles[i]} should appear above ${titles[i + 1]}',
        );
      }
    }

    // The default remains added time, newest first.
    expectOrder(['Alpha', 'Bravo', 'Charlie']);

    await tester.tap(find.text('Title A-Z'));
    await tester.pumpAndSettle();
    expectOrder(['Alpha', 'Bravo', 'Charlie']);
    expect(app.songSortDescending, isFalse);
    for (final initial in ['A', 'B', 'C']) {
      expect(find.text(initial), findsOneWidget);
    }

    await tester.tap(find.text('Title A-Z'));
    await tester.pumpAndSettle();
    expect(find.text('Title Z-A'), findsOneWidget);
    expect(app.songSortDescending, isTrue);
    expectOrder(['Charlie', 'Bravo', 'Alpha']);

    await tester.tap(find.text('Title Z-A'));
    await tester.pumpAndSettle();
    expect(find.text('Title A-Z'), findsOneWidget);
    expect(app.songSortDescending, isFalse);
    expectOrder(['Alpha', 'Bravo', 'Charlie']);

    final rail = tester.widget<CustomPaint>(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is YearTicksPainter,
      ),
    );
    final labels = [
      for (final p in (rail.painter! as YearTicksPainter).placedMarks)
        p.mark.label,
    ];
    expect(labels, containsAll(['A', 'B', 'C']));

    await tester.tap(find.text('Artist A-Z'));
    await tester.pumpAndSettle();
    expect(app.songSortDescending, isFalse);
    expectOrder(['Bravo', 'Alpha', 'Charlie']);

    await tester.tap(find.text('Artist A-Z'));
    await tester.pumpAndSettle();
    expect(find.text('Artist Z-A'), findsOneWidget);
    expectOrder(['Charlie', 'Alpha', 'Bravo']);

    await tester.tap(find.text('Album A-Z'));
    await tester.pumpAndSettle();
    expect(app.songSortDescending, isFalse);
    expectOrder(['Alpha', 'Charlie', 'Bravo']);

    await tester.tap(find.text('Album A-Z'));
    await tester.pumpAndSettle();
    expect(find.text('Album Z-A'), findsOneWidget);
    expectOrder(['Bravo', 'Charlie', 'Alpha']);

    await tester.tap(find.text('Date Added'));
    await tester.pumpAndSettle();
    expect(app.songSortDescending, isFalse);
    expectOrder(['Alpha', 'Bravo', 'Charlie']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('letter rail jumps to the start of an A-Z section', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      for (var i = 0; i < 10; i++) _track('Alpha $i'),
      for (var i = 0; i < 40; i++) _track('Bravo $i'),
      for (var i = 0; i < 20; i++) _track('Charlie $i'),
    ];
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: const LibraryPage(tab: 'songs'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title A-Z'));
    await tester.pumpAndSettle();

    YearTicksPainter painter() =>
        tester
                .widget<CustomPaint>(
                  find.byWidgetPredicate(
                    (w) => w is CustomPaint && w.painter is YearTicksPainter,
                  ),
                )
                .painter!
            as YearTicksPainter;
    final rail = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is YearTicksPainter,
    );
    final railTopLeft = tester.getTopLeft(rail);
    final markC = painter().placedMarks.firstWhere((p) => p.mark.label == 'C');

    await tester.tapAt(
      railTopLeft + Offset(36, (markC.top + markC.bottom) / 2),
    );
    await tester.pumpAndSettle();

    expect(find.text('C'), findsOneWidget);
    expect(find.text('Charlie 0'), findsOneWidget);
    final listTop = tester.getTopLeft(find.byType(ListView)).dy;
    final headerTop = tester.getTopLeft(find.text('C')).dy;
    expect(headerTop - listTop, lessThan(40));
    expect(tester.takeException(), isNull);
  });

  testWidgets('library header and toolbar sort tabs fit at 1280 in Russian', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [_track('song', added: DateTime(2026, 1, 1))];
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('ru'),
        child: const LibraryPage(tab: 'songs'),
      ),
    );
    await tester.pumpAndSettle();

    final libraryTabs = tester.getRect(find.byType(LineTabs));
    final sortTabs = tester.getRect(find.byType(TextTabs));
    // Header tabs stay left of the 240-wide FilterPill slot (right: 104).
    expect(libraryTabs.left, greaterThanOrEqualTo(40));
    expect(libraryTabs.right, lessThanOrEqualTo(1280 - 104 - 240));
    // Sort tabs moved into the 40px toolbar row below the header.
    expect(sortTabs.left, greaterThanOrEqualTo(40));
    expect(sortTabs.right, lessThanOrEqualTo(1280 - 40));
    expect(sortTabs.top, greaterThanOrEqualTo(122));
    expect(tester.takeException(), isNull);
  });
}
