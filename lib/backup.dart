// Local data backup/restore: zip bundle with sanitized prefs + stores.
//
// Bundle members:
//   prefs-export.json  {"version":1,"prefs":{...scrubbed...}}
//   liked.json         {"version":1,"keys":[...]}
//   playlog.json       {"version":1,"events":[...]}
//   playlists.json     {"version":1,"playlists":[...]}
//   manifest.json      {app:"YesPlayMusic",bundleVersion:1,createdAt,files:{name:sha256}}
//
// plugin-data (plugin settings/storage) is NEVER read or included.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import 'playlog.dart';
import 'local_playlist_store.dart';

const backupAppName = 'YesPlayMusic';
const backupBundleVersion = 1;
const backupSchemaVersion = 1;

const backupStoreFiles = [
  'prefs-export.json',
  'liked.json',
  'playlog.json',
  'playlists.json',
];

const _denylistTerms = [
  'password',
  'passwd',
  'token',
  'secret',
  'apikey',
  'api_key',
  'authorization',
  'credential',
  'cookie',
];

bool isDenylistedPrefKey(String key) {
  final lower = key.toLowerCase();
  return _denylistTerms.any(lower.contains);
}

/// Recursively removes any map key matching the credential denylist.
Object? scrubForExport(Object? value) {
  if (value is Map) {
    final out = <String, Object?>{};
    for (final e in value.entries) {
      final k = '${e.key}';
      if (isDenylistedPrefKey(k)) continue;
      out[k] = scrubForExport(e.value);
    }
    return out;
  }
  if (value is List) return [for (final x in value) scrubForExport(x)];
  return value;
}

/// Overlays restored prefs over current prefs: non-denylisted keys are
/// replaced (keys absent from the snapshot disappear), while denylisted
/// credential keys currently stored (including nested ones like mcp.token)
/// are retained untouched.
Map<String, Object?> overlayRestoredPrefs(
  Map<String, Object?> current,
  Map<String, Object?> snapshot,
) {
  final out = <String, Object?>{};
  final snapScrubbed = scrubForExport(snapshot);
  final snap = snapScrubbed is Map
      ? snapScrubbed.cast<String, Object?>()
      : <String, Object?>{};
  for (final e in snap.entries) {
    if (isDenylistedPrefKey(e.key)) continue;
    final cv = current[e.key];
    final sv = e.value;
    if (cv is Map && sv is Map) {
      out[e.key] = overlayRestoredPrefs(
        cv.cast<String, Object?>(),
        sv.cast<String, Object?>(),
      );
    } else {
      out[e.key] = sv;
    }
  }
  for (final e in current.entries) {
    if (isDenylistedPrefKey(e.key)) {
      out[e.key] = e.value;
    } else if (e.value is Map && !out.containsKey(e.key)) {
      // Preserve nested credential keys even when the snapshot omitted the
      // whole parent map.
      final denied = _deniedOnly((e.value as Map).cast<String, Object?>());
      if (denied.isNotEmpty) out[e.key] = denied;
    }
  }
  return out;
}

Map<String, Object?> _deniedOnly(Map<String, Object?> current) {
  final out = <String, Object?>{};
  for (final e in current.entries) {
    if (isDenylistedPrefKey(e.key)) {
      out[e.key] = e.value;
    } else if (e.value is Map) {
      final child = _deniedOnly((e.value as Map).cast<String, Object?>());
      if (child.isNotEmpty) out[e.key] = child;
    }
  }
  return out;
}

class BackupException implements Exception {
  BackupException(this.message);
  final String message;

  @override
  String toString() => 'BackupException: $message';
}

class ParsedBackup {
  ParsedBackup({
    required this.prefs,
    required this.prefsJson,
    required this.likedJson,
    required this.playlogJson,
    required this.playlistsJson,
  });

  final Map<String, Object?> prefs;
  final String prefsJson, likedJson, playlogJson, playlistsJson;
}

Map<String, Object?> _readPrefsFile(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return const {};
    final j = jsonDecode(f.readAsStringSync());
    return j is Map ? j.cast<String, Object?>() : const {};
  } catch (_) {
    return const {};
  }
}

Uint8List buildBackupZip(String supportDir, {DateTime? now}) {
  final files = <String, List<int>>{};
  final prefs = _readPrefsFile(p.join(supportDir, 'prefs.json'));
  final scrubbed = scrubForExport(prefs);
  files['prefs-export.json'] = utf8.encode(
    jsonEncode({
      'version': backupSchemaVersion,
      'prefs': scrubbed is Map ? scrubbed : <String, Object?>{},
    }),
  );
  final defaults = <String, Map<String, Object?>>{
    'liked.json': {'version': 1, 'keys': <Object?>[]},
    'playlog.json': {'version': 1, 'events': <Object?>[]},
    'playlists.json': {'version': 1, 'playlists': <Object?>[]},
  };
  for (final name in ['liked.json', 'playlog.json', 'playlists.json']) {
    final f = File(p.join(supportDir, name));
    if (f.existsSync()) {
      try {
        files[name] = f.readAsBytesSync();
        continue;
      } catch (_) {}
    }
    files[name] = utf8.encode(jsonEncode(defaults[name]));
  }
  final manifest = {
    'app': backupAppName,
    'bundleVersion': backupBundleVersion,
    'createdAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
    'files': {
      for (final e in files.entries)
        e.key: crypto.sha256.convert(e.value).toString(),
    },
  };
  files['manifest.json'] = utf8.encode(jsonEncode(manifest));
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

ParsedBackup parseBackupBytes(List<int> bytes) {
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw BackupException('invalid zip');
  }
  final members = <String, List<int>>{};
  for (final f in archive.files) {
    if (!f.isFile) continue;
    members[f.name] = f.content;
  }
  final manifestBytes = members['manifest.json'];
  if (manifestBytes == null) throw BackupException('missing manifest.json');
  Map<String, Object?> manifest;
  try {
    final j = jsonDecode(utf8.decode(manifestBytes));
    if (j is! Map) throw const FormatException();
    manifest = j.cast<String, Object?>();
  } catch (_) {
    throw BackupException('invalid manifest.json');
  }
  if (manifest['app'] != backupAppName) {
    throw BackupException('not a YesPlayMusic backup');
  }
  final bundle = manifest['bundleVersion'];
  if (bundle is! int || bundle < 1 || bundle > backupBundleVersion) {
    throw BackupException('unsupported bundle version');
  }
  final hashes = manifest['files'];
  if (hashes is! Map) throw BackupException('manifest files missing');
  for (final name in backupStoreFiles) {
    final data = members[name];
    if (data == null) throw BackupException('missing $name');
    final expected = hashes[name];
    if (expected is! String) throw BackupException('missing hash for $name');
    final actual = crypto.sha256.convert(data).toString();
    if (actual != expected.toLowerCase()) {
      throw BackupException('hash mismatch for $name');
    }
  }

  Map<String, Object?> decodeRoot(String name) {
    try {
      final j = jsonDecode(utf8.decode(members[name]!));
      if (j is Map) return j.cast<String, Object?>();
    } catch (_) {}
    throw BackupException('invalid $name');
  }

  int requireVersion(Map<String, Object?> root, String name) {
    final v = root['version'];
    if (v is! int || v < 1 || v > backupSchemaVersion) {
      throw BackupException('unsupported schema version in $name');
    }
    return v;
  }

  final prefsRoot = decodeRoot('prefs-export.json');
  requireVersion(prefsRoot, 'prefs-export.json');
  final prefsRaw = prefsRoot['prefs'];
  if (prefsRaw is! Map) throw BackupException('invalid prefs-export.json');
  final prefs = prefsRaw.cast<String, Object?>();

  final likedRoot = decodeRoot('liked.json');
  requireVersion(likedRoot, 'liked.json');
  final keys = likedRoot['keys'];
  if (keys is! List || keys.any((k) => k is! String || k.isEmpty)) {
    throw BackupException('invalid liked.json');
  }

  final playlogRoot = decodeRoot('playlog.json');
  requireVersion(playlogRoot, 'playlog.json');
  final events = playlogRoot['events'];
  if (events is! List || events.any((e) => PlayEvent.fromJson(e) == null)) {
    throw BackupException('invalid playlog.json');
  }

  final playlistsRoot = decodeRoot('playlists.json');
  requireVersion(playlistsRoot, 'playlists.json');
  final playlists = playlistsRoot['playlists'];
  if (playlists is! List ||
      playlists.any((e) => LocalPlaylist.fromJson(e) == null)) {
    throw BackupException('invalid playlists.json');
  }

  return ParsedBackup(
    prefs: prefs,
    prefsJson: utf8.decode(members['prefs-export.json']!),
    likedJson: utf8.decode(members['liked.json']!),
    playlogJson: utf8.decode(members['playlog.json']!),
    playlistsJson: utf8.decode(members['playlists.json']!),
  );
}

/// Diagnostics bundle: logs.txt + prefs-scrubbed.json + system.txt (+ plugins.txt
/// snapshot if present). Plugin settings/storage are never read or included.
Uint8List buildDiagnosticsZip({
  required String logs,
  required Map<String, Object?> prefs,
  required String system,
  String plugins = '',
}) {
  final files = <String, List<int>>{
    'logs.txt': utf8.encode(logs),
    'prefs-scrubbed.json': utf8.encode(jsonEncode(scrubForExport(prefs))),
    'system.txt': utf8.encode(system),
  };
  if (plugins.isNotEmpty) files['plugins.txt'] = utf8.encode(plugins);
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Writes a pre-restore snapshot zip into supportDir/backup/.
String writePreRestoreZip(String supportDir, {DateTime? now}) {
  final at = now ?? DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final stamp =
      '${at.year}${two(at.month)}${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}';
  final dir = Directory(p.join(supportDir, 'backup'))
    ..createSync(recursive: true);
  final file = File(p.join(dir.path, 'pre-restore-$stamp.zip'));
  final bytes = buildBackupZip(supportDir, now: at);
  file.writeAsBytesSync(bytes, flush: true);
  return file.path;
}
