import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/pages/lyrics_geometry.dart';
import 'package:yesplaymusic/state.dart';

import 'pages_smoke_test.dart' show prepareEnv;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEnv);
  tearDown(clearLyricsGeometryCache);

  LyricsGeometrySpec specFor(
    List<LyricLine> lines, {
    LyricMode mode = LyricMode.both,
    double maxWidth = 760,
    TextScaler textScaler = TextScaler.noScaling,
    Locale? locale,
    double big = 40,
    bool showRomanization = false,
  }) => LyricsGeometrySpec(
    lines: lines,
    mode: mode,
    maxWidth: maxWidth,
    textScaler: textScaler,
    locale: locale,
    big: big,
    showRomanization: showRomanization,
  );

  test(
    'geometry cache hits the same inputs and misses every key dimension',
    () {
      final lines = [
        const LyricLine('first line', '第一行', 0),
        const LyricLine('second line', '第二行', 1000),
      ];
      final base = specFor(lines, locale: const Locale('zh'));
      final cached = lyricsGeometryFor(base);
      expect(
        identical(
          cached,
          lyricsGeometryFor(specFor(lines, locale: const Locale('zh'))),
        ),
        isTrue,
      );

      final missed = [
        specFor([
          const LyricLine('first line', '第一行', 0),
          const LyricLine('second line', '第二行', 1000),
        ], locale: const Locale('zh')),
        specFor(lines, mode: LyricMode.original, locale: const Locale('zh')),
        specFor(lines, maxWidth: 500, locale: const Locale('zh')),
        specFor(
          lines,
          textScaler: const TextScaler.linear(1.4),
          locale: const Locale('zh'),
        ),
        specFor(lines, locale: const Locale('en')),
        specFor(lines, big: 38, locale: const Locale('zh')),
        specFor(lines, locale: const Locale('zh'), showRomanization: true),
      ];
      for (final spec in missed) {
        expect(identical(cached, lyricsGeometryFor(spec)), isFalse);
      }
    },
  );

  test(
    'follow positions derive from browsing positions with one active-row delta',
    () {
      final lines = [
        const LyricLine('short', '', 0),
        const LyricLine(
          'a much longer active line that wraps at the lyric width and has a translation',
          '一行很长而且会换行的翻译文本',
          1000,
        ),
        const LyricLine('after', '之后', 2000),
        const LyricLine('last', '', 3000),
      ];
      final g = lyricsGeometryFor(specFor(lines));
      final active = 1;
      final delta =
          g.height(active, activeRow: active) - g.height(active, activeRow: -1);
      expect(delta, greaterThan(0));

      for (var row = 0; row < lines.length; row++) {
        final browseTop = g.top(row, activeRow: -1);
        final expected = row > active ? browseTop + delta : browseTop;
        expect(g.top(row, activeRow: active), closeTo(expected, 0.0001));
      }
      expect(g.mainText(1), lines[1].text);
      expect(g.subText(1), lines[1].trans);
    },
  );

  test('lyric mode selects original, translation, or both rows', () {
    final lines = [const LyricLine('original words', '翻译歌词', 0)];
    final both = lyricsGeometryFor(specFor(lines));
    expect(both.mainText(0), 'original words');
    expect(both.subText(0), '翻译歌词');

    final original = lyricsGeometryFor(
      specFor(lines, mode: LyricMode.original),
    );
    expect(original.mainText(0), 'original words');
    expect(original.subText(0), isNull);

    final trans = lyricsGeometryFor(specFor(lines, mode: LyricMode.trans));
    expect(trans.mainText(0), '翻译歌词');
    expect(trans.subText(0), isNull);
  });

  test('visible window binary search matches brute-force row intersection', () {
    final lines = [
      for (var i = 0; i < 90; i++)
        LyricLine(
          i % 7 == 0
              ? 'line $i with enough text to wrap around the lyrics column'
              : 'line $i',
          i % 5 == 0 ? '第 $i 行翻译，用来改变这一行的高度' : '',
          i * 1000,
        ),
    ];
    final g = lyricsGeometryFor(specFor(lines));
    final maxOffset = g.top(lines.length - 1, activeRow: -1) + 500;

    for (final activeRow in [-1, 0, 41, 89]) {
      for (final offset in [-120.0, 0.0, 733.0, maxOffset]) {
        for (final viewport in [240.0, 458.0]) {
          const overscan = 137.0;
          final actual = g.visibleWindow(
            activeRow: activeRow,
            offset: offset,
            viewportHeight: viewport,
            overscan: overscan,
          );
          final minY = offset - overscan;
          final maxY = offset + viewport + overscan;
          bool visible(int row) {
            final top = g.top(row, activeRow: activeRow);
            final bottom = top + g.height(row, activeRow: activeRow);
            return bottom >= minY && top <= maxY;
          }

          var start = 0;
          while (start < lines.length && !visible(start)) {
            start++;
          }
          var end = start;
          while (end < lines.length && visible(end)) {
            end++;
          }
          expect(
            actual,
            LyricsWindow(start, end),
            reason: 'active=$activeRow offset=$offset viewport=$viewport',
          );
        }
      }
    }
  });

  test('romanization gates on toggle, mode, emptiness, and duplication', () {
    final lines = [
      const LyricLine(
        'hello world',
        '你好世界',
        0,
        null,
        0,
        [],
        'ni hao',
      ),
      const LyricLine('same', '', 1000, null, 0, [], 'same'),
      const LyricLine('plain', '', 2000),
    ];
    final off = lyricsGeometryFor(specFor(lines));
    expect(off.romanText(0), isNull);
    expect(off.romanHeight(0), 0);

    final on = lyricsGeometryFor(specFor(lines, showRomanization: true));
    expect(on.romanText(0), 'ni hao');
    // Transliteration identical to the main text adds nothing.
    expect(on.romanText(1), isNull);
    expect(on.romanText(2), isNull);

    final trans = lyricsGeometryFor(
      specFor(lines, mode: LyricMode.trans, showRomanization: true),
    );
    expect(trans.romanText(0), isNull);
  });

  test('romanization stacks between main and translation without overlap', () {
    final lines = [
      const LyricLine(
        'hello world',
        '你好世界',
        0,
        null,
        0,
        [],
        'ni hao shi jie',
      ),
      const LyricLine('next line', '', 1000),
    ];
    final on = lyricsGeometryFor(specFor(lines, showRomanization: true));
    final off = lyricsGeometryFor(specFor(lines));

    expect(on.romanHeight(0), greaterThan(0));
    // Main (full size), then a subGap, then romanization, then a subGap,
    // then the translation: offsets strictly stack, never overlap.
    expect(on.romanOffset(0), closeTo(on.mainHeight(0) + 8, 0.01));
    expect(
      on.subOffset(0),
      greaterThan(on.romanOffset(0) + on.romanHeight(0)),
    );
    expect(
      on.subOffset(0),
      closeTo(
        on.mainHeight(0) + 8 + on.romanHeight(0) + 8,
        0.01,
      ),
    );
    // Both browse and active row heights include the romanization.
    expect(
      on.height(0, activeRow: -1),
      greaterThan(off.height(0, activeRow: -1)),
    );
    expect(on.height(0, activeRow: 0), greaterThan(off.height(0, activeRow: 0)));
    // The next row shifts down by exactly the added browse height.
    expect(
      on.top(1, activeRow: -1) - off.top(1, activeRow: -1),
      closeTo(
        on.height(0, activeRow: -1) - off.height(0, activeRow: -1),
        0.01,
      ),
    );
    // Rows without romanization are untouched.
    expect(on.height(1, activeRow: -1), off.height(1, activeRow: -1));
    expect(on.height(1, activeRow: 1), off.height(1, activeRow: 1));
  });

  test('text scaling participates in measurement', () {
    final lines = [const LyricLine('scaling lyric line', '', 0)];
    final normal = lyricsGeometryFor(specFor(lines));
    final scaled = lyricsGeometryFor(
      specFor(lines, textScaler: const TextScaler.linear(1.5)),
    );
    expect(scaled.mainHeight(0), greaterThan(normal.mainHeight(0)));
  });

  test('lyricFont participates in cache key, measurement, and browse anchor', () {
    final lines = [
      const LyricLine(
        'first line in the chorus that wraps cleanly at this width',
        '第一行翻译',
        0,
      ),
      const LyricLine(
        'second line in the chorus that also wraps cleanly at this width',
        '第二行翻译',
        2000,
      ),
      const LyricLine('third anchor line', '第三行翻译', 4000),
    ];
    final wide = lyricsGeometryFor(
      LyricsGeometrySpec(
        lines: lines,
        mode: LyricMode.both,
        maxWidth: 360,
        textScaler: TextScaler.noScaling,
        lyricFont: LyricFont.wide,
      ),
    );
    final standard = lyricsGeometryFor(
      LyricsGeometrySpec(
        lines: lines,
        mode: LyricMode.both,
        maxWidth: 360,
        textScaler: TextScaler.noScaling,
        lyricFont: LyricFont.standard,
      ),
    );
    expect(identical(wide, standard), isFalse);
    // Standard semi-bold lays out narrower/more compact than wide extra-bold.
    expect(wide.mainHeight(0), greaterThanOrEqualTo(standard.mainHeight(0)));
    expect(
      wide.height(0, activeRow: 0) - wide.mainHeight(0),
      closeTo(standard.height(0, activeRow: 0) - standard.mainHeight(0), 0.01),
    );

    // Anchor row stays pinned at its viewport-relative offset across reflow.
    final prevOffset = wide.top(2, activeRow: -1) - 180;
    final nextOffset = relayoutBrowseOffset(
      prev: wide,
      next: standard,
      prevOffset: prevOffset,
      viewportHeight: 600,
    );
    expect(
      nextOffset,
      closeTo(standard.top(2, activeRow: -1) - 180, 0.01),
    );
  });
}
