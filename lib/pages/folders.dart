import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../cover_color.dart';
import '../data.dart';
import '../l10n/l10n.dart';
import '../menus.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'library.dart' show addedText;
import 'playlist.dart';

/// 一个本地音乐文件夹：第一级目录 + 其下的所有曲目。
class LocalMusicFolder {
  const LocalMusicFolder({
    required this.path,
    required this.name,
    required this.cover,
    required this.tracks,
  });

  final String path, name, cover;
  final List<Track> tracks;
}

/// 把本地曲目按第一级目录分组。重叠的 music roots 按路径从长到短排序，
/// 每首曲目只归到最具体的 root，避免重复。根目录直接的音频文件单独成组。
/// 结果按名称（大小写不敏感）再按路径排序；每组内曲目按 id 排序，封面取
/// 第一个非空封面。
List<LocalMusicFolder> localMusicFolders(
  List<String> roots,
  List<Track> tracks,
) {
  final normalized = [for (final r in roots) p.normalize(r)];
  normalized.sort((a, b) => b.length.compareTo(a.length));

  final byPath = <String, List<Track>>{};
  for (final t in tracks) {
    final ref = t.ref;
    if (ref == null || ref.source != 'local') continue;
    final filePath = ref.id;
    if (filePath.isEmpty) continue;
    for (final root in normalized) {
      String rel;
      try {
        rel = p.relative(filePath, from: root);
      } catch (_) {
        continue;
      }
      if (rel == '.' || rel == '..' || rel.startsWith('..${p.separator}')) {
        continue;
      }
      var folder = root;
      final sep = rel.indexOf(p.separator);
      if (sep >= 0) {
        folder = p.join(root, rel.substring(0, sep));
      }
      byPath.putIfAbsent(folder, () => []).add(t);
      break;
    }
  }

  final out = <LocalMusicFolder>[];
  for (final entry in byPath.entries) {
    final folderTracks = [...entry.value]
      ..sort((a, b) => a.ref!.id.compareTo(b.ref!.id));
    var cover = '';
    for (final t in folderTracks) {
      if (t.cover.isNotEmpty) {
        cover = t.cover;
        break;
      }
    }
    out.add(
      LocalMusicFolder(
        path: entry.key,
        name: p.basename(entry.key),
        cover: cover,
        tracks: folderTracks,
      ),
    );
  }
  out.sort((a, b) {
    final c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    if (c != 0) return c;
    return a.path.compareTo(b.path);
  });
  return out;
}

/// 文件夹页的主体，渲染在音乐库的 Folders 页签里。
class FoldersBody extends StatelessWidget {
  const FoldersBody({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final folders = localMusicFolders(
      app.musicFolders,
      app.library?.tracks ?? const [],
    );
    final hasExclusions =
        app.excludedFolders.isNotEmpty || app.hiddenTracks.isNotEmpty;
    final grid = folders.isEmpty
        ? Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Align(
              alignment: const Alignment(0, -0.3),
              child: EmptyMessage(title: l.libraryNoFolders),
            ),
          )
        : LayoutBuilder(
            builder: (context, box) {
              final cols = box.maxWidth >= 900
                  ? 4
                  : box.maxWidth >= 560
                  ? 3
                  : 2;
              final cw = ((box.maxWidth - 80 - (cols - 1) * 16) / cols)
                  .floorToDouble()
                  .clamp(120.0, 600.0);
              return ScrollEdgeFade(
                child: GridView.builder(
                  padding: const EdgeInsets.fromLTRB(40, 8, 40, 120),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    crossAxisSpacing: 16,
                    mainAxisSpacing: 16,
                    childAspectRatio: cw / 314,
                  ),
                  itemCount: folders.length,
                  itemBuilder: (_, i) {
                    final f = folders[i];
                    return FadeIn(
                      delay: math.min(i, 10) * 40,
                      dy: 16,
                      child: _FolderCard(folder: f, width: cw),
                    );
                  },
                ),
              );
            },
          );
    if (!hasExclusions) return grid;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        _ExcludedPanel(excludedFolders: app.excludedFolders),
        Expanded(child: grid),
      ],
    );
  }
}

class _ExcludedPanel extends StatelessWidget {
  const _ExcludedPanel({required this.excludedFolders});
  final List<String> excludedFolders;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    return Container(
      margin: const EdgeInsets.fromLTRB(40, 0, 40, 12),
      padding: const EdgeInsets.all(16),
      decoration: squircle(20, color: P.surface),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (excludedFolders.isNotEmpty) ...[
            tx(l.folderExcludedSection, 14, w: w700),
            const SizedBox(height: 8),
            for (final path in excludedFolders)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: tx(p.basename(path), 13, w: w600, c: P.ink),
                    ),
                    Btn(
                      key: ValueKey('folder-restore-$path'),
                      label: l.folderRestore,
                      size: BtnSize.s,
                      onTap: () async {
                        await app.setFolderExcluded(path, false);
                        showToast(l.folderRestoreRescan);
                        await app.loadLibrary();
                      },
                    ),
                  ],
                ),
              ),
          ],
          if (excludedFolders.isNotEmpty && app.hiddenTracks.isNotEmpty)
            const SizedBox(height: 10),
          if (app.hiddenTracks.isNotEmpty) ...[
            tx(l.hiddenTracksSection, 14, w: w700),
            const SizedBox(height: 8),
            for (final key in app.hiddenTracks)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: tx(
                        app.hiddenTrackLabel(key),
                        13,
                        w: w600,
                        c: P.ink,
                      ),
                    ),
                    Btn(
                      key: ValueKey('hidden-unhide-$key'),
                      label: l.actionShow,
                      size: BtnSize.s,
                      onTap: () => app.unhideTrack(key),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.folder, required this.width});
  final LocalMusicFolder folder;
  final double width;

  @override
  Widget build(BuildContext context) {
    final app = context.appRead;
    final l = context.l10n;
    final f = folder;
    final parent = p.basename(p.dirname(f.path));
    final countText = l.countTracks(f.tracks.length);
    final meta = parent.isEmpty ? countText : '$countText · $parent';
    void playFolder({bool? shuffled}) {
      app.playList(
        f.tracks,
        name: f.name,
        from: 'folder:${f.path}',
        shuffled: shuffled,
      );
    }

    return ListenableBuilder(
      listenable: CoverColors.instance,
      builder: (context, _) {
        final pal = CoverColors.instance.peek(f.cover) ?? CoverPalette.fallback;
        final fg = pal.onCard;
        return Tap(
          key: ValueKey('folder-card-${f.path}'),
          onTap: () => app.go('/folder/${Uri.encodeComponent(f.path)}'),
          onMenu: (pos) => showMenu(
            context,
            pos,
            playlistMenu(
              context,
              title: f.name,
              meta: meta,
              cover: f.cover,
              onPlay: () async => playFolder(shuffled: false),
              onShuffle: () async => playFolder(shuffled: true),
            ),
          ),
          builder: (_, h, _) => AnimatedSlide(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            offset: Offset(0, h ? -6 / 314 : 0),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 240),
              width: width,
              height: 314,
              padding: const EdgeInsets.all(8),
              decoration: squircle(
                24,
                color: pal.card,
                shadows: [
                  BoxShadow(
                    color: ba(h ? 0.6 : 0),
                    blurRadius: 40,
                    offset: const Offset(0, 18),
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(18),
                    child: SizedBox(
                      height: 206,
                      width: double.infinity,
                      child: AnimatedScale(
                        scale: h ? 1.04 : 1,
                        duration: const Duration(milliseconds: 400),
                        curve: Curves.easeOutCubic,
                        child: f.cover.isEmpty
                            ? ColoredBox(
                                color: P.dark ? wa(0.08) : ba(0.06),
                                child: Center(
                                  child: Ico('music', size: 48, color: P.faint),
                                ),
                              )
                            : Cover(f.cover, w: width - 16, h: 206, r: 0),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                tx(f.name, 20, w: w800, f: F.semi, c: fg),
                                const SizedBox(height: 6),
                                tx(
                                  meta,
                                  12,
                                  w: w600,
                                  c: fg.withValues(alpha: 0.7),
                                ),
                              ],
                            ),
                          ),
                          Tap(
                            key: ValueKey('folder-exclude-${f.path}'),
                            tip: l.folderExclude,
                            onTap: () => app.setFolderExcluded(f.path, true),
                            builder: (_, hh, pp) => PressScale(
                              pressed: pp,
                              hover: hh,
                              up: 1.1,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: pal.darkText ? darkInk : white,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Ico(
                                  'eye-off',
                                  size: 16,
                                  color: pal.darkText ? white : darkInk,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Tap(
                            key: ValueKey('folder-play-${f.path}'),
                            tip: l.actionPlay,
                            onTap: playFolder,
                            builder: (_, hh, pp) => PressScale(
                              pressed: pp,
                              hover: hh,
                              up: 1.1,
                              child: Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: pal.darkText ? darkInk : white,
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Ico(
                                  'play',
                                  size: 20,
                                  color: pal.darkText ? white : darkInk,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 文件夹详情页，复用 PlaylistPage 的布局。
class FolderDetailPage extends StatelessWidget {
  const FolderDetailPage({super.key, required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final folders = localMusicFolders(
      app.musicFolders,
      app.library?.tracks ?? const [],
    );
    final folder = folders.firstWhere(
      (f) => f.path == path,
      orElse: () => LocalMusicFolder(
        path: path,
        name: p.basename(path),
        cover: '',
        tracks: const [],
      ),
    );
    final data = PlaylistData(
      name: folder.name,
      owner: '',
      description: '',
      cover: folder.cover,
      rows: [
        for (final t in folder.tracks) (track: t, added: addedText(t.added)),
      ],
      from: 'folder:$path',
      source: 'local',
    );
    return PlaylistPage(data: data);
  }
}
