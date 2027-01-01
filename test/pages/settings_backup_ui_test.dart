import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/pages/settings.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show appFor, prepareEnv;

Future<void> _frames(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  setUpAll(prepareEnv);

  testWidgets('General settings exposes the Backup section and buttons', (
    t,
  ) async {
    t.view.physicalSize = const Size(1440, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final app = AppState();
    addTearDown(app.dispose);
    await t.pumpWidget(
      appFor(app, child: const SettingsPage(), locale: const Locale('en')),
    );
    await _frames(t);
    final l = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l.settingsBackup), findsOneWidget);
    expect(find.text(l.settingsBackupHint), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-export')), findsOneWidget);
    expect(find.byKey(const ValueKey('backup-restore')), findsOneWidget);
    expect(find.text(l.backupExport), findsOneWidget);
    expect(find.text(l.backupRestore), findsOneWidget);
  });
}
