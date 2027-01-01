// 歌曲属性弹窗：元数据、来源，以及本地文件的大小/路径等。

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../data.dart';
import '../l10n/l10n.dart';
import '../music/models.dart' as m;
import '../plugin/plugin_source.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

/// 1024-based file size: integer bytes below 1 KB, one decimal from KB to GB.
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(1)} ${units[unit]}';
}

typedef _PropsRow = ({String label, String value, bool selectable});

/// Opens the track properties dialog sized 520.
void showTrackProperties(BuildContext context, Track track) {
  final app = context.appRead;
  final l = context.l10n;
  final r = track.ref;
  final isLocal = r?.source == 'local';
  final entry = isLocal
      ? app.local?.entries.where((e) => e.path == r!.id).firstOrNull
      : null;
  final rows = <_PropsRow>[];
  void add(String label, String value, {bool selectable = false}) {
    if (value.trim().isEmpty) return;
    rows.add((label: label, value: value, selectable: selectable));
  }

  add(l.propertiesTitle, track.title);
  add(l.propertiesArtist, track.artist);
  add(l.propertiesAlbum, track.album);
  if (track.seconds > 0) add(l.propertiesDuration, track.dur);
  final year = entry != null && entry.year > 0
      ? entry.year
      : (r?.album.year ?? 0);
  if (year > 0) add(l.propertiesYear, '$year');
  if (entry != null && entry.number > 0) {
    final total = r?.album.trackCount ?? 0;
    add(
      l.propertiesTrack,
      total > entry.number ? '${entry.number}/$total' : '${entry.number}',
    );
  }
  if (entry != null && entry.disc > 0) {
    add(l.propertiesDisc, '${entry.disc}');
  }
  final source = r == null ? null : app.sources[r.source];
  if (source != null) {
    final name = source is PluginSource
        ? source.tr(source.info.name)
        : source.info.name;
    add(l.propertiesSource, name);
  }
  if (track.contentRating == m.ContentRating.explicit ||
      r?.contentRating == m.ContentRating.explicit) {
    add(l.propertiesContentRating, l.explicitContent);
  }
  if (isLocal) {
    if (entry != null) {
      add(l.propertiesAlbumArtist, entry.albumArtist);
      final ext = p.extension(entry.path).replaceFirst('.', '').toUpperCase();
      add(l.propertiesFileType, ext);
      if (entry.size > 0) add(l.propertiesFileSize, formatBytes(entry.size));
    }
    add(l.propertiesFilePath, r!.id, selectable: true);
  } else if (r != null) {
    final url = r.url;
    if (url.startsWith('http://') || url.startsWith('https://')) {
      add(l.propertiesLink, url, selectable: true);
    }
  }

  showDialogCard(
    context,
    title: l.menuProperties,
    width: 520,
    body: (_) => SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 132,
                    child: tx(row.label, 13, w: w500, c: P.faint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: row.selectable
                        ? _SelectableValue(row.value)
                        : Text(
                            row.value,
                            style: ts(13, w: w500, c: P.ink),
                          ),
                  ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

class _SelectableValue extends StatefulWidget {
  const _SelectableValue(this.text);
  final String text;

  @override
  State<_SelectableValue> createState() => _SelectableValueState();
}

class _SelectableValueState extends State<_SelectableValue> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.text,
  );
  final _focus = FocusNode();

  @override
  void didUpdateWidget(_SelectableValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) _controller.text = widget.text;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SelectionGestures(
      builder: (_, key) => EditableText(
        key: key,
        controller: _controller,
        focusNode: _focus,
        readOnly: true,
        showCursor: false,
        enableInteractiveSelection: true,
        rendererIgnoresPointer: true,
        style: ts(13, w: w500, c: P.ink),
        cursorColor: accent,
        backgroundCursorColor: P.muted,
        selectionColor: accent.withValues(alpha: 0.35),
        maxLines: null,
      ),
    );
  }
}
