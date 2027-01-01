import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/common.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/pages/page_skeletons.dart';
import 'package:yesplaymusic/shortcuts.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

class _SourceSwitchApp extends _LibraryApp {
  String current = 'local';

  @override
  String get effectiveSourceId => current;
}

class _LinkSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'test', name: 'Test');

  @override
  final Set<String> ops = {Op.artist, Op.album, Op.like};

  @override
  Future<void> like(String id, bool on) async {}
}

class _StreamSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'test', name: 'Test');

  @override
  final Set<String> ops = {Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      const m.AudioStream(url: 'file:///test.flac', type: 'flac');
}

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

class _TrackedSong extends Track {
  _TrackedSong()
    : super(title: 'Old song', artist: '', cover: '', seconds: 180);

  int durationReads = 0;

  @override
  String get dur {
    durationReads++;
    return super.dur;
  }
}

Track _sourceTrack(String id, {bool unavailable = false, String? title}) =>
    Track.of(
      m.Track(
        id: id,
        name: title ?? 'Song $id',
        source: 'test',
        duration: 180000,
        unavailable: unavailable,
      ),
    );

void main() {
  setUpAll(prepareEnv);

  test(
    'year rail tap and drag fractions agree at tick centers and endpoints',
    () {
      for (var tick = 0; tick < YearTicksPainter.n; tick++) {
        expect(
          YearTicksPainter.fracForY(YearTicksPainter.yForTick(tick)),
          closeTo(YearTicksPainter.fracForTick(tick), 1e-9),
          reason: 'tick $tick',
        );
      }
      expect(YearTicksPainter.fracForY(-1), 0.0);
      expect(YearTicksPainter.fracForY(0), 0.0);
      expect(YearTicksPainter.fracForY(YearTicksPainter.railHeight), 1.0);
      expect(YearTicksPainter.fracForY(YearTicksPainter.railHeight + 1), 1.0);
    },
  );

  testWidgets('scrolling updates the year rail without reformatting songs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final oldSong = _TrackedSong();
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      oldSong,
      for (var i = 0; i < 40; i++)
        Track(
          title: 'Song $i',
          artist: '',
          cover: '',
          seconds: 180,
          added: DateTime(2025, 1, i + 1),
        ),
    ];
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF0B0B0D),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, _) {
          syncGlobalL10n(context);
          return AppScope(
            state: app,
            child: const LibraryPage(tab: 'songs'),
          );
        },
      ),
    );
    await tester.pumpAndSettle();

    final list = find.byType(ListView);
    final controller = tester.widget<ListView>(list).controller!;
    final rail = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.size.width == 44 && w.painter != null,
    );
    final oldPaint = tester.widget<CustomPaint>(rail).painter!;
    expect(find.text(oldSong.title), findsNothing);
    final initialReads = oldSong.durationReads;
    expect(initialReads, greaterThan(0));

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(list),
        scrollDelta: const Offset(0, 300),
      ),
    );
    await tester.pump();

    expect(controller.offset, 300);
    expect(
      tester.widget<CustomPaint>(rail).painter!.shouldRepaint(oldPaint),
      isTrue,
    );
    expect(oldSong.durationReads, initialReads);
  });
  Future<void> pumpSongs(WidgetTester tester, _LibraryApp app) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF0B0B0D),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, _) {
          syncGlobalL10n(context);
          return AppScope(
            state: app,
            child: const LibraryPage(tab: 'songs'),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('unrelated app updates reuse prepared song row metadata', (
    tester,
  ) async {
    final oldSong = _TrackedSong();
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      oldSong,
      for (var i = 0; i < 12; i++)
        Track(
          title: 'Song $i',
          artist: '',
          cover: '',
          seconds: 180,
          added: DateTime(2025, 1, i + 1),
        ),
    ];
    await pumpSongs(tester, app);

    final initialReads = oldSong.durationReads;
    expect(initialReads, greaterThan(0));

    app.update(() {});
    await tester.pump();
    expect(oldSong.durationReads, initialReads);

    app.update(() => app.library.tracks = List.of(app.library.tracks));
    await tester.pumpAndSettle();
    final refreshedReads = oldSong.durationReads;
    expect(refreshedReads, greaterThan(initialReads));

    app.update(() {});
    await tester.pump();
    expect(oldSong.durationReads, refreshedReads);

    app.update(() => app.songSort = LibrarySongSort.title);
    await tester.pumpAndSettle();
    final sortedReads = oldSong.durationReads;
    expect(sortedReads, greaterThan(refreshedReads));

    app.update(() {});
    await tester.pump();
    expect(oldSong.durationReads, sortedReads);

    app.update(() => app.songSortDescending = true);
    await tester.pumpAndSettle();
    final descendingReads = oldSong.durationReads;
    expect(descendingReads, greaterThan(sortedReads));

    app.update(() {});
    await tester.pump();
    expect(oldSong.durationReads, descendingReads);
  });

  testWidgets(
    'unavailable library songs are greyed out and excluded from queues',
    (tester) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      final unavailable = _sourceTrack('bad', unavailable: true);
      final first = _sourceTrack('first');
      final second = _sourceTrack('second');
      app.library.tracks = [unavailable, first, second];
      await pumpSongs(tester, app);

      final unavailableTitle = find.byWidgetPredicate(
        (w) => w is Text && w.data == unavailable.title,
      );
      expect(unavailableTitle, findsOneWidget);
      expect(tester.widget<Text>(unavailableTitle).style!.color, P.faint);
      final unavailableRow = tester.widget<Tap>(
        find.ancestor(of: unavailableTitle, matching: find.byType(Tap)).last,
      );
      expect(unavailableRow.onTap, isNotNull);

      tester.widget<PlayPill>(find.byType(PlayPill)).onTap!();
      expect([for (final t in app.queue) t.ref!.id], ['first', 'second']);
      expect(app.index, 0);
      app.clearQueue();

      tester.widget<SoftPill>(find.byType(SoftPill)).onTap!();
      expect([
        for (final t in app.queue) t.ref!.id,
      ], unorderedEquals(['first', 'second']));
      app.clearQueue();

      // Single click on an unavailable row only moves the cursor: no play,
      // no selection.
      final l = lookupAppLocalizations(const Locale('en'));
      final unavailableCenter = tester.getCenter(unavailableTitle);
      await tester.tapAt(unavailableCenter);
      await tester.pumpAndSettle();
      expect(app.queue, isEmpty);
      expect(app.playing, isFalse);
      expect(find.text(l.selectedCount(1)), findsNothing);

      // Single click on a playable row plays from that row's index.
      final secondTitle = find.byWidgetPredicate(
        (w) => w is Text && w.data == second.title,
      );
      final secondCenter = tester.getCenter(secondTitle);
      await tester.tapAt(secondCenter);
      await tester.pumpAndSettle();
      expect([for (final t in app.queue) t.ref!.id], ['first', 'second']);
      expect(app.index, 1);
    },
  );

  testWidgets('with every song unavailable the pills build no queue', (
    tester,
  ) async {
    final app = _LibraryApp();
    addTearDown(app.dispose);
    // AppState restores the persisted player queue, which other tests in this
    // file may have populated: start from an empty one.
    app.clearQueue();
    app.library.tracks = [
      _sourceTrack('gone-a', unavailable: true),
      _sourceTrack('gone-b', unavailable: true),
    ];
    await pumpSongs(tester, app);

    tester.widget<PlayPill>(find.byType(PlayPill)).onTap!();
    expect(app.queue, isEmpty);
    expect(app.playing, isFalse);
    tester.widget<SoftPill>(find.byType(SoftPill)).onTap!();
    expect(app.queue, isEmpty);
    expect(app.playing, isFalse);
  });

  testWidgets('the row-index play affordance is disabled when unavailable', (
    tester,
  ) async {
    final app = _LibraryApp();
    addTearDown(app.dispose);
    final unavailable = _sourceTrack('bad', unavailable: true);
    final good = _sourceTrack('good');
    app.library.tracks = [unavailable, good];
    await pumpSongs(tester, app);

    for (final (track, enabled) in [(unavailable, false), (good, true)]) {
      final title = find.byWidgetPredicate(
        (w) => w is Text && w.data == track.title,
      );
      final row = find.ancestor(of: title, matching: find.byType(Tap)).last;
      final index = find.descendant(of: row, matching: find.byType(RowIndex));
      expect(index, findsOneWidget);
      if (enabled) {
        expect(tester.widget<RowIndex>(index).onTap, isNotNull);
      } else {
        expect(tester.widget<RowIndex>(index).onTap, isNull);
      }
    }
  });

  Finder findRail() => find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is YearTicksPainter,
  );

  YearTicksPainter railPainter(WidgetTester tester) =>
      tester.widget<CustomPaint>(findRail()).painter! as YearTicksPainter;

  testWidgets('year rail drag matches tap at tick centers and endpoints', (
    tester,
  ) async {
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      for (var i = 0; i < 80; i++)
        Track(
          title: 'Song $i',
          artist: '',
          cover: '',
          seconds: 180,
          added: DateTime(2026, 1, 1),
        ),
    ];
    await pumpSongs(tester, app);

    final railTopLeft = tester.getTopLeft(findRail());
    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    Offset tickPos(int tick) =>
        railTopLeft + Offset(10, YearTicksPainter.yForTick(tick));

    Future<double> tapTick(int tick) async {
      await tester.tapAt(tickPos(tick));
      await tester.pumpAndSettle();
      return controller.offset;
    }

    Future<double> dragToTick(int tick, int from) async {
      final gesture = await tester.startGesture(tickPos(from));
      await tester.pump();
      await gesture.moveTo(tickPos(tick));
      await tester.pumpAndSettle();
      await gesture.up();
      await tester.pumpAndSettle();
      return controller.offset;
    }

    for (final tick in [0, 10, YearTicksPainter.n - 1]) {
      final from = tick == 0 ? 10 : 0;
      final tapped = await tapTick(tick);
      expect(railPainter(tester).cur, tick, reason: 'tap tick $tick');
      final dragged = await dragToTick(tick, from);
      expect(railPainter(tester).cur, tick, reason: 'drag tick $tick');
      expect(dragged, closeTo(tapped, 0.01), reason: 'tick $tick');
    }
  });

  testWidgets(
    'year rail places labels at each year start, hovers accurately, and jumps to first song',
    (tester) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [
        for (var i = 0; i < 4; i++)
          Track(
            title: 'Nov $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2026, 11, 20 - i),
          ),
        for (var i = 0; i < 30; i++)
          Track(
            title: 'Oct $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2026, 10, 1),
          ),
        for (var i = 0; i < 10; i++)
          Track(
            title: 'Mar $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2020, 3, 1),
          ),
      ];
      await pumpSongs(tester, app);

      final rail = findRail();
      final railTopLeft = tester.getTopLeft(rail);
      final initial = railPainter(tester);
      expect(initial.placedMarks.map((p) => p.mark.label).toList(), [
        '2026',
        '2020',
      ]);
      final mark2026 = initial.placedMarks[0];
      final mark2020 = initial.placedMarks[1];
      expect(mark2026.mark.frac, 0.0);
      expect(mark2020.mark.frac, greaterThan(0.9));
      expect(mark2020.top, greaterThan(450));

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);

      // Hover directly on the 2020 label -> must show 2020.03, not 2026.10.
      final label2020Center =
          railTopLeft + Offset(36, (mark2020.top + mark2020.bottom) / 2);
      await pointer.moveTo(label2020Center);
      await tester.pumpAndSettle();
      expect(railPainter(tester).hoverLabel, '2020.03');

      // Hover in the middle of the rail -> must show 2026.10.
      await pointer.moveTo(railTopLeft + const Offset(10, 200));
      await tester.pumpAndSettle();
      expect(railPainter(tester).hoverLabel, '2026.10');

      // Near a tick boundary, tapping an unmarked tick must scroll to the
      // same offset that hover previewed (the snapped tick center).
      final boundaryPos =
          railTopLeft + Offset(10, YearTicksPainter.yForTick(10) + 4);
      await pointer.moveTo(boundaryPos);
      await tester.pumpAndSettle();
      expect(railPainter(tester).hover, 10);
      await tester.tapAt(boundaryPos);
      await tester.pumpAndSettle();
      final listCtrl = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      final offsetFromEdge = listCtrl.offset;
      expect(railPainter(tester).cur, 10);

      await tester.tapAt(
        railTopLeft + Offset(10, YearTicksPainter.yForTick(10)),
      );
      await tester.pumpAndSettle();
      expect(listCtrl.offset, closeTo(offsetFromEdge, 0.01));

      // Tap the 2020 label -> must scroll 2020-3 and first 2020 song to the top.
      await tester.tapAt(label2020Center);
      await tester.pumpAndSettle();
      expect(find.text('2020-3'), findsOneWidget);
      expect(find.text('Mar 0'), findsOneWidget);
      final listTop = tester.getTopLeft(find.byType(ListView)).dy;
      final headerTop = tester.getTopLeft(find.text('2020-3')).dy;
      expect(headerTop - listTop, lessThan(40));
      expect(railPainter(tester).cur, mark2020.tick);

      // Tap the 2026 label -> must jump back to the very top.
      final label2026Center =
          railTopLeft + Offset(36, (mark2026.top + mark2026.bottom) / 2);
      await tester.tapAt(label2026Center);
      await tester.pumpAndSettle();
      final controller = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      expect(controller.offset, 0.0);
      expect(find.text('2026-11'), findsOneWidget);
      expect(find.text('Nov 0'), findsOneWidget);
    },
  );

  testWidgets(
    'clamped bottom year still hovers its own month and jumps to it',
    (tester) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [
        for (var i = 0; i < 30; i++)
          Track(
            title: 'Oct $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2026, 10, 1),
          ),
        for (var i = 0; i < 2; i++)
          Track(
            title: 'Mar $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2020, 3, 1),
          ),
      ];
      await pumpSongs(tester, app);

      final rail = findRail();
      final railTopLeft = tester.getTopLeft(rail);
      final mark2020 = railPainter(tester).placedMarks
          .firstWhere((p) => p.mark.label == '2020');
      expect(mark2020.mark.frac, 1.0);

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);

      final label2020Center =
          railTopLeft + Offset(36, (mark2020.top + mark2020.bottom) / 2);
      await pointer.moveTo(label2020Center);
      await tester.pumpAndSettle();
      expect(railPainter(tester).hoverLabel, '2020.03');

      await tester.tapAt(label2020Center);
      await tester.pumpAndSettle();
      expect(find.text('2020-3'), findsOneWidget);
      expect(find.text('Mar 0'), findsOneWidget);
    },
  );

  testWidgets(
    'rail supports more than 6 years without fixed slots or overlap',
    (tester) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [
        for (var year = 2026; year >= 2019; year--)
          for (var i = 0; i < 12; i++)
            Track(
              title: 'Y$year-$i',
              artist: '',
              cover: '',
              seconds: 45,
              added: DateTime(year, 6, 1),
            ),
      ];
      await pumpSongs(tester, app);

      final rail = findRail();
      final railTopLeft = tester.getTopLeft(rail);
      final placed = railPainter(tester).placedMarks;
      expect(placed.length, 8);
      for (var i = 1; i < placed.length; i++) {
        expect(placed[i].top, greaterThan(placed[i - 1].bottom));
      }

      final mark2019 = placed.last;
      expect(mark2019.mark.label, '2019');
      await tester.tapAt(
        railTopLeft + Offset(36, (mark2019.top + mark2019.bottom) / 2),
      );
      await tester.pumpAndSettle();
      expect(find.text('2019-6'), findsOneWidget);
      expect(find.text('Y2019-0'), findsOneWidget);
    },
  );

  testWidgets(
    'undated Earlier tracks and short non-scrollable lists work safely',
    (tester) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [
        for (var i = 0; i < 3; i++)
          Track(
            title: 'Recent $i',
            artist: '',
            cover: '',
            seconds: 45,
            added: DateTime(2026, 5, 1),
          ),
        Track(title: 'Undated', artist: '', cover: '', seconds: 45),
      ];
      await pumpSongs(tester, app);

      final rail = findRail();
      final railTopLeft = tester.getTopLeft(rail);
      final placed = railPainter(tester).placedMarks;
      expect(placed.map((p) => p.mark.label).toList(), ['2026']);

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);

      // Hover near the bottom of the rail -> shows Earlier label without NaN/errors.
      await pointer.moveTo(railTopLeft + const Offset(10, 520));
      await tester.pumpAndSettle();
      expect(railPainter(tester).hoverLabel, 'Earlier');

      // Tapping on a non-scrollable list is a safe no-op.
      await tester.tapAt(railTopLeft + const Offset(36, 30));
      await tester.pumpAndSettle();
      expect(find.text('Recent 0'), findsOneWidget);
    },
  );

  testWidgets('year rail active tick starts at tick 0 with no top dead zone', (
    tester,
  ) async {
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.library.tracks = [
      for (var i = 0; i < 60; i++)
        Track(
          title: 'Song $i',
          artist: '',
          cover: '',
          seconds: 180,
          added: DateTime(2026 - (i ~/ 20), 6, 1),
        ),
    ];
    await pumpSongs(tester, app);

    final rail = findRail();
    final topLeft = tester.getTopLeft(rail);
    final painter = railPainter(tester);
    expect(painter.cur, 0);
    expect(painter.placedMarks.first.tick, 0);
    expect(painter.placedMarks.first.top, 0.0);

    final controller = tester
        .widget<ListView>(find.byType(ListView))
        .controller!;
    // Tick 2 (y ~ 21) was inside the old 3-tick top dead zone; it must scroll down now.
    await tester.tapAt(topLeft + Offset(10, YearTicksPainter.yForTick(2)));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(railPainter(tester).cur, 2);

    // Tapping tick 0 returns to the top.
    await tester.tapAt(topLeft + Offset(10, YearTicksPainter.yForTick(0)));
    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);
    expect(railPainter(tester).cur, 0);
  });

  group('songs filter', () {
    Future<void> pumpControlled(
      WidgetTester tester,
      _LibraryApp app,
      ValueNotifier<Widget> page,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF0B0B0D),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          builder: (context, _) {
            syncGlobalL10n(context);
            return AppScope(
              state: app,
              child: ValueListenableBuilder<Widget>(
                valueListenable: page,
                builder: (_, child, _) => child,
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
    }

    String filterText(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    Finder closeFilter() =>
        find.byWidgetPredicate((w) => w is Ico && w.name == 'close');

    testWidgets('filters rows live, shows count, and plays the filtered list', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      final alpha1 = _sourceTrack('alpha-1');
      final beta = _sourceTrack('beta');
      final alpha2 = _sourceTrack('alpha-2');
      app.library.tracks = [alpha1, beta, alpha2];
      await pumpSongs(tester, app);

      await tester.enterText(find.byType(EditableText), 'ALPHA');
      await tester.pumpAndSettle();
      expect(find.text(alpha1.title), findsOneWidget);
      expect(find.text(alpha2.title), findsOneWidget);
      expect(find.text(beta.title), findsNothing);
      final l = lookupAppLocalizations(const Locale('en'));
      expect(find.text(l.countTracks(2)), findsWidgets);

      tester.widget<PlayPill>(find.byType(PlayPill)).onTap!();
      await tester.pump();
      expect([for (final t in app.queue) t.ref!.id], ['alpha-1', 'alpha-2']);
      expect(app.index, 0);
      app.clearQueue();

      tester.widget<SoftPill>(find.byType(SoftPill)).onTap!();
      await tester.pump();
      expect([
        for (final t in app.queue) t.ref!.id,
      ], unorderedEquals(['alpha-1', 'alpha-2']));
      app.clearQueue();
    });

    testWidgets('filtered rows keep their cached metadata across app updates', (
      tester,
    ) async {
      final tracked = _TrackedSong();
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [tracked, _sourceTrack('beta')];
      await pumpSongs(tester, app);

      final initialReads = tracked.durationReads;
      expect(initialReads, greaterThan(0));
      await tester.enterText(find.byType(EditableText), 'old');
      await tester.pumpAndSettle();
      expect(find.text(tracked.title), findsOneWidget);
      expect(find.text('Song beta'), findsNothing);
      final filteredReads = tracked.durationReads;

      app.update(() {});
      await tester.pump();
      expect(tracked.durationReads, filteredReads);
      expect(find.text(tracked.title), findsOneWidget);
    });

    testWidgets('Esc clears non-empty filter text and keeps field focus', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      final alpha = _sourceTrack('alpha');
      final beta = _sourceTrack('beta');
      app.library.tracks = [alpha, beta];
      await pumpSongs(tester, app);

      await tester.enterText(find.byType(EditableText), 'alpha');
      await tester.pumpAndSettle();
      expect(filterText(tester), 'alpha');
      expect(find.text(beta.title), findsNothing);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(filterText(tester), isEmpty);
      expect(find.text(alpha.title), findsOneWidget);
      expect(find.text(beta.title), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
    });

    testWidgets('no-match state shows message, disables pills and hides list', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      app.library.tracks = [_sourceTrack('alpha'), _sourceTrack('beta')];
      await pumpSongs(tester, app);

      await tester.enterText(find.byType(EditableText), 'zzz');
      await tester.pumpAndSettle();
      final l = lookupAppLocalizations(const Locale('en'));
      expect(find.text(l.libraryNoMatch('zzz')), findsOneWidget);
      expect(find.text(l.countTracks(0)), findsOneWidget);
      expect(find.byType(ListView), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is YearTicksPainter,
        ),
        findsNothing,
      );
      expect(tester.widget<PlayPill>(find.byType(PlayPill)).enabled, isFalse);
      expect(tester.widget<SoftPill>(find.byType(SoftPill)).enabled, isFalse);
      await tester.tap(find.byType(PlayPill), warnIfMissed: false);
      await tester.pump();
      expect(app.queue, isEmpty);

      await tester.tap(closeFilter());
      await tester.pumpAndSettle();
      expect(filterText(tester), isEmpty);
      expect(find.byType(ListView), findsOneWidget);
      expect(find.text('Song alpha'), findsOneWidget);
    });

    testWidgets(
      'clearing the filter never jumps scroll and non-empty edits do',
      (tester) async {
        final app = _LibraryApp();
        addTearDown(app.dispose);
        app.library.tracks = [
          for (var i = 0; i < 30; i++)
            Track(title: 'Match $i', artist: '', cover: '', seconds: 180),
          for (var i = 0; i < 30; i++)
            Track(title: 'Other $i', artist: '', cover: '', seconds: 180),
        ];
        await pumpSongs(tester, app);

        await tester.enterText(find.byType(EditableText), 'Match');
        await tester.pumpAndSettle();
        final controller = tester
            .widget<ListView>(find.byType(ListView))
            .controller!;
        expect(controller.offset, 0.0);

        // A non-empty query change jumps back to the top.
        controller.jumpTo(80);
        await tester.pump();
        expect(controller.offset, closeTo(80, 0.01));
        await tester.enterText(find.byType(EditableText), 'Match 1');
        await tester.pumpAndSettle();
        expect(controller.offset, 0.0);

        // Clearing to empty keeps the clamped offset instead of jumping.
        controller.jumpTo(80);
        await tester.pump();
        expect(controller.offset, closeTo(80, 0.01));
        await tester.tap(closeFilter());
        await tester.pumpAndSettle();
        expect(filterText(tester), isEmpty);
        final after = tester
            .widget<ListView>(find.byType(ListView))
            .controller!;
        expect(after.offset, closeTo(80, 0.01));
        expect(find.text('Match 0'), findsOneWidget);
      },
    );

    testWidgets('no-match query change is a safe no-op for scroll jump', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.library.tracks = [_sourceTrack('alpha')];
      await pumpSongs(tester, app);
      await tester.enterText(find.byType(EditableText), 'zzz');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('filter query persists across library sub-tab switches', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      final alpha = _sourceTrack('alpha');
      final beta = _sourceTrack('beta');
      app.library.tracks = [alpha, beta];
      final page = ValueNotifier<Widget>(const LibraryPage(tab: 'songs'));
      addTearDown(page.dispose);
      await pumpControlled(tester, app, page);

      await tester.enterText(find.byType(EditableText), 'alpha');
      await tester.pumpAndSettle();
      expect(find.text(beta.title), findsNothing);

      page.value = const LibraryPage(tab: 'albums');
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      page.value = const LibraryPage(tab: 'songs');
      await tester.pumpAndSettle();
      expect(filterText(tester), 'alpha');
      expect(find.text(alpha.title), findsOneWidget);
      expect(find.text(beta.title), findsNothing);
    });

    testWidgets('filter clears when the library source changes', (
      tester,
    ) async {
      final app = _SourceSwitchApp();
      addTearDown(app.dispose);
      final alpha = _sourceTrack('alpha');
      final beta = _sourceTrack('beta');
      app.library.tracks = [alpha, beta];
      final page = ValueNotifier<Widget>(LibraryPage(tab: 'songs'));
      addTearDown(page.dispose);
      await pumpControlled(tester, app, page);

      await tester.enterText(find.byType(EditableText), 'alpha');
      await tester.pumpAndSettle();
      expect(find.text(beta.title), findsNothing);

      app.current = 'other';
      page.value = LibraryPage(tab: 'songs');
      await tester.pumpAndSettle();
      expect(filterText(tester), isEmpty);
      expect(find.text(alpha.title), findsOneWidget);
      expect(find.text(beta.title), findsOneWidget);
    });
  });

  group('row hover more menu', () {
    Future<_LibraryApp> pumpOverlaySongs(
      WidgetTester tester,
      List<Track> tracks,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      app.library.tracks = tracks;
      await tester.pumpWidget(
        appFor(
          app,
          locale: const Locale('en'),
          child: const LibraryPage(tab: 'songs'),
        ),
      );
      await tester.pumpAndSettle();
      return app;
    }

    Finder rowFinder(Track t) => find.byKey(ValueKey('song-row-1-${t.key}'));
    Finder moreIcon(Finder row) => find.descendant(
      of: row,
      matching: find.byWidgetPredicate((w) => w is Ico && w.name == 'more'),
    );
    AnimatedOpacity moreOpacity(WidgetTester tester, Finder row) =>
        tester.widget<AnimatedOpacity>(
          find
              .ancestor(
                of: moreIcon(row),
                matching: find.byType(AnimatedOpacity),
              )
              .first,
        );

    testWidgets('hover shows the more button and tapping it opens the menu', (
      tester,
    ) async {
      final track = _sourceTrack('alpha');
      final app = await pumpOverlaySongs(tester, [track]);
      final row = rowFinder(track);
      expect(moreOpacity(tester, row).opacity, 0);

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);
      await pointer.moveTo(tester.getCenter(find.text(track.title)));
      await tester.pumpAndSettle();
      expect(moreOpacity(tester, row).opacity, 1);
      expect(app.queue, isEmpty);

      await tester.tap(moreIcon(row));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(app.queue, isEmpty);
      expect(find.text('Play'), findsNWidgets(2));
      expect(find.text('Copy Title'), findsOneWidget);
      await tester.tap(find.text('Play').last);
      await tester.pumpAndSettle();
      expect([for (final t in app.queue) t.key], [track.key]);
      app.clearQueue();
    });

    testWidgets('right-click still opens the row menu', (tester) async {
      final track = _sourceTrack('alpha');
      final app = await pumpOverlaySongs(tester, [track]);
      await tester.tap(find.text(track.title), buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(app.queue, isEmpty);
      expect(app.playing, isFalse);
      expect(find.text('Play'), findsNWidgets(2));
      expect(find.text('Copy Title'), findsOneWidget);
      closeMenu();
      await tester.pumpAndSettle();
    });

    testWidgets('heart click still toggles like without opening a menu', (
      tester,
    ) async {
      final track = _sourceTrack('alpha');
      final app = await pumpOverlaySongs(tester, [track]);
      final row = rowFinder(track);
      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);
      await pointer.moveTo(tester.getCenter(find.text(track.title)));
      await tester.pumpAndSettle();
      final heart = find.descendant(
        of: row,
        matching: find.byWidgetPredicate(
          (w) => w is Ico && (w.name == 'heart' || w.name == 'heart-filled'),
        ),
      );
      expect(heart, findsOneWidget);
      await tester.tap(heart);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(app.liked.contains(track.key), isTrue);
      expect(app.queue, isEmpty);
      expect(app.playing, isFalse);
      expect(find.text('Copy Title'), findsNothing);
      expect(menuOwner.value, isNull);
    });
  });

  group('song selection and bulk actions', () {
    Finder rowFinder(Track t, int n) =>
        find.byKey(ValueKey('song-row-$n-${t.key}'));
    Finder rowTitle(Track t, int n) => find.descendant(
      of: rowFinder(t, n),
      matching: find.byWidgetPredicate((w) => w is Text && w.data == t.title),
    );
    Finder checkIcons() =>
        find.byWidgetPredicate((w) => w is Ico && w.name == 'check');
    String label(String Function(AppLocalizations l) pick) =>
        pick(lookupAppLocalizations(const Locale('en')));

    Future<void> tapTitle(
      WidgetTester tester,
      Track t,
      int n, {
      LogicalKeyboardKey? modifier,
      LogicalKeyboardKey? shift,
    }) async {
      if (modifier != null) await tester.sendKeyDownEvent(modifier);
      if (shift != null) await tester.sendKeyDownEvent(shift);
      await tester.tapAt(tester.getCenter(rowTitle(t, n)));
      if (shift != null) await tester.sendKeyUpEvent(shift);
      if (modifier != null) await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
    }

    final toggleKey = Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;

    testWidgets(
      'ctrl/meta selection includes unavailable; shift extends; plain plays',
      (tester) async {
        final app = _LibraryApp();
        addTearDown(app.dispose);
        app.clearQueue();
        final alpha = _sourceTrack('alpha');
        final bad = _sourceTrack('bad', unavailable: true);
        final gamma = _sourceTrack('gamma');
        final delta = _sourceTrack('delta');
        app.library.tracks = [alpha, bad, gamma, delta];
        await pumpSongs(tester, app);

        // Ctrl/meta builds selection without playing.
        await tapTitle(tester, alpha, 1, modifier: toggleKey);
        expect(checkIcons(), findsOneWidget);
        expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);

        await tapTitle(tester, bad, 2, modifier: toggleKey);
        expect(checkIcons(), findsNWidgets(2));
        expect(find.text(label((l) => l.selectedCount(2))), findsOneWidget);

        await tapTitle(tester, bad, 2, modifier: toggleKey);
        expect(checkIcons(), findsOneWidget);
        expect(app.queue, isEmpty);

        // Shift extends from the selection anchor and includes unavailable.
        await tapTitle(
          tester,
          delta,
          4,
          shift: LogicalKeyboardKey.shiftLeft,
        );
        expect(checkIcons(), findsNWidgets(3));
        expect(find.text(label((l) => l.selectedCount(3))), findsOneWidget);

        await tapTitle(
          tester,
          gamma,
          3,
          shift: LogicalKeyboardKey.shiftLeft,
        );
        expect(checkIcons(), findsNWidgets(2));

        await tapTitle(tester, delta, 4, modifier: toggleKey);
        expect(checkIcons(), findsNWidgets(3));
        expect(app.queue, isEmpty);

        // Plain click clears the selection and plays from that row.
        await tapTitle(tester, gamma, 3);
        expect(checkIcons(), findsNothing);
        expect(find.text(label((l) => l.selectedCount(4))), findsNothing);
        expect([for (final t in app.queue) t.key], [
          'test:alpha',
          'test:gamma',
          'test:delta',
        ]);
        expect(app.index, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('duplicate keys are selected and played distinctly', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      final dup1 = Track.of(
        m.Track(id: 'dup', name: 'Dup', source: 'test', duration: 180000),
      );
      final dup2 = Track.of(
        m.Track(id: 'dup', name: 'Dup', source: 'test', duration: 180000),
      );
      app.library.tracks = [dup1, dup2, _sourceTrack('other')];
      await pumpSongs(tester, app);

      await tapTitle(tester, dup1, 1, modifier: toggleKey);
      await tapTitle(tester, dup2, 2, modifier: toggleKey);
      expect(app.queue, isEmpty);
      expect(checkIcons(), findsNWidgets(2));
      expect(find.text(label((l) => l.selectedCount(2))), findsOneWidget);

      final play = tester.widget<PlayPill>(find.byType(PlayPill));
      expect(play.label, label((l) => l.actionPlaySelected));
      play.onTap!();
      await tester.pumpAndSettle();
      expect(app.queue, hasLength(2));
      expect([for (final t in app.queue) t.key], ['test:dup', 'test:dup']);
      expect(app.queue[0], isNot(same(app.queue[1])));
      expect(checkIcons(), findsNothing);
      expect(find.text(label((l) => l.actionPlaySelected)), findsNothing);
    });

    testWidgets('single click plays; second click on playing row pauses', (
      tester,
    ) async {
      final prevFactory = AppState.engineFactory;
      AppState.engineFactory = _FakeEngine.new;
      addTearDown(() => AppState.engineFactory = prevFactory);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      final alpha = _sourceTrack('alpha');
      final beta = _sourceTrack('beta');
      final gamma = _sourceTrack('gamma');
      app.library.tracks = [alpha, beta, gamma];
      await pumpSongs(tester, app);

      // Shift with empty selection acts as a plain click: plays, no selection.
      await tapTitle(tester, alpha, 1, shift: LogicalKeyboardKey.shiftLeft);
      expect([for (final t in app.queue) t.key], [
        'test:alpha',
        'test:beta',
        'test:gamma',
      ]);
      expect(app.index, 0);
      expect(app.playing, isTrue);
      expect(checkIcons(), findsNothing);

      // Clicking the playing row toggles pause instead of restarting it.
      await tapTitle(tester, alpha, 1);
      expect(app.playing, isFalse);
      expect(app.index, 0);
      expect([for (final t in app.queue) t.key], [
        'test:alpha',
        'test:beta',
        'test:gamma',
      ]);
      expect(checkIcons(), findsNothing);

      // Ctrl selects without playing; a plain click clears and plays.
      await tapTitle(tester, beta, 2, modifier: toggleKey);
      expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);
      expect(app.index, 0);
      expect(app.playing, isFalse);

      await tapTitle(tester, gamma, 3);
      expect(app.index, 2);
      expect(app.playing, isTrue);
      expect(find.text(label((l) => l.selectedCount(1))), findsNothing);
      expect(checkIcons(), findsNothing);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets(
      'bulk play uses visible order and add-to-queue keeps selection',
      (tester) async {
        final app = _LibraryApp();
        addTearDown(app.dispose);
        app.clearQueue();
        final alpha = _sourceTrack('alpha');
        final bad = _sourceTrack('bad', unavailable: true);
        final gamma = _sourceTrack('gamma');
        final delta = _sourceTrack('delta');
        app.library.tracks = [alpha, bad, gamma, delta];
        await pumpSongs(tester, app);

        await tapTitle(tester, alpha, 1, modifier: toggleKey);
        await tapTitle(tester, bad, 2, modifier: toggleKey);
        await tapTitle(tester, gamma, 3, modifier: toggleKey);
        await tapTitle(tester, delta, 4, modifier: toggleKey);
        expect(find.text(label((l) => l.selectedCount(4))), findsOneWidget);

        tester.widget<PlayPill>(find.byType(PlayPill)).onTap!();
        await tester.pumpAndSettle();
        expect(
          [for (final t in app.queue) t.key],
          ['test:alpha', 'test:gamma', 'test:delta'],
        );
        expect(app.index, 0);
        expect(find.text(label((l) => l.selectedCount(4))), findsNothing);
        app.clearQueue();

        await tapTitle(tester, gamma, 3, modifier: toggleKey);
        await tapTitle(tester, delta, 4, modifier: toggleKey);
        final addQueue = tester.widget<SoftPill>(
          find.byWidgetPredicate(
            (w) => w is SoftPill && w.label == label((l) => l.menuAddToQueue),
          ),
        );
        addQueue.onTap!();
        await tester.pump();
        expect(
          [for (final t in app.queue) t.key],
          ['test:gamma', 'test:delta'],
        );
        expect(find.text(label((l) => l.selectedCount(2))), findsOneWidget);
        expect(toast.value, label((l) => l.menuAddedToQueue));
        await tester.pump(const Duration(seconds: 2));

        tester
            .widget<SoftPill>(
              find.byWidgetPredicate(
                (w) => w is SoftPill && w.label == label((l) => l.actionClear),
              ),
            )
            .onTap!();
        await tester.pumpAndSettle();
        expect(find.text(label((l) => l.selectedCount(2))), findsNothing);

        await tapTitle(tester, bad, 2, modifier: toggleKey);
        expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);
        final play = tester.widget<PlayPill>(find.byType(PlayPill));
        final add = tester.widget<SoftPill>(
          find.byWidgetPredicate(
            (w) => w is SoftPill && w.label == label((l) => l.menuAddToQueue),
          ),
        );
        expect(play.enabled, isFalse);
        expect(add.enabled, isFalse);
        play.onTap!();
        add.onTap!();
        await tester.pump();
        expect(
          [for (final t in app.queue) t.key],
          ['test:gamma', 'test:delta'],
        );
      },
    );

    testWidgets(
      'selection clears on filter and sort changes, survives updates',
      (tester) async {
        final app = _LibraryApp();
        addTearDown(app.dispose);
        final alpha = _sourceTrack('alpha');
        final beta = _sourceTrack('beta');
        app.library.tracks = [alpha, beta];
        await pumpSongs(tester, app);

        await tapTitle(tester, alpha, 1, modifier: toggleKey);
        expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);
        app.update(() {});
        await tester.pump();
        expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);

        await tester.enterText(find.byType(EditableText), 'b');
        await tester.pumpAndSettle();
        expect(checkIcons(), findsNothing);
        expect(find.text(label((l) => l.selectedCount(1))), findsNothing);
        expect(find.text(beta.title), findsOneWidget);

        await tester.enterText(find.byType(EditableText), '');
        await tester.pumpAndSettle();
        await tapTitle(tester, alpha, 1, modifier: toggleKey);
        expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);
        app.selectSongSort(LibrarySongSort.title);
        await tester.pumpAndSettle();
        expect(checkIcons(), findsNothing);
        expect(find.text(label((l) => l.selectedCount(1))), findsNothing);
        expect(tester.takeException(), isNull);
        app.selectSongSort(LibrarySongSort.added);
      },
    );

    testWidgets('heart and link clicks do not select or play the row', (
      tester,
    ) async {
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      app.sources.add(_LinkSource());
      final track = Track.of(
        m.Track(
          id: 'linked',
          name: 'Linked Song',
          source: 'test',
          artists: const [m.Artist(id: 'a1', name: 'Artist One')],
          album: const m.Album(id: 'al1', name: 'Album One'),
          duration: 180000,
        ),
      );
      app.library.tracks = [track];
      await pumpSongs(tester, app);
      final trackBefore = app.track.key;

      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      addTearDown(pointer.removePointer);
      await pointer.moveTo(tester.getCenter(rowTitle(track, 1)));
      await tester.pumpAndSettle();
      final heart = find.descendant(
        of: rowFinder(track, 1),
        matching: find.byWidgetPredicate(
          (w) => w is Ico && (w.name == 'heart' || w.name == 'heart-filled'),
        ),
      );
      expect(heart, findsOneWidget);
      await tester.tap(heart);
      await tester.pumpAndSettle();
      expect(app.liked.contains(track.key), isTrue);
      expect(app.queue, isEmpty);
      expect(app.track.key, trackBefore);
      expect(app.playing, isFalse);
      expect(checkIcons(), findsNothing);
      expect(find.text(label((l) => l.selectedCount(1))), findsNothing);

      await tester.tap(find.text('Artist One'));
      await tester.pumpAndSettle();
      expect(app.path, '/artist/@test/a1');
      expect(app.queue, isEmpty);
      expect(app.track.key, trackBefore);
      expect(app.playing, isFalse);
      expect(checkIcons(), findsNothing);
      expect(find.text(label((l) => l.selectedCount(1))), findsNothing);
    });
  });
  group('songs keyboard navigation', () {
    Finder rowFinder(Track t, int n) =>
        find.byKey(ValueKey('song-row-$n-${t.key}'));
    Finder rowTitle(Track t, int n) => find.descendant(
      of: rowFinder(t, n),
      matching: find.byWidgetPredicate((w) => w is Text && w.data == t.title),
    );
    String label(String Function(AppLocalizations l) pick) =>
        pick(lookupAppLocalizations(const Locale('en')));

    bool hasCursorOutline(WidgetTester tester, Track t, int n) {
      final boxes = find.descendant(
        of: rowFinder(t, n),
        matching: find.byType(AnimatedContainer),
      );
      for (final e in boxes.evaluate()) {
        final d = (e.widget as AnimatedContainer).decoration;
        if (d is ShapeDecoration && d.shape is OutlinedBorder) {
          final side = (d.shape as OutlinedBorder).side;
          if (side.width == 1 && side.color == accent) return true;
        }
      }
      return false;
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'arrow keys, PageUp/Down, Home and End move and scroll cursor',
      (tester) async {
        final app = _LibraryApp();
        addTearDown(app.dispose);
        final tracks = [
          for (var i = 0; i < 40; i++) _sourceTrack('t$i', title: 'Track $i'),
        ];
        app.library.tracks = tracks;
        await pumpSongs(tester, app);

        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(hasCursorOutline(tester, tracks[0], 1), isTrue);
        var controller = tester
            .widget<ListView>(find.byType(ListView))
            .controller!;
        expect(controller.offset, 0.0);

        await press(tester, LogicalKeyboardKey.end);
        expect(hasCursorOutline(tester, tracks[39], 40), isTrue);
        controller = tester.widget<ListView>(find.byType(ListView)).controller!;
        expect(controller.offset, greaterThan(0));
        final listRect = tester.getRect(find.byType(ListView));
        final lastRect = tester.getRect(rowFinder(tracks[39], 40));
        expect(lastRect.bottom, lessThanOrEqualTo(listRect.bottom + 1));

        await press(tester, LogicalKeyboardKey.home);
        expect(hasCursorOutline(tester, tracks[0], 1), isTrue);
        controller = tester.widget<ListView>(find.byType(ListView)).controller!;
        final homeListTop = tester.getRect(find.byType(ListView)).top;
        final homeRowRect = tester.getRect(rowFinder(tracks[0], 1));
        expect(homeRowRect.top - homeListTop, closeTo(8, 0.5));

        final listHeight = tester.getSize(find.byType(ListView)).height;
        final pageRows = (listHeight / 52).floor();
        await press(tester, LogicalKeyboardKey.pageDown);
        expect(
          hasCursorOutline(tester, tracks[pageRows], pageRows + 1),
          isTrue,
        );
        await press(tester, LogicalKeyboardKey.pageUp);
        expect(hasCursorOutline(tester, tracks[0], 1), isTrue);

        // Clamping at both ends.
        await press(tester, LogicalKeyboardKey.arrowUp);
        expect(hasCursorOutline(tester, tracks[0], 1), isTrue);
        await press(tester, LogicalKeyboardKey.end);
        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(hasCursorOutline(tester, tracks[39], 40), isTrue);

        // Cursor outline is only shown while the list has focus.
        await tester.tap(find.byType(EditableText));
        await tester.pumpAndSettle();
        expect(hasCursorOutline(tester, tracks[39], 40), isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('Enter plays the cursor track and ignores unavailable rows', (
      tester,
    ) async {
      final prevFactory = AppState.engineFactory;
      AppState.engineFactory = _FakeEngine.new;
      addTearDown(() => AppState.engineFactory = prevFactory);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      app.clearQueue();
      final alpha = _sourceTrack('alpha');
      final bad = _sourceTrack('bad', unavailable: true);
      final gamma = _sourceTrack('gamma');
      app.library.tracks = [alpha, bad, gamma];
      await pumpSongs(tester, app);

      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.enter);
      expect([for (final t in app.queue) t.key], ['test:alpha', 'test:gamma']);
      expect(app.index, 0);
      expect(app.playing, isTrue);

      app.clearQueue();
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(hasCursorOutline(tester, bad, 2), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect(app.queue, isEmpty);
      expect(app.playing, isFalse);

      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(hasCursorOutline(tester, gamma, 3), isTrue);
      await press(tester, LogicalKeyboardKey.enter);
      expect([for (final t in app.queue) t.key], ['test:alpha', 'test:gamma']);
      expect(app.index, 1);
      expect(app.playing, isTrue);

      // Enter on the current track toggles playback.
      await press(tester, LogicalKeyboardKey.enter);
      expect(app.playing, isFalse);
      await press(tester, LogicalKeyboardKey.enter);
      expect(app.playing, isTrue);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('full Esc transition sequence and fall-through', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final app = _LibraryApp();
      addTearDown(app.dispose);
      final alpha = _sourceTrack('alpha');
      final beta = _sourceTrack('beta');
      app.library.tracks = [alpha, beta];
      var fellThrough = false;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF0B0B0D),
          locale: const Locale('en'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          builder: (context, _) {
            syncGlobalL10n(context);
            return AppScope(
              state: app,
              child: Focus(
                canRequestFocus: false,
                onKeyEvent: (_, e) {
                  if (e is KeyDownEvent &&
                      e.logicalKey == LogicalKeyboardKey.escape) {
                    fellThrough = true;
                  }
                  return KeyEventResult.ignored;
                },
                child: const LibraryPage(tab: 'songs'),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(EditableText), 'alpha');
      await tester.pumpAndSettle();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'alpha',
      );
      expect(find.text(beta.title), findsNothing);

      // 1. Esc clears text and keeps focus in the filter field.
      await press(tester, LogicalKeyboardKey.escape);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      expect(find.text(beta.title), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );

      // 2. Esc with an empty field focuses the list.
      await press(tester, LogicalKeyboardKey.escape);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isFalse,
      );
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(hasCursorOutline(tester, alpha, 1), isTrue);

      // 3. Ctrl-select a row, then Esc clears selection but keeps cursor/focus.
      final toggleKey = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(toggleKey);
      await tester.tapAt(tester.getCenter(rowTitle(alpha, 1)));
      await tester.sendKeyUpEvent(toggleKey);
      await tester.pumpAndSettle();
      expect(find.text(label((l) => l.selectedCount(1))), findsOneWidget);
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.text(label((l) => l.selectedCount(1))), findsNothing);
      expect(hasCursorOutline(tester, alpha, 1), isTrue);
      expect(fellThrough, isFalse);

      // 4. Esc with empty query and no selection falls through.
      await press(tester, LogicalKeyboardKey.escape);
      expect(fellThrough, isTrue);
    });

    testWidgets(
      'ShortcutHandler keeps Space play/pause and lets arrows reach page',
      (tester) async {
        final app = _LibraryApp();
        final handler = ShortcutHandler(app)..attach();
        addTearDown(() {
          handler.detach();
          app.dispose();
        });
        app.clearQueue();
        final alpha = _sourceTrack('alpha');
        final beta = _sourceTrack('beta');
        app.library.tracks = [alpha, beta];
        await pumpSongs(tester, app);

        expect(app.playing, isFalse);
        await press(tester, LogicalKeyboardKey.space);
        expect(app.playing, isTrue);
        await press(tester, LogicalKeyboardKey.space);
        expect(app.playing, isFalse);

        await press(tester, LogicalKeyboardKey.arrowDown);
        expect(hasCursorOutline(tester, alpha, 1), isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });
  group('songs loading skeleton', () {
    testWidgets('SongsSkeleton row count follows the pinned formula', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<int> rowsFor(double height, {bool reduced = true}) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 900,
                  height: height,
                  child: const SongsSkeleton(),
                ),
              ),
            ),
          ),
        );
        if (reduced) {
          await tester.pumpAndSettle();
        } else {
          await tester.pump();
        }
        return find
            .byWidgetPredicate((w) => w is SizedBox && w.height == 52)
            .evaluate()
            .length;
      }

      const h = 500.0;
      final expected = ((h - 40 - 28) / 52).floor().clamp(1, 60);
      expect(expected, 8);
      expect(await rowsFor(h), expected);
      expect(await rowsFor(100, reduced: false), 1);
      expect(await rowsFor(5000), 60);
    });

    testWidgets(
      'songs page shows skeleton while loading and hides once tracks land',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final app = _LibraryApp();
        addTearDown(app.dispose);
        app.library.loading.add('tracks');
        await tester.pumpWidget(
          appFor(
            app,
            locale: const Locale('en'),
            child: const LibraryPage(tab: 'songs'),
          ),
        );
        await tester.pump();

        expect(find.byType(SongsSkeleton), findsOneWidget);
        expect(tester.widget<PlayPill>(find.byType(PlayPill)).enabled, isFalse);
        expect(tester.widget<SoftPill>(find.byType(SoftPill)).enabled, isFalse);
        expect(find.text('Loading…'), findsOneWidget);
        expect(find.text('Artist A-Z'), findsOneWidget);
        final listHeight = tester.getSize(find.byType(SongsSkeleton)).height;
        final expected = ((listHeight - 40 - 28) / 52).floor().clamp(1, 60);
        expect(
          find.byWidgetPredicate((w) => w is SizedBox && w.height == 52),
          findsNWidgets(expected),
        );

        app.update(() => app.library.tracks = [_sourceTrack('alpha')]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(SongsSkeleton), findsNothing);
        expect(find.text('Song alpha'), findsOneWidget);
      },
    );

    testWidgets('reduced motion renders static skeleton and settles', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(width: 900, height: 500, child: SongsSkeleton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SongsSkeleton), findsOneWidget);
    });
  });
  testWidgets('scrolling the songs list freezes and resumes playing bars', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prevFactory = AppState.engineFactory;
    AppState.engineFactory = _FakeEngine.new;
    addTearDown(() {
      AppState.engineFactory = prevFactory;
      windowActive.value = true;
    });
    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.clearQueue();
    app.sources.add(_StreamSource());
    final tracks = [
      for (var i = 0; i < 30; i++) _sourceTrack('s$i', title: 'Track $i'),
    ];
    app.library.tracks = tracks;
    app.playList(tracks, from: 'library');
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF0B0B0D),
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, _) {
          syncGlobalL10n(context);
          return AppScope(
            state: app,
            child: const LibraryPage(tab: 'songs'),
          );
        },
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    final clock = FrameClock.instance;
    expect(clock.listeners, 1);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 16));
    expect(clock.listeners, 0);

    await gesture.up();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(clock.listeners, 1);

    await tester.pumpWidget(const SizedBox());
    expect(clock.listeners, 0);
  });
}
