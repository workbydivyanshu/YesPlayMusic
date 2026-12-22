import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/lyrics/provider_lyrics.dart';
import 'package:yesplaymusic/music/lrc.dart' as lrc;

void main() {
  group('parseProviderLyrics text', () {
    test('plain text becomes untimed trimmed lines', () {
      final l = parseProviderLyrics('text', '  one  \n\ntwo\n three ');
      expect(l, isNotNull);
      expect(l!.untimed, isTrue);
      expect(l.lines.map((x) => x.text), ['one', 'two', 'three']);
      expect(l.lines.every((x) => x.start == 0), isTrue);
    });

    test('plain alias, BOM, unknown and empty formats', () {
      expect(parseProviderLyrics('Plain', 'a')!.untimed, isTrue);
      expect(parseProviderLyrics('text', '\uFEFFa')!.lines.single.text, 'a');
      expect(parseProviderLyrics('srt', 'a'), isNull);
      expect(parseProviderLyrics('text', '  \n '), isNull);
      expect(parseProviderLyrics('text', ''), isNull);
    });

    test('size and line bounds reject oversized payloads', () {
      expect(parseProviderLyrics('text', 'x' * (300 * 1024)), isNull);
      final many = [for (var i = 0; i < 2049; i++) 'line $i'].join('\n');
      expect(parseProviderLyrics('text', many), isNull);
      final atLimit = [for (var i = 0; i < 2048; i++) 'line $i'].join('\n');
      expect(parseProviderLyrics('text', atLimit), isNotNull);
    });
  });

  group('parseProviderLyrics lrc/elrc', () {
    test('valid lrc passes through with translation', () {
      final l = parseProviderLyrics(
        'lrc',
        '[00:01.00]hello\n[00:03.00]world',
        translation: '[00:01.00]你好\n[00:03.00]世界',
      );
      expect(l, isNotNull);
      expect(l!.untimed, isFalse);
      final lines = lrc.lyricLines(l);
      expect(lines.map((x) => x.text), ['hello', 'world']);
      expect(lines.first.translation, '你好');
    });

    test('row length and stamp bounds reject', () {
      expect(parseProviderLyrics('lrc', '[00:01.00]${'x' * 8200}'), isNull);
      final nineStamps = '[00:01.00]' * 9;
      expect(parseProviderLyrics('lrc', '${nineStamps}x'), isNull);
      final eightStamps = '[00:01.00]' * 8;
      expect(parseProviderLyrics('lrc', '${eightStamps}x'), isNotNull);
    });

    test('lrc with no timed text lines is a miss', () {
      expect(parseProviderLyrics('lrc', '[ti:Title]\n[ar:Artist]'), isNull);
      expect(parseProviderLyrics('elrc', ''), isNull);
    });
  });

  group('parseProviderLyrics yrc/qrc', () {
    test('yrc prefix word stamps', () {
      final l = parseProviderLyrics(
        'yrc',
        '[1000,2000](1000,500)Hello (1500,500)World',
      );
      expect(l, isNotNull);
      final line = l!.lines.single;
      expect(line.text, 'Hello World');
      expect(line.start, 1000);
      expect(line.end, 3000);
      expect(line.words.map((w) => w.text), ['Hello ', 'World']);
      expect(line.words.map((w) => w.start), [1000, 1500]);
      expect(line.words.first.end, 1500);
    });

    test('qrc suffix word stamps', () {
      final l = parseProviderLyrics(
        'qrc',
        '[1000,2000]Hello(1000,500) World(1500,500)',
      );
      expect(l, isNotNull);
      final line = l!.lines.single;
      expect(line.text, 'Hello World');
      expect(line.words.map((w) => w.text), ['Hello', ' World']);
    });

    test('karaoke rejects malformed rows', () {
      // No word marks.
      expect(parseProviderLyrics('yrc', '[1000,2000]Hello'), isNull);
      // Word before the first mark (yrc).
      expect(
        parseProviderLyrics('yrc', '[1000,2000]xx(1000,500)Hello'),
        isNull,
      );
      // Word starting before the line.
      expect(parseProviderLyrics('yrc', '[1000,2000](500,500)Hello'), isNull);
      // Decreasing word starts.
      expect(
        parseProviderLyrics('qrc', '[1000,2000]A(1500,100)B(1200,100)'),
        isNull,
      );
      // Trailing text after the last suffix mark.
      expect(
        parseProviderLyrics('qrc', '[1000,2000]Hello(1000,500)tail'),
        isNull,
      );
      // Untagged garbage row.
      expect(parseProviderLyrics('yrc', 'hello'), isNull);
    });

    test('qrc rejects XML wrappers', () {
      expect(
        parseProviderLyrics('qrc', '<tt><p begin="0s">x</p></tt>'),
        isNull,
      );
    });
  });

  group('parseProviderLyrics ttml', () {
    const sample = '''<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"><body><div>
<p begin="0s" end="2s"><span begin="0s" end="1s">Hello</span><span begin="1s" end="2s">World</span></p>
<p begin="00:00:03.000" dur="2s">Second &amp; line</p>
</div></body></tt>''';

    test('clock and offset times with spans', () {
      final l = parseProviderLyrics('ttml', sample);
      expect(l, isNotNull);
      expect(l!.lines, hasLength(2));
      final first = l.lines[0];
      expect(first.start, 0);
      expect(first.end, 2000);
      expect(first.text, 'HelloWorld');
      expect(first.words.map((w) => w.text), ['Hello', 'World']);
      expect(first.words.map((w) => w.start), [0, 1000]);
      final second = l.lines[1];
      expect(second.start, 3000);
      expect(second.end, 5000);
      expect(second.text, 'Second & line');
    });

    test('relative span offsets inherit the paragraph begin', () {
      final l = parseProviderLyrics(
        'ttml',
        '<tt><body><p begin="1s"><span begin="500ms" end="1500ms">x</span></p></body></tt>',
      );
      expect(l, isNotNull);
      expect(l!.lines.single.words.single.start, 1500);
      expect(l.lines.single.words.single.end, 2500);
    });

    test('rejects frame clocks, DTD, bad timeBase, deep nesting and untimed paragraphs', () {
      expect(
        parseProviderLyrics(
          'ttml',
          '<tt><body><p begin="00:00:01:00">x</p></body></tt>',
        ),
        isNull,
      );
      expect(
        parseProviderLyrics(
          'ttml',
          '<!DOCTYPE tt><tt><body><p begin="0s">x</p></body></tt>',
        ),
        isNull,
      );
      expect(
        parseProviderLyrics(
          'ttml',
          '<tt timeBase="smpte"><body><p begin="0s">x</p></body></tt>',
        ),
        isNull,
      );
      final deep =
          '<tt>${'<div>' * 33}<p begin="0s">x</p>${'</div>' * 33}</tt>';
      expect(parseProviderLyrics('ttml', deep), isNull);
      expect(
        parseProviderLyrics('ttml', '<tt><body><p>x</p></body></tt>'),
        isNull,
      );
      expect(parseProviderLyrics('ttml', 'not xml at all'), isNull);
    });
  });

  group('parseLookupLyricsResult', () {
    test('format form delegates to the format parser', () {
      final l = parseLookupLyricsResult({'format': 'text', 'text': 'one\ntwo'});
      expect(l!.untimed, isTrue);
      expect(l.lines, hasLength(2));
    });

    test('lines form validates times and monotonic starts', () {
      final ok = parseLookupLyricsResult({
        'lines': [
          {
            'start': 1000,
            'end': 2000,
            'text': 'a',
            'words': [
              {'start': 1000, 'end': 1500, 'text': 'a'},
            ],
          },
          {'start': 2000, 'text': 'b'},
        ],
      });
      expect(ok, isNotNull);
      expect(ok!.lines, hasLength(2));

      expect(
        parseLookupLyricsResult({
          'lines': [
            {'start': 1.5, 'text': 'a'},
          ],
        }),
        isNull,
      );
      expect(
        parseLookupLyricsResult({
          'lines': [
            {'start': 2000, 'text': 'a'},
            {'start': 1000, 'text': 'b'},
          ],
        }),
        isNull,
      );
      expect(
        parseLookupLyricsResult({
          'lines': [
            {'start': -1, 'text': 'a'},
          ],
        }),
        isNull,
      );
    });

    test('lrc form and oversized structured results', () {
      final l = parseLookupLyricsResult({
        'lrc': '[00:01.00]hello',
        'translation': '[00:01.00]你好',
      });
      expect(l, isNotNull);
      expect(lrc.lyricLines(l!).single.translation, '你好');

      expect(
        parseLookupLyricsResult({'format': 'text', 'text': 'x' * (300 * 1024)}),
        isNull,
      );
      expect(parseLookupLyricsResult({'bogus': true}), isNull);
      expect(parseLookupLyricsResult({'lines': []}), isNull);
    });
  });
}
