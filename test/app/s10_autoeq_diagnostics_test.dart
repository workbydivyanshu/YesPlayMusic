import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart' show MediaQueryData;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/l10n/l10n.dart';
import 'package:yesplaymusic/log.dart';
import 'package:yesplaymusic/motion.dart';
import 'package:yesplaymusic/music/autoeq.dart';
import 'package:yesplaymusic/music/eq.dart';
import 'package:yesplaymusic/music/local/local_source.dart';
import 'package:yesplaymusic/music/models.dart' as m;
import 'package:yesplaymusic/state.dart';
import 'package:yesplaymusic/ui/misc.dart' show toast;
import 'package:yesplaymusic/version.dart';

import '../music/local_source_test.dart' show wav;

void _clean() {
  final dir = Directory(AppState.supportDir());
  if (!dir.existsSync()) return;
  for (final e in dir.listSync()) {
    final n = p.basename(e.path);
    if (n == 'prefs.json' ||
        n == 'liked.json' ||
        n == 'playlog.json' ||
        n == 'playlists.json' ||
        n.startsWith('prefs.json.tmp')) {
      try {
        e.deleteSync(recursive: true);
      } catch (_) {}
    }
  }
}

Future<void> _settleLibrary(AppState app) async {
  final lib = app.library;
  if (lib == null) return;
  for (var i = 0; i < 100; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (!lib.loading.contains('tracks')) return;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _clean();
    toast.value = null;
  });
  tearDown(_clean);

  test('AutoEQ index parser handles names, encoded paths and sources', () {
    final raw = File('test/music/fixtures/autoeq_index.md').readAsStringSync();
    final list = parseAutoEqIndex(raw);
    expect(list, hasLength(2));
    expect(list.first.name, 'Sample Headphone');
    expect(list.first.path, 'oratory1990/over-ear/Sample%20Headphone');
    expect(list.first.source, 'oratory1990');
    expect(
      list.first.url,
      'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/'
      'oratory1990/over-ear/Sample%20Headphone/Sample%20Headphone%20ParametricEQ.txt',
    );
    expect(list[1].source, 'crinacle on 711');
  });

  test(
    'ParametricEQ parser ignores shelves/preamp and maps PK to 10 bands',
    () {
      final raw = File('test/music/fixtures/autoeq_parametric.txt')
          .readAsStringSync();
      final filters = parseAutoEqParametric(raw);
      expect(filters, hasLength(8));
      expect(filters.every((f) => f.freq > 0), isTrue);
      final bands = mapAutoEqToBands(filters);
      expect(bands, hasLength(eqBands.length));
      expect(bands[2], closeTo(-2.7, 0.001));
      expect(bands[4], closeTo(0.7, 0.001));
      expect(bands[5], closeTo(-1.2, 0.001));
      expect(bands[6], closeTo(0.9, 0.001));
      expect(
        bands[7],
        closeTo(-3.0, 0.001),
      ); // 3158 & 5433 collide in 4000 band
      expect(bands[8], closeTo(5.5, 0.001)); // 8445 & 6639 collide in 8000 band

      final clamped = mapAutoEqToBands(const [
        AutoEqFilter(freq: 100, gain: 20, q: 1),
        AutoEqFilter(freq: 105, gain: 5, q: 1),
        AutoEqFilter(freq: 8000, gain: -40, q: 1),
      ]);
      expect(clamped[2], 12.0);
      expect(clamped[8], -12.0);
    },
  );

  test(
    'applyAutoEqProfile writes custom EQ + pref; clear restores flat',
    () async {
      final app = AppState();
      addTearDown(app.dispose);
      final raw = File('test/music/fixtures/autoeq_parametric.txt')
          .readAsStringSync();
      final profile = parseAutoEqIndex(
        File('test/music/fixtures/autoeq_index.md').readAsStringSync(),
      ).first;
      final ok = await app.applyAutoEqProfile(
        profile,
        httpGet: (url) async => raw,
      );
      expect(ok, isTrue);
      expect(app.autoEqProfile, 'Sample Headphone');
      expect(app.eq.preset, EqPreset.custom);
      expect(app.eq.enabled, isTrue);
      expect(app.eq.gains[8], closeTo(5.5, 0.001));
      expect(
        (jsonDecode(
          File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
        ) as Map)['autoeqProfile'],
        'Sample Headphone',
      );

      app.clearAutoEq();
      expect(app.autoEqProfile, '');
      expect(app.eq.preset, EqPreset.flat);
      expect(app.eq.gains.every((g) => g == 0), isTrue);
      expect(
        (jsonDecode(
          File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
        ) as Map)['autoeqProfile'],
        '',
      );

      // Fetch failure leaves EQ unchanged.
      app.setEq(
        const EqSettings(enabled: true, custom: [1, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
      );
      final before = List<double>.of(app.eq.gains);
      expect(
        await app.applyAutoEqProfile(profile, httpGet: (url) async => null),
        isFalse,
      );
      expect(app.eq.gains, before);
      expect(toast.value, L.autoEqFetchFailed);

      expect(
        await app.applyAutoEqProfile(
          profile,
          httpGet: (url) async => 'Preamp: 0 dB',
        ),
        isFalse,
      );
      expect(toast.value, L.autoEqInvalid);
      expect(app.eq.gains, before);
    },
  );

  test('diagnostics bundle members, scrub denylist, no plugin settings, plugin snapshot', () async {
    final logDir = p.join(AppState.supportDir(), 'logs');
    AppLog.init(logDir);
    addTearDown(AppLog.close);
    AppLog.write('I', 'diagnostic-log-marker');
    final logText = AppLog.readTail();
    expect(logText, contains('diagnostic-log-marker'));

    final prefs = File(p.join(AppState.supportDir(), 'prefs.json'));
    prefs.writeAsStringSync(
      jsonEncode({
        'theme': 'default',
        'mcp': {'enabled': false, 'token': 'SUPER-SECRET'},
        'password': 'pw',
        'benign': 'ok',
      }),
    );
    final pluginSettings = File(
      p.join(AppState.supportDir(), 'plugin-data', 'p', 'settings.json'),
    )..parent.createSync(recursive: true);
    pluginSettings.writeAsStringSync('{"apiKey":"PLUGIN-KEY"}');

    final app = AppState();
    addTearDown(app.dispose);
    final bytes = app.exportDiagnosticsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    final members = {
      for (final f in archive.files)
        if (f.isFile) f.name: f.content,
    };
    expect(
      members.keys,
      containsAll(['logs.txt', 'prefs-scrubbed.json', 'system.txt']),
    );
    expect(members.keys.any((k) => k.contains('settings.json')), isFalse);
    expect(members.keys.any((k) => k.contains('plugin-data')), isFalse);
    final logs = utf8.decode(members['logs.txt']!);
    expect(logs, contains('diagnostic-log-marker'));
    final scrubbed = utf8.decode(members['prefs-scrubbed.json']!);
    expect(scrubbed, contains('"benign":"ok"'));
    expect(scrubbed, isNot(contains('SUPER-SECRET')));
    expect(scrubbed, isNot(contains('password')));
    expect(scrubbed, isNot(contains('PLUGIN-KEY')));
    final system = utf8.decode(members['system.txt']!);
    expect(system, contains('appVersion: $appVersion'));
    expect(system, contains('os: '));
    expect(system, contains('dart/flutter: '));
    // Plugin diagnostics snapshot is included when an entry exists.
    final plugin = File(p.join(AppState.pluginsDir(), 'p', 'plugin.json'))
      ..parent.createSync(recursive: true);
    plugin.writeAsStringSync(
      jsonEncode({
        'id': 'p',
        'name': 'P',
        'version': '1.0.0',
        'main': 'index.js',
      }),
    );
    File(p.join(plugin.parent.path, 'index.js'))
        .writeAsStringSync('export function search() {}');
    final diag = app.pluginDiagnostics(plugin.parent.path);
    diag.lifecycle('loaded', 'Loaded');
    final bytes2 = app.exportDiagnosticsBytes();
    final archive2 = ZipDecoder().decodeBytes(bytes2);
    final pluginsTxt = utf8.decode(
      archive2.files.firstWhere((f) => f.name == 'plugins.txt').content,
    );
    expect(pluginsTxt, contains('lifecycle/loaded'));
    expect(pluginsTxt, isNot(contains('apiKey')));
    try {
      plugin.parent.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('excluded folders are skipped by scanner; hidden tracks filter library but not playlist resolution', () async {
    final root = Directory.systemTemp.createTempSync('ypm_excl_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    wav(
      p.join(root.path, 'Keep', 'keep.wav'),
      info: {'INAM': 'Keep Song', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    wav(
      p.join(root.path, 'Drop', 'drop.wav'),
      info: {'INAM': 'Drop Song', 'IART': 'Artist', 'IPRD': 'Album'},
    );
    final excludedPath = p.join(root.path, 'Drop');
    final cacheDir = p.join(root.path, '.cache');
    final src = LocalSource(
      folders: [root.path],
      cacheDir: cacheDir,
      excludedFolders: [excludedPath],
    );
    await src.scan();
    expect(src.entries.map((e) => p.basename(e.path)).toList(), ['keep.wav']);

    final app = AppState();
    addTearDown(app.dispose);
    await app.loadLibrary(folders: [root.path]);
    expect(app.excludedFolders, isEmpty);
    expect(app.local!.entries.map((e) => p.basename(e.path)).toSet(), {
      'keep.wav',
      'drop.wav',
    });

    // Exclude a folder through state; surfaces hide it and the next scan skips it.
    await app.setFolderExcluded(excludedPath, true);
    expect(app.excludedFolders, contains(p.normalize(excludedPath)));
    await _settleLibrary(app);
    expect(app.library!.tracks.single.title, 'Keep Song');
    await app.loadLibrary(folders: [root.path]);
    expect(app.local!.entries.map((e) => p.basename(e.path)).toList(), [
      'keep.wav',
    ]);
    final prefs = jsonDecode(
      File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
    ) as Map;
    expect(prefs['excludedFolders'], contains(p.normalize(excludedPath)));
    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.isFolderExcluded(excludedPath), isTrue);

    // Hide a track: removed from library surfaces, still resolvable in playlists.
    await _settleLibrary(app);
    final track = app.library!.tracks.single;
    final pl = app.createLocalPlaylist('Keep List', trackKeys: [track.key]);
    app.hideTrack(track);
    expect(app.hiddenTracks, contains(track.key));
    app.reloadLibrary();
    await _settleLibrary(app);
    final lib = app.library!;
    expect(lib.tracks, isEmpty);
    expect(lib.albums, isEmpty);
    final local = app.local!;
    expect(local.albums, isEmpty);
    expect((await local.search('Keep', m.SearchKind.tracks)).tracks, isEmpty);
    expect((await local.library(m.SearchKind.albums)).albums, isEmpty);
    expect((await local.library(m.SearchKind.artists)).artists, isEmpty);
    expect(app.localPlaylistTracks(pl), hasLength(1));
    expect(app.localPlaylistTracks(pl).single.title, 'Keep Song');

    app.unhideTrack(track.key);
    app.reloadLibrary();
    await _settleLibrary(app);
    expect(app.library!.tracks.single.key, track.key);
    expect(app.hiddenTrackLabel(track.key), 'Keep Song');

    // Restoring the folder and rescanning brings it back.
    await app.setFolderExcluded(excludedPath, false);
    expect(app.excludedFolders, isEmpty);
    await app.loadLibrary(folders: [root.path]);
    expect(app.local!.entries.map((e) => p.basename(e.path)).toSet(), {
      'keep.wav',
      'drop.wav',
    });
  });

  test('reduce motion pref combines with OS setting', () {
    final app = AppState();
    addTearDown(app.dispose);
    expect(app.reduceMotion, isFalse);
    app.setReduceMotion(true);
    final restarted = AppState();
    addTearDown(restarted.dispose);
    expect(restarted.reduceMotion, isTrue);
    expect(
      (jsonDecode(
        File('${AppState.supportDir()}/prefs.json').readAsStringSync(),
      ) as Map)['reduceMotion'],
      true,
    );
    // withReduceMotion is tested in widget test file; check pure data here.
    final osOff = MediaQueryData(disableAnimations: false);
    expect(withReduceMotion(osOff, false).disableAnimations, isFalse);
    expect(withReduceMotion(osOff, true).disableAnimations, isTrue);
    final osOn = MediaQueryData(disableAnimations: true);
    expect(withReduceMotion(osOn, false).disableAnimations, isTrue);
  });
}
