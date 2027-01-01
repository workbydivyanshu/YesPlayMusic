import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/backup.dart';
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/music/player.dart';
import 'package:yesplaymusic/music/source.dart';
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/theme.dart';

class _Music extends Source {
  @override
  final info = const m.SourceInfo(id: 'music', name: 'Music');
  @override
  final ops = {Op.stream};

  @override
  Future<m.AudioStream> stream(String id, {String quality = 'high'}) async =>
      m.AudioStream(url: 'file:///music/$id.flac', type: 'flac');
}

class _Engine implements PlaybackEngine {
  final eqs = <EqSettings>[];
  @override
  void Function(Duration)? onPosition, onDuration;
  @override
  void Function(bool)? onPlaying;
  @override
  void Function()? onCompleted;
  @override
  void Function(int)? onInterrupted;
  @override
  void Function(String)? onError;
  @override
  void Function(String key)? onAdvanced;
  @override
  String? queuedKey;
  @override
  void Function()? onAudioDevicesChanged;
  @override
  Duration get duration => Duration.zero;

  @override
  Future<void> open(
    m.AudioStream s, {
    required String key,
    bool play = true,
    Duration? start,
    String rg = 'no',
    double gainDb = 0,
  }) async {}
  @override
  Future<void> queueNext(
    m.AudioStream s, {
    required String key,
    String rg = 'no',
    double gainDb = 0,
  }) async {}
  @override
  Future<void> dropQueued() async {}
  @override
  Future<void> setReplayGain(String rg, double gainDb) async {}
  @override
  Future<void> setEq(EqSettings s) async => eqs.add(s);
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> seek(Duration d) async {}
  @override
  Future<Duration> readDuration() async => duration;
  @override
  Future<void> setVolume(double v) async {}
  @override
  Future<void> setFade(double f) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<List<({String id, String name})>> audioDevices() async =>
      const <({String id, String name})>[];
  @override
  Future<void> setAudioDevice(String deviceId) async {}
}

File _f(String name) => File(p.join(AppState.supportDir(), name));

void _clean() {
  final dir = Directory(AppState.supportDir());
  if (!dir.existsSync()) return;
  for (final name in [
    'prefs.json',
    'liked.json',
    'playlog.json',
    'playlists.json',
  ]) {
    final f = File(p.join(dir.path, name));
    if (f.existsSync()) f.deleteSync();
  }
  for (final sub in ['backup', 'plugin-data', 'playlist-covers']) {
    final d = Directory(p.join(dir.path, sub));
    if (d.existsSync()) d.deleteSync(recursive: true);
  }
}

void _writeJson(String name, Object? value) {
  final f = _f(name)..parent.createSync(recursive: true);
  f.writeAsStringSync(jsonEncode(value));
}

Map<String, List<int>> _members(List<int> zipBytes) {
  final a = ZipDecoder().decodeBytes(zipBytes);
  return {
    for (final f in a.files)
      if (f.isFile) f.name: f.content,
  };
}

List<int> _tamperZip(List<int> zipBytes, void Function(Map<String, List<int>>) edit) {
  final members = _members(zipBytes);
  edit(members);
  final archive = Archive();
  for (final e in members.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(_clean);
  tearDown(_clean);

  test('fresh-dir export parses, validates hashes and restores stores', () async {
    final srcDir = Directory.systemTemp.createTempSync('ypm_backup_src_');
    addTearDown(() {
      if (srcDir.existsSync()) srcDir.deleteSync(recursive: true);
    });
    void write(String name, Object value) => File(p.join(srcDir.path, name))
        .writeAsStringSync(jsonEncode(value));
    write('prefs.json', {
      'theme': 'sageCream',
      'lang': 'ja',
      'musicFolders': <String>[],
      'benign': 'kept',
    });
    write('liked.json', {
      'version': 1,
      'keys': ['local:/a'],
    });
    write('playlog.json', {
      'version': 1,
      'events': [
        {
          'ts': 1000,
          'key': 'local:/a',
          'title': 'Song A',
          'artist': 'Artist',
          'album': 'Album',
          'source': 'local',
          'durationSec': 100.0,
          'listenedSec': 50.0,
        },
      ],
    });
    write('playlists.json', {
      'version': 1,
      'playlists': [
        {
          'id': 'p1',
          'title': 'Trip',
          'trackKeys': ['local:/a'],
          'pinned': false,
          'coverFile': null,
          'sortOverride': null,
          'createdAt': 42,
        },
      ],
    });

    final bytes = buildBackupZip(srcDir.path, now: DateTime(2026, 5, 6));
    final parsed = parseBackupBytes(bytes);
    expect(parsed.prefs['theme'], 'sageCream');

    final app = AppState();
    addTearDown(app.dispose);
    await app.restoreBackupBytes(bytes, now: DateTime(2026, 5, 6, 7, 8, 9));

    expect(app.liked, {'local:/a'});
    expect(app.playEvents, hasLength(1));
    expect(app.playEvents.single.title, 'Song A');
    expect(app.playEvents.single.listenedSec, 50);
    expect(app.localPlaylists, hasLength(1));
    expect(app.localPlaylists.single.title, 'Trip');
    expect(app.theme, AppTheme.sageCream);
    expect(app.lang, 'ja');
    expect((jsonDecode(_f('prefs.json').readAsStringSync()) as Map)['benign'], 'kept');

    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.liked, {'local:/a'});
    expect(restarted.playEvents, hasLength(1));
    expect(restarted.localPlaylists.single.title, 'Trip');
    expect(restarted.theme, AppTheme.sageCream);
  });

  test('credentials and plugin settings never appear in the zip bytes', () {
    _writeJson('prefs.json', {
      'theme': 'default',
      'mcp': {
        'enabled': false,
        'port': 18888,
        'requireAuth': true,
        'token': 'SECRET-TOKEN-XYZ',
      },
      'password': 'pw-secret',
      'myPasswd': 'passwd-secret',
      'someSecret': 'secret-val',
      'apiKey': 'apikey-val',
      'api_key': 'api-key-val',
      'authorization': 'auth-val',
      'credentials': {'a': 'cred-val'},
      'cookie': 'cookie-val',
      'benign': 'visible',
    });
    final pluginSettings = File(
      p.join(AppState.supportDir(), 'plugin-data', 'foo', 'settings.json'),
    )..parent.createSync(recursive: true);
    pluginSettings.writeAsStringSync(
      jsonEncode({'apiKey': 'PLUGIN-SECRET-VALUE'}),
    );

    final zip = buildBackupZip(AppState.supportDir());
    final members = _members(zip);
    expect(members.keys, containsAll(backupStoreFiles));
    expect(members.keys, contains('manifest.json'));
    expect(members.keys.any((k) => k.contains('plugin-data')), isFalse);
    expect(members.keys.any((k) => k.endsWith('settings.json')), isFalse);

    final allBytes = utf8.decode(
      [for (final b in members.values) ...b]..toList(),
      allowMalformed: true,
    );
    for (final secret in [
      'SECRET-TOKEN-XYZ',
      'pw-secret',
      'passwd-secret',
      'secret-val',
      'apikey-val',
      'api-key-val',
      'auth-val',
      'cred-val',
      'cookie-val',
      'PLUGIN-SECRET-VALUE',
    ]) {
      expect(allBytes, isNot(contains(secret)), reason: secret);
    }
    final prefsExport =
        jsonDecode(utf8.decode(members['prefs-export.json']!)) as Map;
    final prefs = prefsExport['prefs'] as Map;
    expect(prefs['benign'], 'visible');
    expect((prefs['mcp'] as Map)['port'], 18888);
    expect((prefs['mcp'] as Map).containsKey('token'), isFalse);
    expect(prefs.keys, isNot(contains('password')));
    expect(prefs.keys, isNot(contains('credentials')));
  });

  test('live restore reverts theme/new key, retains token, reloads stores + side effects', () async {
    _writeJson('prefs.json', {
      'theme': 'default',
      'lang': 'en',
      'mcp': {
        'enabled': false,
        'port': 18888,
        'token': 'KEEP-THIS-TOKEN',
      },
      'musicFolders': <String>[],
      'eq': {
        'enabled': true,
        'preset': 'custom',
        'custom': [1, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      },
      'benign': 'from-backup',
    });
    _writeJson('liked.json', {
      'version': 1,
      'keys': ['local:/orig'],
    });
    _writeJson('playlog.json', {'version': 1, 'events': <Object?>[]});
    _writeJson('playlists.json', {'version': 1, 'playlists': <Object?>[]});

    final engine = _Engine();
    AppState.engineFactory = () => engine;
    addTearDown(() => AppState.engineFactory = AudioEngine.new);
    final app = AppState();
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      app.dispose();
    });
    app.sources.add(_Music());
    app.clearQueue();
    // Create the engine so EQ push can be observed.
    app.playList([
      Track.of(
        const m.Track(id: 's1', name: 'S', source: 'music', duration: 1000),
      ),
    ]);
    for (var i = 0; i < 30 && engine.eqs.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(engine.eqs, isNotEmpty);
    app.clearQueue();

    final backup = app.exportBackupBytes();

    // Mutate after export: theme sage, lang ja, extra key, extra stores.
    app.setTheme(AppTheme.sageCream);
    app.setLang('ja');
    final prefsNow = (jsonDecode(_f('prefs.json').readAsStringSync()) as Map)
        .cast<String, Object?>();
    prefsNow['addedAfterExport'] = 'must-disappear';
    _writeJson('prefs.json', prefsNow);
    app.liked.add('local:/added');
    _writeJson('liked.json', {
      'version': 1,
      'keys': ['local:/added'],
    });
    app.createLocalPlaylist('After Export');
    app.applyTheme();

    var applied = 0;
    app.audioDeviceApplier = () async => applied++;

    final beforeEqs = engine.eqs.length;
    await app.restoreBackupBytes(
      backup,
      now: DateTime(2026, 1, 2, 3, 4, 5),
    );

    // Side-effect appliers + live prefs reload.
    expect(applied, 1);
    expect(app.theme, AppTheme.defaultTheme);
    expect(identical(P, Palette.darkPalette), isTrue);
    expect(app.lang, 'en');
    expect(app.eq.gains.first, 1);
    expect(engine.eqs.length, greaterThan(beforeEqs));
    expect(engine.eqs.last.gains.first, 1);
    expect(app.mcpConfig.port, 18888);

    // Stores reloaded in-place.
    expect(app.liked, {'local:/orig'});
    expect(app.localPlaylists, isEmpty);

    // Prefs overlay: non-denylisted reverts/disappears; token survives.
    final prefs = jsonDecode(_f('prefs.json').readAsStringSync()) as Map;
    expect(prefs['theme'], 'default');
    expect(prefs['lang'], 'en');
    expect(prefs['benign'], 'from-backup');
    expect(prefs.containsKey('addedAfterExport'), isFalse);
    expect((prefs['mcp'] as Map)['enabled'], isFalse);
    expect((prefs['mcp'] as Map)['port'], 18888);
    expect((prefs['mcp'] as Map)['token'], 'KEEP-THIS-TOKEN');

    // Pre-restore snapshot zip was written with the mutated pre-restore state.
    final preRestore = File(
      p.join(
        AppState.supportDir(),
        'backup',
        'pre-restore-20260102-030405.zip',
      ),
    );
    expect(preRestore.existsSync(), isTrue);
    final pre = parseBackupBytes(preRestore.readAsBytesSync());
    expect(pre.prefs['theme'], 'sageCream');
    expect(pre.prefs['addedAfterExport'], 'must-disappear');
    expect((pre.prefs['mcp'] as Map).containsKey('token'), isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 20));
  });

  test('corrupt and hash-mismatched backups are rejected with zero writes', () async {
    _writeJson('prefs.json', {'theme': 'default', 'lang': 'en'});
    _writeJson('liked.json', {
      'version': 1,
      'keys': ['local:/keep'],
    });
    _writeJson('playlog.json', {'version': 1, 'events': <Object?>[]});
    _writeJson('playlists.json', {'version': 1, 'playlists': <Object?>[]});
    final app = AppState();
    addTearDown(app.dispose);
    final good = app.exportBackupBytes();

    final beforePrefs = _f('prefs.json').readAsBytesSync();
    final beforeLiked = _f('liked.json').readAsBytesSync();
    final beforePlaylog = _f('playlog.json').readAsBytesSync();
    final beforePlaylists = _f('playlists.json').readAsBytesSync();

    await expectLater(
      app.restoreBackupBytes([1, 2, 3, 4]),
      throwsA(isA<BackupException>()),
    );
    final tampered = _tamperZip(good, (members) {
      members['liked.json'] = utf8.encode(jsonEncode({'version': 1, 'keys': ['x']}));
    });
    await expectLater(
      app.restoreBackupBytes(tampered),
      throwsA(isA<BackupException>()),
    );
    // Unsupported schema version (valid hashes, bad version).
    final badVersion = _tamperZip(good, (members) {
      final modified = utf8.encode(
        jsonEncode({'version': 2, 'keys': <String>[]}),
      );
      members['liked.json'] = modified;
      final manifest =
          jsonDecode(utf8.decode(members['manifest.json']!)) as Map;
      final hash = sha256.convert(modified).toString();
      (manifest['files'] as Map)['liked.json'] = hash;
      members['manifest.json'] = utf8.encode(jsonEncode(manifest));
    });
    await expectLater(
      app.restoreBackupBytes(badVersion),
      throwsA(isA<BackupException>()),
    );

    expect(_f('prefs.json').readAsBytesSync(), beforePrefs);
    expect(_f('liked.json').readAsBytesSync(), beforeLiked);
    expect(_f('playlog.json').readAsBytesSync(), beforePlaylog);
    expect(_f('playlists.json').readAsBytesSync(), beforePlaylists);
    // Rejected backups do not create a pre-restore snapshot.
    expect(
      Directory(p.join(AppState.supportDir(), 'backup')).existsSync(),
      isFalse,
    );
    expect(app.liked, {'local:/keep'});
  });

  test('overlay preserves nested credential keys even if snapshot drops parent map', () {
    final current = <String, Object?>{
      'mcp': {'token': 'T', 'port': 1},
      'password': 'p',
      'x': 1,
    };
    final out = overlayRestoredPrefs(current, const {
      'theme': 'default',
    });
    expect(out['theme'], 'default');
    expect(out.containsKey('x'), isFalse);
    expect(out['password'], 'p');
    expect(out['mcp'], {'token': 'T'});
  });
}
