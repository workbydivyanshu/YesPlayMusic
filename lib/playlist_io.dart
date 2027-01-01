// Playlist interchange: M3U / CSV export and M3U import resolution.

import 'dart:convert';

import 'package:path/path.dart' as p;

import 'data.dart';

String _trackPath(Track t) {
  final r = t.ref;
  if (r == null) return '';
  if (r.source == 'local') return r.id;
  return r.url.isNotEmpty ? r.url : r.id;
}

String _csvCell(String value) {
  if (value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r')) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

/// CSV columns: title,artist,album,durationSec,path
String buildPlaylistCsv(Iterable<Track> tracks) {
  final out = StringBuffer('title,artist,album,durationSec,path\n');
  for (final t in tracks) {
    final cells = [
      t.title,
      t.artist,
      t.album,
      '${t.seconds}',
      _trackPath(t),
    ].map(_csvCell);
    out.write('${cells.join(',')}\n');
  }
  return out.toString();
}

/// M3U with #EXTINF lines; local tracks use absolute paths, remote tracks URLs.
String buildPlaylistM3u(Iterable<Track> tracks) {
  final out = StringBuffer('#EXTM3U\n');
  for (final t in tracks) {
    final path = _trackPath(t);
    if (path.isEmpty) continue;
    final label = t.artist.isEmpty ? t.title : '${t.artist} - ${t.title}';
    out.write('#EXTINF:${t.seconds},$label\n');
    out.write('$path\n');
  }
  return out.toString();
}

class M3uEntry {
  const M3uEntry(this.location, {this.title});
  final String location;
  final String? title;
}

List<M3uEntry> parseM3u(String text) {
  var src = text;
  if (src.startsWith('\uFEFF')) src = src.substring(1);
  final out = <M3uEntry>[];
  String? pendingTitle;
  for (final raw in const LineSplitter().convert(src)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      if (line.toUpperCase().startsWith('#EXTINF')) {
        final comma = line.indexOf(',');
        final meta = comma >= 0 ? line.substring(comma + 1).trim() : '';
        pendingTitle = meta.isEmpty ? null : meta;
      }
      continue;
    }
    out.add(M3uEntry(line, title: pendingTitle));
    pendingTitle = null;
  }
  return out;
}

class M3uImportResult {
  const M3uImportResult({required this.keys, required this.skipped});
  final List<String> keys;
  final List<String> skipped;
}

/// Resolves M3U entries to library track keys. Relative paths resolve against
/// [baseDir]; unmatched entries are collected as skipped display titles.
M3uImportResult resolveM3u(
  String text, {
  required String baseDir,
  required Map<String, String> localPaths,
  Map<String, String> urls = const {},
}) {
  final keys = <String>[];
  final skipped = <String>[];
  for (final e in parseM3u(text)) {
    String? key;
    final uri = Uri.tryParse(e.location);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      key = urls[e.location];
    } else {
      String path;
      if (uri != null && uri.scheme == 'file') {
        path = uri.toFilePath();
      } else if (p.isAbsolute(e.location)) {
        path = e.location;
      } else {
        path = p.join(baseDir, e.location);
      }
      key = localPaths[p.normalize(path)];
    }
    if (key != null) {
      keys.add(key);
    } else {
      skipped.add(e.title ?? p.basename(e.location));
    }
  }
  return M3uImportResult(keys: keys, skipped: skipped);
}
