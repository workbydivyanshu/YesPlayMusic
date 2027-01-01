import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/playlog.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

PlayEvent _ev(String key, String title, String artist, String album, int ts) =>
    PlayEvent(
      ts: ts,
      key: key,
      title: title,
      artist: artist,
      album: album,
      source: 'local',
      durationSec: 180,
      listenedSec: 90,
    );

void main() {
  setUpAll(prepareEnv);

  testWidgets('sidebar entry opens stats; stats lists aggregates and history', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final now = DateTime.now().millisecondsSinceEpoch;
    app.playEvents.addAll([
      _ev('local:1', 'First Song', 'Artist A', 'Album X', now - 2000),
      _ev('local:1', 'First Song', 'Artist A', 'Album X', now - 1000),
      _ev('local:2', 'Second Song', 'Artist B', 'Album Y', now),
    ]);
    app.open('/library/albums');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    final l = lookupAppLocalizations(const Locale('en'));

    final nav = find.byKey(const ValueKey('nav-clock'));
    expect(nav, findsOneWidget);
    await t.tap(nav);
    await _frames(t);
    expect(app.path, '/stats');
    expect(find.byKey(const ValueKey('stats-page')), findsOneWidget);
    expect(find.text(l.statsTitle), findsWidgets);
    expect(find.text('3'), findsWidgets);
    expect(find.text('First Song'), findsOneWidget);
    expect(find.text('Second Song'), findsOneWidget);
    expect(find.byKey(const ValueKey('stats-bar-29')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('stats-history-btn')));
    await _frames(t);
    expect(app.path, '/history');
    expect(find.byKey(const ValueKey('history-page')), findsOneWidget);
    expect(find.byKey(const ValueKey('history-row-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('history-row-2')), findsOneWidget);
    expect(find.text(l.historyTitle), findsOneWidget);
  });

  testWidgets('clear stats asks for confirmation and wipes the log', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    app.playEvents.add(
      _ev('local:1', 'First Song', 'Artist A', 'Album X',
          DateTime.now().millisecondsSinceEpoch),
    );
    app.open('/stats');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    final l = lookupAppLocalizations(const Locale('en'));
    await t.tap(find.byKey(const ValueKey('stats-clear-btn')));
    await _frames(t);
    expect(find.text(l.statsClearTitle), findsOneWidget);
    expect(app.playEvents, hasLength(1));

    await t.tap(find.text(l.statsClear).last);
    await _frames(t);
    expect(app.playEvents, isEmpty);
    expect(find.text(l.statsEmpty), findsOneWidget);
  });

  testWidgets('history page shows empty state with no events', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final app = AppState();
    addTearDown(app.dispose);
    app.open('/history');
    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(
      find.text(lookupAppLocalizations(const Locale('en')).historyEmpty),
      findsOneWidget,
    );
  });
}
