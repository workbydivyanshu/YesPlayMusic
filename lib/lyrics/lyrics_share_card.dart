// Shareable 1200×630 lyric card PNG generator.
//
// The card is theme-independent: an always-dark artwork-muted gradient with
// cream text. File name uses stableHash(ref.id) (FNV-1a, 8 hex chars) and
// never the raw track id (local ids are absolute paths with `/`).

import 'dart:typed_data';
import 'dart:ui' as ui;

import '../theme.dart';

const lyricShareWidth = 1200;
const lyricShareHeight = 630;
const _cream = ui.Color(0xFFF5F0E6);

String lyricShareFileName(String trackId) {
  final h = (stableHash(trackId) & 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  return 'YesPlayMusic-lyric-$h.png';
}

double _drawText(
  ui.Canvas canvas,
  String text, {
  required double size,
  required double maxWidth,
  required double x,
  required double y,
  double alpha = 1,
  int maxLines = 4,
  ui.TextAlign align = ui.TextAlign.left,
  ui.FontWeight weight = ui.FontWeight.w700,
}) {
  final family = weight.value >= 700 ? 'ArchivoSemi' : 'Archivo';
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      fontFamily: family,
      fontSize: size,
      maxLines: maxLines,
      ellipsis: '…',
      textAlign: align,
      height: 1.18,
    ),
  )..pushStyle(
    ui.TextStyle(
      color: _cream.withValues(alpha: alpha),
      fontSize: size,
      fontFamily: family,
      fontWeight: weight,
      height: 1.18,
    ),
  )..addText(text);
  final paragraph = builder.build()
    ..layout(ui.ParagraphConstraints(width: maxWidth));
  canvas.drawParagraph(paragraph, ui.Offset(x, y));
  return paragraph.height;
}

Future<Uint8List?> renderLyricShareCard({
  required String currentLine,
  required String nextLine,
  required String title,
  required String artist,
  required String album,
  required ui.Color seed,
}) async {
  final recorder = ui.PictureRecorder();
  const rect = ui.Rect.fromLTWH(0, 0, 1200, 630);
  final canvas = ui.Canvas(recorder, rect);
  final dark = ui.Color.lerp(seed, const ui.Color(0xFF000000), 0.35)!;
  final mid = ui.Color.lerp(seed, const ui.Color(0xFF000000), 0.12)!;
  final paint = ui.Paint()
    ..shader = ui.Gradient.linear(
      const ui.Offset(0, 0),
      const ui.Offset(1200, 630),
      [dark, mid, dark],
      const [0.0, 0.55, 1.0],
    );
  canvas.drawRect(rect, paint);

  final currentY = 150.0;
  final currentH = _drawText(
    canvas,
    currentLine.trim().isEmpty ? '…' : currentLine.trim(),
    size: 64,
    maxWidth: 1040,
    x: 80,
    y: currentY,
    maxLines: 3,
    weight: ui.FontWeight.w800,
  );
  if (nextLine.trim().isNotEmpty) {
    _drawText(
      canvas,
      nextLine.trim(),
      size: 32,
      maxWidth: 1040,
      x: 80,
      y: currentY + currentH + 28,
      alpha: 0.55,
      maxLines: 2,
      weight: ui.FontWeight.w600,
    );
  }

  var footerY = 468.0;
  if (title.trim().isNotEmpty) {
    footerY += _drawText(
      canvas,
      title.trim(),
      size: 34,
      maxWidth: 860,
      x: 80,
      y: footerY,
      maxLines: 1,
      weight: ui.FontWeight.w800,
    );
  }
  final subtitle = [
    artist.trim(),
    album.trim(),
  ].where((s) => s.isNotEmpty).join(' · ');
  if (subtitle.isNotEmpty) {
    _drawText(
      canvas,
      subtitle,
      size: 24,
      maxWidth: 860,
      x: 80,
      y: footerY + 10,
      alpha: 0.72,
      maxLines: 1,
      weight: ui.FontWeight.w600,
    );
  }
  _drawText(
    canvas,
    'YesPlayMusic',
    size: 20,
    maxWidth: 300,
    x: 900,
    y: 566,
    alpha: 0.6,
    maxLines: 1,
    align: ui.TextAlign.right,
    weight: ui.FontWeight.w600,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(lyricShareWidth, lyricShareHeight);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data?.buffer.asUint8List();
}
