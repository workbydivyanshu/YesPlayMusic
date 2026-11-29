import 'dart:typed_data';
import 'dart:ui' as ui;

import '../playback_artwork.dart';

typedef McpArtwork = ({Uint8List bytes, String mimeType});

/// Loads an MCP cover thumbnail with a limit on its encoded image bytes.
///
/// JPEG/PNG covers within [maxBytes] pass through unchanged; anything else is
/// re-encoded to a 512px (then 256px) PNG, returning null if still too large.
Future<McpArtwork?> loadMcpArtwork(
  String cover, {
  int maxBytes = 512 * 1024,
}) async {
  final bytes = await readArtworkBytes(cover);
  final mimeType = originalArtworkMimeType(bytes);
  if (mimeType != null && bytes.length <= maxBytes) {
    return (bytes: bytes, mimeType: mimeType);
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final image = await ui.ImageDescriptor.encoded(buffer);
    try {
      for (final maxEdge in const [512, 256]) {
        final png = await encodeArtworkPng(image, maxEdge: maxEdge);
        if (png.length <= maxBytes) {
          return (bytes: png, mimeType: 'image/png');
        }
      }
      return null;
    } finally {
      image.dispose();
    }
  } finally {
    buffer.dispose();
  }
}
