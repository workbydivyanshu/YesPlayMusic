import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/music/player.dart';

HttpStreamWatchdog _watch(
  String url, {
  bool started = true,
  List<String> logs = const [],
}) {
  final w = HttpStreamWatchdog(url);
  if (started) w.notePosition(const Duration(seconds: 10));
  for (final text in logs) {
    w.noteLog('ffmpeg', text);
  }
  return w;
}

void main() {
  const early = (
    position: Duration(seconds: 10),
    duration: Duration(seconds: 100),
  );
  const nearEnd = (
    position: Duration(seconds: 99),
    duration: Duration(seconds: 100),
  );

  test('only progressive http(s) urls are watchable', () {
    expect(_watch('https://cdn.example.com/song.mp3').watchable, isTrue);
    expect(_watch('http://cdn.example.com/song').watchable, isTrue);
    expect(_watch('https://cdn.example.com/signed?token=x').watchable, isTrue);
    expect(_watch('file:///music/song.mp3').watchable, isFalse);
    expect(_watch('https://cdn.example.com/list.m3u8').watchable, isFalse);
    expect(_watch('https://cdn.example.com/list.mpd').watchable, isFalse);
    expect(_watch('https:///no-host.mp3').watchable, isFalse);
  });

  test('explicit short read within an early end is an interruption', () {
    final w = _watch(
      'https://cdn.example.com/song.mp3',
      logs: ['http: Stream ends prematurely at 12345, should be 99999'],
    );
    expect(w.shouldSettle(early.position, early.duration), isTrue);
    expect(w.isInterrupted(early.position, early.duration), isTrue);
  });

  test('short read needs playback started and a clearly early end', () {
    const log = ['http: Stream ends prematurely at 12345, should be 99999'];
    final notStarted = _watch('https://x/s.mp3', started: false, logs: log);
    expect(notStarted.isInterrupted(early.position, early.duration), isFalse);
    final natural = _watch('https://x/s.mp3', logs: log);
    expect(natural.isInterrupted(nearEnd.position, nearEnd.duration), isFalse);
    expect(
      natural.isInterrupted(const Duration(seconds: 10), Duration.zero),
      isFalse,
    );
  });

  test('non-short-read numbers and garbage logs are not interruptions', () {
    for (final text in [
      'http: Stream ends prematurely at 99999, should be 99999',
      'http: Stream ends prematurely at 100000, should be 99999',
      'http: Stream ends prematurely at 0, should be 99999',
      'http: Stream ends prematurely at 1, should be 18446744073709551615',
      'some other ffmpeg warning',
      'Stream ends prematurely at 1, should be 2',
    ]) {
      final w = _watch('https://x/s.mp3', logs: [text]);
      expect(
        w.isInterrupted(early.position, early.duration),
        isFalse,
        reason: text,
      );
    }
    final w = HttpStreamWatchdog('https://x/s.mp3');
    w.notePosition(const Duration(seconds: 10));
    w.noteLog('mpv', 'http: Stream ends prematurely at 1, should be 99999');
    expect(w.isInterrupted(early.position, early.duration), isFalse);
  });

  test('an HTTP rejection overrides a short read', () {
    final w = _watch(
      'https://x/s.mp3',
      logs: [
        'http: Stream ends prematurely at 12345, should be 99999',
        'https: HTTP error 403 Forbidden',
      ],
    );
    expect(w.isInterrupted(early.position, early.duration), isFalse);

    final rejectedOnly = _watch(
      'https://x/s.mp3',
      logs: ['http: HTTP error 404 Not Found'],
    );
    expect(rejectedOnly.shouldSettle(early.position, early.duration), isFalse);
  });

  test('a non-error HTTP status line is not a rejection', () {
    final w = _watch(
      'https://x/s.mp3',
      logs: [
        'http: HTTP error 200 OK',
        'http: Stream ends prematurely at 12345, should be 99999',
      ],
    );
    expect(w.isInterrupted(early.position, early.duration), isTrue);
  });

  test('settles before logs arrive, then decides once they land', () {
    final w = _watch('https://x/s.mp3');
    expect(w.shouldSettle(early.position, early.duration), isTrue);
    expect(w.isInterrupted(early.position, early.duration), isFalse);
    w.noteLog('ffmpeg', 'http: Stream ends prematurely at 5, should be 10');
    expect(w.isInterrupted(early.position, early.duration), isTrue);
  });
}
