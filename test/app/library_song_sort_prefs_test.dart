import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yesplaymusic/data.dart';
import 'package:yesplaymusic/state.dart';

File _prefsFile() => File(p.join(AppState.supportDir(), 'prefs.json'));

Map<String, Object?> _readPrefs() {
  final f = _prefsFile();
  if (!f.existsSync()) return {};
  final v = jsonDecode(f.readAsStringSync());
  return v is Map<String, Object?> ? v : {};
}

void _writePrefs(Map<String, Object?> prefs) {
  _prefsFile()
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(jsonEncode(prefs));
}

void _clearPrefs() {
  final f = _prefsFile();
  if (f.existsSync()) f.deleteSync();
}

void _clearSortKeys() {
  final f = _prefsFile();
  if (!f.existsSync()) return;
  final prefs = _readPrefs()
    ..remove('songSort')
    ..remove('songSortDescending');
  if (prefs.isEmpty) {
    f.deleteSync();
  } else {
    f.writeAsStringSync(jsonEncode(prefs));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _clearPrefs();
  });
  tearDown(_clearSortKeys);

  test('defaults to added ascending when unconfigured or invalid', () {
    final app1 = AppState();
    addTearDown(app1.dispose);
    expect(app1.songSort, LibrarySongSort.added);
    expect(app1.songSortDescending, isFalse);

    _writePrefs({'songSort': 'unknown'});
    final app2 = AppState();
    addTearDown(app2.dispose);
    expect(app2.songSort, LibrarySongSort.added);
    expect(app2.songSortDescending, isFalse);

    _writePrefs({'songSort': 'added', 'songSortDescending': true});
    final app3 = AppState();
    addTearDown(app3.dispose);
    expect(app3.songSort, LibrarySongSort.added);
    expect(app3.songSortDescending, isFalse);

    _writePrefs({'songSortDescending': true});
    final app4 = AppState();
    addTearDown(app4.dispose);
    expect(app4.songSort, LibrarySongSort.added);
    expect(app4.songSortDescending, isFalse);

    _writePrefs({'songSort': 'title', 'songSortDescending': true});
    final app5 = AppState();
    addTearDown(app5.dispose);
    expect(app5.songSort, LibrarySongSort.title);
    expect(app5.songSortDescending, isTrue);
  });

  test('selectSongSort persists selection and direction across restart', () {
    final app1 = AppState();
    addTearDown(app1.dispose);
    app1.selectSongSort(LibrarySongSort.title);
    expect(app1.songSort, LibrarySongSort.title);
    expect(app1.songSortDescending, isFalse);
    expect(_readPrefs()['songSort'], 'title');
    expect(_readPrefs()['songSortDescending'], false);

    // Choosing the same alpha tab again flips direction.
    app1.selectSongSort(LibrarySongSort.title);
    expect(app1.songSortDescending, isTrue);
    expect(_readPrefs()['songSortDescending'], true);

    final app2 = AppState();
    addTearDown(app2.dispose);
    expect(app2.songSort, LibrarySongSort.title);
    expect(app2.songSortDescending, isTrue);

    // Switching alpha tab resets direction to ascending.
    app2.selectSongSort(LibrarySongSort.album);
    expect(app2.songSort, LibrarySongSort.album);
    expect(app2.songSortDescending, isFalse);

    // Added time can never be descending.
    app2.selectSongSort(LibrarySongSort.title);
    app2.selectSongSort(LibrarySongSort.title);
    expect(app2.songSortDescending, isTrue);
    app2.selectSongSort(LibrarySongSort.added);
    expect(app2.songSort, LibrarySongSort.added);
    expect(app2.songSortDescending, isFalse);
    expect(_readPrefs()['songSort'], 'added');
    expect(_readPrefs()['songSortDescending'], false);
  });

  test('selectSongSort notifies listeners once', () {
    final app = AppState();
    addTearDown(app.dispose);
    var calls = 0;
    app.addListener(() => calls++);
    app.selectSongSort(LibrarySongSort.artist);
    expect(calls, 1);
  });

  test('unrelated prefs keys survive sort writes', () {
    _writePrefs({'unrelated': 'keep', 'start': '/library/songs'});
    final app = AppState();
    addTearDown(app.dispose);
    app.selectSongSort(LibrarySongSort.artist);
    app.selectSongSort(LibrarySongSort.artist);
    final prefs = _readPrefs();
    expect(prefs['unrelated'], 'keep');
    expect(prefs['start'], '/library/songs');
    expect(prefs['songSort'], 'artist');
    expect(prefs['songSortDescending'], true);
  });
}
