// 音乐库计数格式化：按当前语言分组（en 用逗号、de 用点），
// Library 头部与 Coverflow 的计数都走同一个 formatCount。
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/pages/coverflow.dart';
import 'package:yesplaymusic/pages/library.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';

import 'pages_smoke_test.dart' show prepareEnv;

/// 和 pages_smoke_test 的 appFor 一致，但可以指定语言。
Widget _appFor(AppState state, Locale locale, {required Widget child}) =>
    WidgetsApp(
      color: const Color(0xFF0B0B0D),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [AppLocalizations.delegate],
      builder: (context, _) {
        syncGlobalL10n(context);
        return ListenableBuilder(
          listenable: state,
          builder: (context, _) {
            state.applyTheme();
            return AppScope(
              state: state,
              child: DefaultTextStyle(
                style: ts(14),
                child: Overlay(
                  initialEntries: [OverlayEntry(builder: (_) => child)],
                ),
              ),
            );
          },
        );
      },
    );

class _LibraryApp extends AppState {
  @override
  final SourceLibrary library = SourceLibrary()
    ..tracks = List.filled(
      1200,
      Track(title: 'Song', artist: '', cover: '', seconds: 180),
    );
}

void main() {
  setUpAll(prepareEnv);

  const pages = {
    'Library': LibraryPage(tab: 'albums'),
    'Coverflow': CoverflowPage(),
  };
  for (final page in pages.entries) {
    for (final (language, count) in [('en', '1,200'), ('de', '1.200')]) {
      testWidgets('${page.key} formats counts in $language', (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final app = _LibraryApp();
        addTearDown(app.dispose);

        await tester.pumpWidget(
          _appFor(app, Locale(language), child: page.value),
        );
        await tester.pumpAndSettle();

        expect(find.text(count), findsOneWidget);
      });
    }
  }
}
