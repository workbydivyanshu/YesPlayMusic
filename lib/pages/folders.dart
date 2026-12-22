import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../data.dart';
import '../l10n/l10n.dart';
import '../state.dart';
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
      String folder = root;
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
    String cover = '';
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
    final folders = localMusicFolders(
      app.musicFolders,
      app.library?.tracks ?? const [],
    );
    if (folders.isEmpty) {
      return Center(child: Text(context.l10n.libraryNoFolders));
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 16, 32, 200),
      child: Wrap(
        spacing: 16,
        runSpacing: 16,
        children: [
          for (final f in folders)
            SizedBox(
              width: 200,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AspectRatio(
                    aspectRatio: 1,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: f.cover.isEmpty
                          ? const ColoredBox(color: Color(0x22ffffff))
                          : Image.network(f.cover, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('${f.tracks.length}'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 文件夹详情页，复用 PlaylistPage 的布局。
class FolderDetailPage extends StatelessWidget {
  const FolderDetailPage({super.key, required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final app = context.appRead;
    final folders = localMusicFolders(app.musicFolders, app.library?.tracks ?? const []);
    final folder = folders.firstWhere(
      (f) => f.path == path,
      orElse: () => LocalMusicFolder(path: path, name: p.basename(path), cover: '', tracks: const []),
    );
    final data = PlaylistData(
      name: folder.name,
      owner: '',
      description: '',
      cover: folder.cover,
      rows: [for (final t in folder.tracks) (track: t, added: '')],
      from: 'folder:$path',
      source: 'local',
    );
    return PlaylistPage(data: data);
  }
}
