import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/menus.dart';
import 'package:yesplaymusic/music/local/local_source.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/pages/track_properties.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

class _PropsApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary();
}

class _PropsSource extends Source {
  @override
  final info = const m.SourceInfo(id: 'demo', name: 'Demo');

  @override
  final Set<String> ops = const {};
}

Future<void> _openProps(WidgetTester tester, AppState app, Track track) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    appFor(
      app,
      locale: const Locale('en'),
      child: Builder(
        builder: (ctx) => Tap(
          onTap: () => showTrackProperties(ctx, track),
          builder: (_, _, _) => const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(prepareEnv);

  test('formatBytes uses pinned 1024-based formatting', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1024), '1.0 KB');
    expect(formatBytes(1536000), '1.5 MB');
    expect(formatBytes(5 << 20), '5.0 MB');
    expect(formatBytes(3 << 29), '1.5 GB');
  });

  testWidgets('local track shows file rows, metadata, and no link row', (
    tester,
  ) async {
    final app = _PropsApp();
    addTearDown(app.dispose);
    final local = LocalSource(folders: ['/music'], cacheDir: '/tmp/props');
    final entry = LocalEntry(
      path: '/music/album/song.flac',
      title: 'Local Song',
      artists: const ['Local Artist'],
      album: 'Local Album',
      albumArtist: 'Album Artist Name',
      year: 2020,
      disc: 2,
      number: 3,
      durationMs: 200000,
      cover: '',
      modified: DateTime(2024, 1, 1),
      size: 1536000,
    );
    local.hydrate([entry]);
    app.local = local;
    app.sources.add(local);
    final track = Track.of(local.track(entry));

    await _openProps(tester, app, track);
    expect(find.text('Properties'), findsOneWidget);
    expect(find.text('Title'), findsOneWidget);
    expect(find.text('Local Song'), findsOneWidget);
    expect(find.text('Artist'), findsOneWidget);
    expect(find.text('Local Album'), findsOneWidget);
    expect(find.text('Duration'), findsOneWidget);
    expect(track.dur, '3:20');
    expect(find.text(track.dur), findsOneWidget);
    expect(find.text('Year'), findsOneWidget);
    expect(find.text('2020'), findsOneWidget);
    expect(find.text('Track'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('Disc'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Source'), findsOneWidget);
    expect(find.text('Local Music'), findsOneWidget);
    expect(find.text('Album Artist'), findsOneWidget);
    expect(find.text('Album Artist Name'), findsOneWidget);
    expect(find.text('File Type'), findsOneWidget);
    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('File Size'), findsOneWidget);
    expect(find.text('1.5 MB'), findsOneWidget);
    expect(find.text('File Path'), findsOneWidget);
    expect(find.text('/music/album/song.flac'), findsOneWidget);
    expect(find.text('Link'), findsNothing);
    final editable = tester.widget<EditableText>(find.byType(EditableText));
    expect(editable.controller.text, '/music/album/song.flac');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Properties'), findsNothing);
  });

  testWidgets('plugin track shows link and explicit rows and omits empties', (
    tester,
  ) async {
    final app = _PropsApp();
    addTearDown(app.dispose);
    app.sources.add(_PropsSource());
    final track = Track.of(
      m.Track(
        id: 't1',
        name: 'Web Song',
        source: 'demo',
        url: 'https://example.com/song/1',
        artists: const [m.Artist(id: 'a1', name: 'Artist One')],
        album: const m.Album(id: 'al1', name: 'Album One'),
        duration: 180000,
        contentRating: m.ContentRating.explicit,
      ),
    );

    await _openProps(tester, app, track);
    expect(find.text('Properties'), findsOneWidget);
    expect(find.text('Web Song'), findsOneWidget);
    expect(find.text('Artist One'), findsOneWidget);
    expect(find.text('Album One'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);
    expect(find.text('Demo'), findsOneWidget);
    expect(find.text('Link'), findsOneWidget);
    expect(find.text('https://example.com/song/1'), findsOneWidget);
    expect(find.text('Content Rating'), findsOneWidget);
    expect(find.text('Explicit content'), findsOneWidget);
    for (final absent in [
      'Year',
      'Track',
      'Disc',
      'Album Artist',
      'File Type',
      'File Size',
      'File Path',
    ]) {
      expect(find.text(absent), findsNothing, reason: absent);
    }
    final editable = tester.widget<EditableText>(find.byType(EditableText));
    expect(editable.controller.text, 'https://example.com/song/1');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Properties'), findsNothing);
  });

  testWidgets('track menu includes the properties item in the copy group', (
    tester,
  ) async {
    final app = _PropsApp();
    addTearDown(app.dispose);
    app.sources.add(_PropsSource());
    final track = Track.of(
      m.Track(id: 't1', name: 'Web Song', source: 'demo', duration: 180000),
    );
    late MenuSpec spec;
    await tester.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: Builder(
          builder: (ctx) {
            spec = trackMenu(ctx, track);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final item = [
      for (final g in spec.groups)
        for (final i in g)
          if (i.id == 'properties') i,
    ];
    expect(item, hasLength(1));
    expect(item.single.label, 'Properties');
    final copyGroup = spec.groups.firstWhere(
      (g) => g.any((i) => i.id == 'copyTitle'),
    );
    expect(copyGroup.any((i) => i.id == 'properties'), isTrue);
  });
}
