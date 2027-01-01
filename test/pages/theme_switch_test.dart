import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';
import 'package:yesplaymusic/ui/tap.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

File _prefsFile() => File(p.join(AppState.supportDir(), 'prefs.json'));

void _cleanPrefs() {
  final f = _prefsFile();
  if (!f.existsSync()) return;
  try {
    final j = jsonDecode(f.readAsStringSync());
    if (j is Map) {
      j.remove('theme');
      j.remove('swatch');
      f.writeAsStringSync(jsonEncode(j));
    }
  } catch (_) {
    try {
      f.deleteSync();
    } catch (_) {}
  }
}

void _resetGlobals() {
  P = Palette.darkPalette;
  accent = const Color(0xFFD6B0FA);
  accentOnDark = accent;
}

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary()
    ..tracks = [Track(title: 'Sage Song', artist: 'Artist', cover: '', seconds: 180)]
    ..albums = [
      const Album(
        id: 'a1',
        title: 'Sage Album',
        artist: 'Artist',
        year: 2024,
        cover: '',
        spine: 24,
      ),
    ]
    ..playlists = [const m.Playlist(id: 'p1', name: 'Sage List')];
}

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(prepareEnv);
  setUp(() {
    _cleanPrefs();
    _resetGlobals();
  });
  tearDown(() {
    _cleanPrefs();
    _resetGlobals();
  });

  test('default palette snapshot and missing/invalid theme fallback', () {
    const dark = Palette.darkPalette;
    expect(dark.dark, isTrue);
    expect(dark.ground, const Color(0xFF0B0B0D));
    expect(dark.surface, const Color(0xFF18181B));
    expect(dark.raised, const Color(0xFF242428));
    expect(dark.hover, const Color(0xFF303036));
    expect(dark.line, const Color(0x0FFFFFFF));
    expect(dark.ink, const Color(0xFFF7F7F8));
    expect(dark.muted, const Color(0xFFA1A1AA));
    expect(dark.faint, const Color(0xFF85858F));
    expect(dark.thumb, const Color(0xFFF7F7F8));
    expect(dark.floating, const Color(0xFF18181B));
    expect(dark.tip, const Color(0xFF2E2E33));
    expect(Palette.lightPalette.dark, isFalse);
    expect(Palette.lightPalette.ground, const Color(0xFFFFFFFF));

    final app = AppState();
    addTearDown(app.dispose);
    expect(app.theme, AppTheme.defaultTheme);
    app.applyTheme();
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(accent, swatchesDark[app.swatch]);
    expect(accentOnDark, accent);

    _prefsFile()
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'theme': 'unknown'}));
    final invalid = AppState();
    addTearDown(invalid.dispose);
    expect(invalid.theme, AppTheme.defaultTheme);
  });

  test('setTheme persists sageCream, applyTheme tokens, and restores swatch', () {
    final app = AppState();
    addTearDown(app.dispose);
    app.setSwatch(2); // mint
    app.setTheme(AppTheme.sageCream);
    final prefs = jsonDecode(_prefsFile().readAsStringSync()) as Map;
    expect(prefs['theme'], 'sageCream');
    expect(prefs['swatch'], 'mint');

    app.applyTheme();
    expect(identical(P, Palette.sageCream), isTrue);
    expect(accent, sageAccent);
    expect(accentOnDark, sageAccentOnDark);
    expect(P.dark, isFalse);

    app.setTheme(AppTheme.defaultTheme);
    expect((jsonDecode(_prefsFile().readAsStringSync()) as Map)['theme'], 'default');
    expect((jsonDecode(_prefsFile().readAsStringSync()) as Map)['swatch'], 'mint');
    app.applyTheme();
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(accent, swatchesDark[2]);
    expect(accentOnDark, accent);
  });

  test('Wimbledon palette snapshot and theme key', () {
    const p = Palette.wimbledon;
    expect(p.dark, isTrue);
    expect(p.ground, const Color(0xFF0E3626));
    expect(p.surface, const Color(0xFF123E2C));
    expect(p.raised, const Color(0xFF174731));
    expect(p.hover, const Color(0xFF1C5138));
    expect(p.line, const Color(0x0FF5EFE0));
    expect(p.ink, const Color(0xFFF5EFE0));
    expect(p.muted, const Color(0xFFB7C3AD));
    expect(p.faint, const Color(0xFFA8BFA9));
    expect(p.thumb, const Color(0xFFF5EFE0));
    expect(p.floating, const Color(0xFF1E5540));
    expect(p.tip, const Color(0xFF0A2A1D));
    expect(AppTheme.wimbledon.key, 'wimbledon');
    expect(AppTheme.fromKey('wimbledon'), AppTheme.wimbledon);
  });

  test('setTheme persists wimbledon, restart restores it, invalid falls back', () {
    final app = AppState();
    app.setTheme(AppTheme.wimbledon);
    final prefs = jsonDecode(_prefsFile().readAsStringSync()) as Map;
    expect(prefs['theme'], 'wimbledon');

    app.applyTheme();
    expect(identical(P, Palette.wimbledon), isTrue);
    expect(accent, wimbledonAccent);
    expect(accentOnDark, wimbledonAccentOnDark);
    expect(P.dark, isTrue);
    expect(app.isDark, isTrue);
    app.dispose();

    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.theme, AppTheme.wimbledon);
    expect(restarted.isDark, isTrue);
    restarted.applyTheme();
    expect(identical(P, Palette.wimbledon), isTrue);
    expect(accent, wimbledonAccent);
    expect(accentOnDark, wimbledonAccentOnDark);

    _prefsFile().writeAsStringSync(jsonEncode({'theme': 'wimbledon-dark'}));
    final invalid = AppState();
    addTearDown(invalid.dispose);
    expect(invalid.theme, AppTheme.defaultTheme);
  });

  test('restart restores sageCream from prefs', () {
    final app = AppState();
    app.setTheme(AppTheme.sageCream);
    app.applyTheme();
    app.dispose();

    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.theme, AppTheme.sageCream);
    expect(restarted.isDark, isFalse);
    restarted.applyTheme();
    expect(identical(P, Palette.sageCream), isTrue);
    expect(accent, sageAccent);
  });

  testWidgets('theme chips switch live, hide accent row under sage, show hint', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final l = lookupAppLocalizations(const Locale('en'));

    await t.pumpWidget(
      appFor(app, child: const SettingsPage(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(find.text(l.settingsAccentColor), findsOneWidget);
    expect(find.text(l.settingsThemeSageCreamHint), findsNothing);

    final sageChip = find.byWidgetPredicate(
      (w) => w is Tap && w.tip == l.themeSageCream,
    );
    expect(sageChip, findsOneWidget);
    await t.tap(sageChip);
    await _frames(t);

    expect(app.theme, AppTheme.sageCream);
    expect(identical(P, Palette.sageCream), isTrue);
    expect(accent, sageAccent);
    expect(accentOnDark, sageAccentOnDark);
    expect(find.text(l.settingsAccentColor), findsNothing);
    expect(find.text(l.settingsThemeSageCreamHint), findsOneWidget);

    final defaultChip = find.byWidgetPredicate(
      (w) => w is Tap && w.tip == l.themeDefault,
    );
    await t.tap(defaultChip);
    await _frames(t);
    expect(app.theme, AppTheme.defaultTheme);
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(find.text(l.settingsAccentColor), findsOneWidget);
    expect(find.text(l.settingsThemeSageCreamHint), findsNothing);
  });

  testWidgets('theme picker renders three chips and hides accent row under Wimbledon', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = AppState();
    addTearDown(app.dispose);
    final l = lookupAppLocalizations(const Locale('en'));

    await t.pumpWidget(
      appFor(app, child: const SettingsPage(), locale: const Locale('en')),
    );
    await _frames(t);

    final chips = find.byWidgetPredicate(
      (w) =>
          w is Tap &&
          (w.tip == l.themeDefault ||
              w.tip == l.themeSageCream ||
              w.tip == l.themeWimbledon),
    );
    expect(chips, findsNWidgets(3));
    expect(find.text(l.settingsAccentColor), findsOneWidget);

    final wimbledonChip = find.byWidgetPredicate(
      (w) => w is Tap && w.tip == l.themeWimbledon,
    );
    await t.tap(wimbledonChip);
    await _frames(t);

    expect(app.theme, AppTheme.wimbledon);
    expect(identical(P, Palette.wimbledon), isTrue);
    expect(accent, wimbledonAccent);
    expect(accentOnDark, wimbledonAccentOnDark);
    expect(app.isDark, isTrue);
    expect(find.text(l.settingsAccentColor), findsNothing);
    expect(find.text(l.settingsThemeSageCreamHint), findsNothing);

    final defaultChip = find.byWidgetPredicate(
      (w) => w is Tap && w.tip == l.themeDefault,
    );
    await t.tap(defaultChip);
    await _frames(t);
    expect(app.theme, AppTheme.defaultTheme);
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(find.text(l.settingsAccentColor), findsOneWidget);
  });

  testWidgets('Sage + Cream renders songs and settings without exceptions', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    final app = _LibraryApp();
    addTearDown(app.dispose);
    app.pluginsLoaded = true;
    app.setTheme(AppTheme.sageCream);
    app.open('/library/songs');

    await t.pumpWidget(
      appFor(app, child: const Shell(), locale: const Locale('en')),
    );
    await _frames(t);
    expect(identical(P, Palette.sageCream), isTrue);
    expect(find.text('Sage Song'), findsOneWidget);
    expect(t.takeException(), isNull);

    app.open('/settings');
    await _frames(t);
    expect(find.text(lookupAppLocalizations(const Locale('en')).settingsTheme),
        findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('teardown resets theme globals and prefs after wimbledon', () {
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(accent, const Color(0xFFD6B0FA));
    expect(accentOnDark, accent);
    final f = _prefsFile();
    if (f.existsSync()) {
      final prefs = jsonDecode(f.readAsStringSync());
      if (prefs is Map) expect(prefs['theme'], isNull);
    }
  });
}
