import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

void main() {
  setUpAll(prepareEnv);

  testWidgets('collapsed spine keeps its title visible beside a long artist', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const selected = Album(
      id: 'selected',
      title: 'Selected album',
      artist: 'Selected artist',
      cover: '',
      year: 2025,
      spine: 40,
    );
    final collapsed = Album(
      id: 'collapsed',
      title: 'Scout Ensemble',
      artist: List.generate(25, (i) => 'Scout Artist ${i + 1}').join(', '),
      cover: '',
      year: 2025,
      spine: 40,
    );
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.albums = [selected, collapsed];
    app.shelfId = selected.id;

    await tester.pumpWidget(
      appFor(app, child: const LibraryPage(tab: 'albums')),
    );
    await tester.pumpAndSettle();

    RenderParagraph spineText(String text) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(RotatedBox),
            matching: find.text(text),
          ),
        );

    final title = spineText(collapsed.title);
    expect(title.size.width, greaterThan(0));
    expect(title.didExceedMaxLines, isFalse);
    final artist = spineText(collapsed.artist);
    expect(artist.size.width, greaterThan(0));
    expect(artist.didExceedMaxLines, isTrue);
    expect(artist.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large album shelf mounts only records near the viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.albums = [
      for (var i = 0; i < 1000; i++)
        Album(
          id: 'shelf-$i',
          title: 'Shelf Album $i',
          artist: 'Shelf Artist',
          cover: '',
          year: 2025,
          spine: 48,
        ),
    ];
    app.shelfId = 'shelf-500';

    await tester.pumpWidget(
      appFor(app, child: const LibraryPage(tab: 'albums')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Shelf Album 500'), findsOneWidget);
    expect(find.text('Shelf Album 0'), findsNothing);
    expect(find.text('Shelf Album 999'), findsNothing);
    expect(
      find.textContaining('Shelf Album').evaluate().length,
      lessThan(100),
      reason: 'a 1000-album shelf must not instantiate every album card',
    );
    expect(tester.takeException(), isNull);
  });

  group('ShelfGeometry', () {
    double open(int i, double pos) => (1 - (i - pos).abs()).clamp(0.0, 1.0);

    double width(Album album, int i, double pos) {
      final o = open(i, pos);
      return album.spine + (420 - album.spine) * o + 16 * o;
    }

    ({List<double> lefts, List<double> widths, double shift}) reference(
      List<Album> albums,
      double pos,
      double viewportWidth,
    ) {
      final widths = [
        for (var i = 0; i < albums.length; i++) width(albums[i], i, pos),
      ];
      final centers = <double>[];
      final lefts = <double>[];
      var x = 0.0;
      for (final w in widths) {
        lefts.add(x);
        centers.add(x + w / 2);
        x += w + 4;
      }
      final double anchor;
      if (albums.length == 1) {
        anchor = centers[0] + pos * 48;
      } else {
        var lo = pos.floor();
        if (lo < 0) {
          lo = 0;
        } else if (lo > albums.length - 2) {
          lo = albums.length - 2;
        }
        anchor = centers[lo] + (centers[lo + 1] - centers[lo]) * (pos - lo);
      }
      return (lefts: lefts, widths: widths, shift: viewportWidth / 2 - anchor);
    }

    test('matches the exact full geometry pass at every shelf position', () {
      final albums = [
        for (var i = 0; i < 80; i++)
          Album(
            id: 'album-$i',
            title: 'Album $i',
            artist: 'Artist',
            cover: '',
            year: 2025,
            spine: 34 + (i * 17 % 39).toDouble(),
          ),
      ];
      final geometry = ShelfGeometry(albums);
      final positions = [
        -0.4,
        -0.05,
        0.0,
        0.2,
        0.999,
        1.0,
        1.5,
        31.25,
        78.0,
        78.6,
        79.4,
      ];
      for (final viewport in [320.0, 975.0, 1600.0]) {
        for (final pos in positions) {
          final expected = reference(albums, pos, viewport);
          final frame = geometry.frame(pos, viewport);
          expect(frame.shift, closeTo(expected.shift, 1e-9));
          for (var i = 0; i < albums.length; i++) {
            expect(
              frame.widthAt(i),
              closeTo(expected.widths[i], 1e-9),
              reason: 'width $i at $pos',
            );
            expect(
              frame.leftAt(i),
              closeTo(expected.lefts[i], 1e-9),
              reason: 'left $i at $pos',
            );
          }

          final visible = [
            for (var i = 0; i < albums.length; i++)
              if (expected.shift + expected.lefts[i] < viewport + 160 &&
                  expected.shift + expected.lefts[i] + expected.widths[i] >
                      -160)
                i,
          ];
          expect(
            frame.visibleIndexes(),
            visible,
            reason: 'visible indexes at pos $pos, viewport $viewport',
          );
        }
      }
    });

    test('visibility is small even in a large shelf', () {
      final albums = [
        for (var i = 0; i < 5000; i++)
          Album(
            id: 'album-$i',
            title: 'Album $i',
            artist: 'Artist',
            cover: '',
            year: 2025,
            spine: 48,
          ),
      ];
      final visible = ShelfGeometry(albums).frame(2500, 1200).visibleIndexes();
      expect(visible, isNotEmpty);
      expect(visible.length, lessThan(60));
      expect(visible, contains(2500));
    });
  });
}
