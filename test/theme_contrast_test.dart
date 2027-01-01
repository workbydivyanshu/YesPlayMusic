import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/theme.dart';

double _lin(double channel) => channel <= 0.04045
    ? channel / 12.92
    : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();

double _luminance(Color c) =>
    0.2126 * _lin(c.r) + 0.7152 * _lin(c.g) + 0.0722 * _lin(c.b);

double contrast(Color a, Color b) {
  final la = _luminance(a), lb = _luminance(b);
  final hi = math.max(la, lb), lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  const p = Palette.sageCream;

  test('Sage + Cream core text pairs pass WCAG AA (>=4.5)', () {
    final pairs = <(String, Color, Color)>[
      ('ink/ground', p.ink, p.ground),
      ('ink/surface', p.ink, p.surface),
      ('ink/raised', p.ink, p.raised),
      ('ink/hover', p.ink, p.hover),
      ('ink/floating', p.ink, p.floating),
      ('muted/ground', p.muted, p.ground),
      ('muted/surface', p.muted, p.surface),
      ('muted/raised', p.muted, p.raised),
      ('muted/hover', p.muted, p.hover),
      ('muted/floating', p.muted, p.floating),
      ('faint/ground', p.faint, p.ground),
      ('faint/surface', p.faint, p.surface),
      ('faint/raised', p.faint, p.raised),
      ('faint/hover', p.faint, p.hover),
      ('faint/floating', p.faint, p.floating),
      ('accent/ground', sageAccent, p.ground),
      ('accent/surface', sageAccent, p.surface),
      ('accent/raised', sageAccent, p.raised),
      ('accent/hover', sageAccent, p.hover),
      ('accent/floating', sageAccent, p.floating),
    ];
    for (final (name, fg, bg) in pairs) {
      expect(contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: name);
    }
  });

  test('selection, inverse and component pairs pass', () {
    Color over(Color fg, Color bg, double alpha) =>
        Color.lerp(bg, fg, alpha)!;
    expect(
      contrast(p.ink, over(sageAccent, p.ground, 0.35)),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      contrast(p.ink, over(sageAccent, p.surface, 0.35)),
      greaterThanOrEqualTo(4.5),
    );
    expect(contrast(p.ground, p.ink), greaterThanOrEqualTo(4.5));
    expect(contrast(p.ground, sageAccent), greaterThanOrEqualTo(4.5));
    expect(contrast(white, sageAccent), greaterThanOrEqualTo(4.5));
    expect(contrast(darkInk, p.thumb), greaterThanOrEqualTo(4.5));
    expect(contrast(white, darkInk), greaterThanOrEqualTo(4.5));
    expect(contrast(p.ink, p.floating), greaterThanOrEqualTo(4.5));
  });

  test('on-dark tokens keep >=3 contrast on cover/overlay surfaces', () {
    const coverFallback = Color(0xFF1C1C20);
    const worstDeep = Color(0xFF848415);
    expect(contrast(sageAccentOnDark, coverFallback), greaterThanOrEqualTo(3));
    expect(contrast(sageAccentOnDark, worstDeep), greaterThanOrEqualTo(3));
    expect(
      contrast(sageAccentOnDark, const Color(0xFF2E2E33)),
      greaterThanOrEqualTo(3),
    );
    const tipText = Color(0xFFF7F7F8);
    expect(contrast(tipText, p.tip), greaterThanOrEqualTo(4.5));
  });

  test('theme-aware status colors pass WCAG AA on ground and surface', () {
    final error = const Color(0xFFB3261E);
    final warn = const Color(0xFF7A4E00);
    final success = const Color(0xFF1B6E45);
    final danger = const Color(0xFFB3263A);
    for (final (name, c) in [
      ('error', error),
      ('warn', warn),
      ('success', success),
      ('danger', danger),
    ]) {
      expect(contrast(c, p.ground), greaterThanOrEqualTo(4.5), reason: name);
      expect(contrast(c, p.surface), greaterThanOrEqualTo(4.5), reason: name);
    }
    // Default dark palette keeps the historical status literals.
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(errorColor, const Color(0xFFFF8589));
    expect(warnColor, const Color(0xFFF5B14C));
    expect(successColor, const Color(0xFF30A46C));
    expect(dangerInk, heart);
  });

  test('Wimbledon core text pairs pass WCAG AA (>=4.5)', () {
    const p = Palette.wimbledon;
    expect(p.dark, isTrue);
    final pairs = <(String, Color, Color)>[
      ('ink/ground', p.ink, p.ground),
      ('ink/surface', p.ink, p.surface),
      ('ink/raised', p.ink, p.raised),
      ('ink/hover', p.ink, p.hover),
      ('muted/ground', p.muted, p.ground),
      ('muted/surface', p.muted, p.surface),
      ('muted/raised', p.muted, p.raised),
      ('muted/hover', p.muted, p.hover),
      ('faint/ground', p.faint, p.ground),
      ('faint/surface', p.faint, p.surface),
      ('faint/raised', p.faint, p.raised),
      ('faint/hover', p.faint, p.hover),
      ('accent/ground', wimbledonAccent, p.ground),
      ('accent/surface', wimbledonAccent, p.surface),
      ('accent/raised', wimbledonAccent, p.raised),
      ('accent/hover', wimbledonAccent, p.hover),
      ('onAccent/accent', wimbledonOnAccent, wimbledonAccent),
    ];
    for (final (name, fg, bg) in pairs) {
      final ratio = contrast(fg, bg);
      expect(ratio, greaterThanOrEqualTo(4.5), reason: '$name ($ratio)');
    }
  });

  test('Wimbledon selection, inverse and component pairs pass', () {
    const p = Palette.wimbledon;
    Color over(Color fg, Color bg, double alpha) =>
        Color.lerp(bg, fg, alpha)!;
    expect(
      contrast(p.ink, over(wimbledonAccent, p.ground, 0.35)),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      contrast(p.ink, over(wimbledonAccent, p.surface, 0.35)),
      greaterThanOrEqualTo(4.5),
    );
    expect(contrast(p.ground, p.ink), greaterThanOrEqualTo(4.5));
    expect(contrast(p.ground, wimbledonAccent), greaterThanOrEqualTo(4.5));
    expect(contrast(darkInk, p.thumb), greaterThanOrEqualTo(4.5));
    expect(contrast(white, darkInk), greaterThanOrEqualTo(4.5));
    expect(contrast(p.ink, p.floating), greaterThanOrEqualTo(4.5));
    const tipText = Color(0xFFF7F7F8);
    expect(contrast(tipText, p.tip), greaterThanOrEqualTo(4.5));
  });

  test('InitialsArt light buckets and CoverWash light wash pass AA', () {
    for (var bucket = 0; bucket < 4; bucket++) {
      final bg = Color.lerp(p.raised, sageAccent, bucket / 6)!;
      expect(
        contrast(p.ink, bg),
        greaterThanOrEqualTo(4.5),
        reason: 'bucket $bucket',
      );
    }
    // Worst-case deep cover hue (HSL lightness 0.3) blended 86% to cream.
    final deep = const Color(0xFF848415);
    final wash = Color.lerp(deep, p.ground, 0.86)!;
    expect(contrast(p.ink, wash), greaterThanOrEqualTo(4.5));
  });
}
