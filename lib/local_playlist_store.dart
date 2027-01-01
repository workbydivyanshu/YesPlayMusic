// Local (offline) playlists: <supportDir>/playlists.json
//
// Schema: {"version":1,"playlists":[{"id","title","trackKeys":[...],
// "pinned","coverFile","sortOverride","createdAt"}]}

import 'dart:convert';
import 'dart:io';

import 'atomic_file.dart';

class LocalPlaylist {
  LocalPlaylist({
    required this.id,
    required this.title,
    required this.trackKeys,
    required this.createdAt,
    this.pinned = false,
    this.coverFile,
    this.sortOverride,
  });

  final String id;
  String title;
  List<String> trackKeys;
  bool pinned;
  String? coverFile;
  String? sortOverride;
  final int createdAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'trackKeys': trackKeys,
    'pinned': pinned,
    'coverFile': coverFile,
    'sortOverride': sortOverride,
    'createdAt': createdAt,
  };

  static LocalPlaylist? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    final createdAt = raw['createdAt'];
    if (id is! String || id.isEmpty || title is! String) return null;
    final keys = raw['trackKeys'];
    return LocalPlaylist(
      id: id,
      title: title,
      trackKeys: [
        for (final k in keys is List ? keys : const [])
          if (k is String && k.isNotEmpty) k,
      ],
      pinned: raw['pinned'] == true,
      coverFile: raw['coverFile'] is String && (raw['coverFile'] as String).isNotEmpty
          ? raw['coverFile'] as String
          : null,
      sortOverride:
          raw['sortOverride'] is String &&
              (raw['sortOverride'] as String).isNotEmpty
          ? raw['sortOverride'] as String
          : null,
      createdAt: createdAt is num ? createdAt.toInt() : 0,
    );
  }
}

class LocalPlaylistStore {
  LocalPlaylistStore(this.path);

  final String path;

  static const schemaVersion = 1;

  List<LocalPlaylist> load() {
    try {
      final f = File(path);
      if (!f.existsSync()) return [];
      final j = jsonDecode(f.readAsStringSync());
      if (j is! Map || j['version'] != schemaVersion || j['playlists'] is! List) {
        return [];
      }
      final seen = <String>{};
      return [
        for (final raw in j['playlists'] as List)
          if (LocalPlaylist.fromJson(raw) case final p? when seen.add(p.id)) p,
      ];
    } catch (_) {
      return [];
    }
  }

  void save(List<LocalPlaylist> playlists) {
    atomicWriteStringSync(
      path,
      jsonEncode({
        'version': schemaVersion,
        'playlists': [for (final p in playlists) p.toJson()],
      }),
    );
  }
}
