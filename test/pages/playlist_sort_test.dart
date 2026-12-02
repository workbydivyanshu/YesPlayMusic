import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/pages/playlist.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

Track _track(String title, String album) => Track.of(
  m.Track(
    id: title,
    name: title,
    source: 'demo',
    duration: 180000,
    album: m.Album(id: album, name: album),
  ),
);

void main() {
  setUpAll(prepareEnv);

  testWidgets('playlist title and album tabs toggle A-Z and Z-A stably', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final data = PlaylistData(
      name: 'Mix',
      owner: 'Tester',
      description: '',
      cover: '',
      rows: [
        (track: _track('Charlie', 'Beta'), added: ''),
        (track: _track('alpha', 'Gamma'), added: ''),
        (track: _track('Bravo', 'Alpha'), added: ''),
        (track: _track('Delta', 'Alpha'), added: ''),
      ],
    );
    await tester.pumpWidget(appFor(app, child: PlaylistPage(data: data)));
    await tester.pump(const Duration(milliseconds: 500));

    double topOf(String title) => tester.getTopLeft(find.text(title).first).dy;

    final byTitle = ['alpha', 'Bravo', 'Charlie', 'Delta'];
    await tester.tap(find.text('标题 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < byTitle.length - 1; i++) {
      expect(topOf(byTitle[i]), lessThan(topOf(byTitle[i + 1])));
    }

    // Clicking the active title tab again switches to Z-A, then back.
    await tester.tap(find.text('标题 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('标题 Z-A'), findsOneWidget);
    final byTitleDescending = byTitle.reversed.toList();
    for (var i = 0; i < byTitleDescending.length - 1; i++) {
      expect(
        topOf(byTitleDescending[i]),
        lessThan(topOf(byTitleDescending[i + 1])),
      );
    }

    await tester.tap(find.text('标题 Z-A'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('标题 A-Z'), findsOneWidget);
    for (var i = 0; i < byTitle.length - 1; i++) {
      expect(topOf(byTitle[i]), lessThan(topOf(byTitle[i + 1])));
    }

    // Switching dimensions selects Album A-Z in its default direction.
    await tester.tap(find.text('专辑 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    // Alpha -> Bravo, Delta (input order preserved); Beta -> Charlie; Gamma -> alpha
    expect(topOf('Bravo'), lessThan(topOf('Delta')));
    expect(topOf('Delta'), lessThan(topOf('Charlie')));
    expect(topOf('Charlie'), lessThan(topOf('alpha')));

    // Album Z-A reverses album groups while keeping equal album keys stable.
    await tester.tap(find.text('专辑 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('专辑 Z-A'), findsOneWidget);
    expect(topOf('alpha'), lessThan(topOf('Charlie')));
    expect(topOf('Charlie'), lessThan(topOf('Bravo')));
    expect(topOf('Bravo'), lessThan(topOf('Delta')));

    await tester.tap(find.text('专辑 Z-A'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('专辑 A-Z'), findsOneWidget);
    expect(topOf('Bravo'), lessThan(topOf('Delta')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('playlist sort direction has isolated scroll restoration', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final data = PlaylistData(
      name: 'Long',
      owner: 'Tester',
      description: '',
      cover: '',
      rows: [
        for (var i = 0; i < 100; i++)
          (track: _track('Song ${'$i'.padLeft(3, '0')}', 'Album'), added: ''),
      ],
    );
    await tester.pumpWidget(
      appFor(
        app,
        child: PlaylistPage(data: data, restorationKey: 'playlist-test'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    ListView list() => tester.widget<ListView>(find.byType(ListView));
    Future<void> jump(double offset) async {
      list().controller!.jumpTo(offset);
      await tester.pump();
    }

    expect(list().controller!.position.maxScrollExtent, greaterThan(500));
    await tester.pump();
    await jump(300);

    await tester.tap(find.text('标题 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(list().controller!.offset, 0);
    await tester.pump();
    await jump(160);

    await tester.tap(find.text('标题 A-Z'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('标题 Z-A'), findsOneWidget);
    expect(list().controller!.offset, 0);
    await tester.pump();
    await jump(220);

    await tester.tap(find.text('标题 Z-A'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(list().controller!.offset, closeTo(160, 0.5));

    await tester.tap(find.text('默认'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(list().controller!.offset, closeTo(300, 0.5));
    expect(tester.takeException(), isNull);
  });
}
