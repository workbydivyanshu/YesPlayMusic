// Playlist interchange UI: cover picker, M3U/CSV export, M3U import report.
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../data.dart';
import '../l10n/l10n.dart';
import '../playlist_io.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

String _safeFileName(String title) {
  final cleaned = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return cleaned.isEmpty ? 'playlist' : cleaned;
}

Future<void> pickLocalPlaylistCover(BuildContext context, String id) async {
  final app = context.appRead;
  final l = context.l10n;
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'Image', extensions: ['png', 'jpg', 'jpeg', 'webp']),
    ],
  );
  if (file == null) return;
  final copied = app.setLocalPlaylistCover(id, file.path);
  if (!context.mounted) return;
  showToast(copied == null ? l.stateSaveFailed('') : l.stateSaved);
}

Future<List<Track>> _tracksForPlaylist(
  AppState app,
  String source,
  String id,
) async {
  if (source == 'local' && app.hasLocalPlaylist(id)) {
    return app.localPlaylistTracks(app.localPlaylist(id)!);
  }
  final s = app.sources[source];
  if (s == null) return const [];
  try {
    final p = await s.playlist(id);
    return [
      for (final t in p.tracks)
        Track.of(t.source.isEmpty ? t.withSource(source) : t),
    ];
  } catch (_) {
    return const [];
  }
}

Future<void> _saveText(
  BuildContext context, {
  required String suggestedName,
  required String extension,
  required String text,
}) async {
  final l = context.l10n;
  try {
    final loc = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [
        XTypeGroup(label: extension.toUpperCase(), extensions: [extension]),
      ],
    );
    if (loc == null) return;
    await File(loc.path).writeAsString(text, flush: true);
    if (context.mounted) showToast(l.stateSaved);
  } catch (_) {
    if (context.mounted) showToast(l.playlistExportFailed);
  }
}

Future<void> exportPlaylistM3u(
  BuildContext context,
  String source,
  String id,
  String title,
) async {
  final tracks = await _tracksForPlaylist(context.appRead, source, id);
  if (!context.mounted) return;
  await _saveText(
    context,
    suggestedName: '${_safeFileName(title)}.m3u',
    extension: 'm3u',
    text: buildPlaylistM3u(tracks),
  );
}

Future<void> exportPlaylistCsv(
  BuildContext context,
  String source,
  String id,
  String title,
) async {
  final tracks = await _tracksForPlaylist(context.appRead, source, id);
  if (!context.mounted) return;
  await _saveText(
    context,
    suggestedName: '${_safeFileName(title)}.csv',
    extension: 'csv',
    text: buildPlaylistCsv(tracks),
  );
}

Future<void> importPlaylistM3u(BuildContext context) async {
  final app = context.appRead;
  final l = context.l10n;
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'M3U', extensions: ['m3u', 'm3u8']),
    ],
  );
  if (file == null) return;
  try {
    final bytes = await File(file.path).readAsBytes();
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final title = p.basenameWithoutExtension(file.path);
    final outcome = await app.importM3u(
      text,
      baseDir: p.dirname(file.path),
      title: title,
    );
    if (!context.mounted) return;
    showPlaylistImportReport(
      context,
      title: outcome.playlist?.title ?? title,
      added: outcome.added,
      skipped: outcome.skipped,
    );
  } catch (_) {
    if (context.mounted) showToast(l.playlistImportFailed);
  }
}

void showPlaylistImportReport(
  BuildContext context, {
  required String title,
  required int added,
  required List<String> skipped,
}) {
  final l = context.l10n;
  showDialogCard(
    context,
    title: l.playlistImportTitle(title),
    width: 520,
    body: (_) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tx(
          l.playlistImportSummary(added, skipped.length),
          14,
          w: w600,
          key: const ValueKey('playlist-import-summary'),
        ),
        if (skipped.isNotEmpty) ...[
          const SizedBox(height: 14),
          tx(l.playlistImportSkipped, 13, w: w700, c: P.muted),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final name in skipped.take(50))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: tx(name, 13, w: w500, c: P.faint),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
