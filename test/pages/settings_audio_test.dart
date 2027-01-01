import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/menus.dart';
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/system_volume.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 80));
  }
}

Future<ProcessResult> _okRunner(String exe, List<String> args) async =>
    ProcessResult(0, 0, 'sink0\n', '');

Future<ProcessResult> _failRunner(String exe, List<String> args) async =>
    ProcessResult(1, 1, '', 'no server');

void main() {
  setUpAll(prepareEnv);

  testWidgets('Audio settings rows follow the Linux pactl probe', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));

    final app = AppState();
    addTearDown(app.dispose);
    app.systemVolumeController = SystemVolume(run: _failRunner);
    await t.pumpWidget(
      appFor(app, child: const SettingsPage(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.text(l.settingsAudio), findsOneWidget);
    expect(find.text(l.settingsOutputDevice), findsOneWidget);
    expect(find.text(l.settingsSystemVolume), findsNothing);
  });

  testWidgets('Linux pactl probe success shows the system volume toggle', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));

    final app = AppState();
    addTearDown(app.dispose);
    app.systemVolumeController = SystemVolume(run: _okRunner);
    await app.probeSystemVolume();
    expect(app.systemVolumeAvailable, isTrue);
    await t.pumpWidget(
      appFor(app, child: const SettingsPage(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.text(l.settingsSystemVolume), findsOneWidget);
    expect(find.text(l.settingsSystemVolumeHint), findsOneWidget);
  });

  testWidgets('player more menu includes playback speed choices', (t) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final l = lookupAppLocalizations(const Locale('en'));
    final app = AppState();
    addTearDown(app.dispose);
    late BuildContext ctx;
    await t.pumpWidget(
      appFor(
        app,
        locale: const Locale('en'),
        child: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox();
          },
        ),
      ),
    );
    final spec = npMoreMenu(ctx);
    final labels = [
      for (final group in spec.groups)
        for (final item in group) item.label,
    ];
    expect(labels, contains(l.playbackSpeed));
    final speedItem = [
      for (final group in spec.groups)
        for (final item in group)
          if (item.label == l.playbackSpeed) item,
    ].single;
    expect(speedItem.subGroups!.single.map((i) => i.label), [
      '0.5×',
      '0.75×',
      '1×',
      '1.25×',
      '1.5×',
      '2×',
    ]);
  });
}
