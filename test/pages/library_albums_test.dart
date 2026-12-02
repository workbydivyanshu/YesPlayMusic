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
}
