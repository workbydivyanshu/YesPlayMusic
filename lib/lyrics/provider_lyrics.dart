// Standalone lyrics providers (lookupLyrics): explicitly tagged, bounded
// text only. Unknown and malformed formats are misses (null), never
// instructions to try more providers. Mirrors the upstream 3.2.0 profile:
// text/plain, lrc/elrc, yrc, qrc and a small TTML media-time subset.

import 'dart:convert';

import '../music/lrc.dart' as lrc;
import '../music/models.dart' as m;

const maxLyricsBytes = 256 << 10;
const maxLyricsLines = 2048;
const maxWordsPerLine = 1024;
const _maxRowBytes = 8192;
const _maxTimeMs = 7 * 24 * 3600 * 1000;

bool _validText(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c >= 0xD800 && c <= 0xDFFF) {
      if (c > 0xDBFF || i + 1 >= s.length) return false;
      final n = s.codeUnitAt(i + 1);
      if (n < 0xDC00 || n > 0xDFFF) return false;
      i++;
    }
  }
  return true;
}

int _countOf(String s, String ch) => ch.allMatches(s).length;

/// Parse explicitly tagged provider lyrics. Returns null on any bound,
/// format or shape violation (a miss, not an error).
m.Lyrics? parseProviderLyrics(
  String format,
  String text, {
  String translation = '',
}) {
  if (utf8.encode(text).length + utf8.encode(translation).length >
      maxLyricsBytes) {
    return null;
  }
  if (!_validText(text) || !_validText(translation)) return null;
  if (text.trim().isEmpty) return null;
  if (_countOf(text, '\n') > maxLyricsLines) return null;
  final body = text.startsWith('\uFEFF') ? text.substring(1) : text;

  m.Lyrics? l;
  switch (format.toLowerCase()) {
    case 'text':
    case 'plain':
      l = m.Lyrics(
        untimed: true,
        lines: [
          for (final s in body.split('\n'))
            if (s.trim().isNotEmpty) m.LyricLine(start: 0, text: s.trim()),
        ],
      );
    case 'lrc':
    case 'elrc':
      // LRC supports repeated line stamps; bound expanded work, not just input.
      for (final part in [body, translation]) {
        if (_countOf(part, '[') > maxLyricsLines ||
            _countOf(part, '\n') > maxLyricsLines) {
          return null;
        }
        for (final row in part.split('\n')) {
          if (utf8.encode(row).length > _maxRowBytes ||
              _countOf(row, '[') > 8) {
            return null;
          }
        }
      }
      l = m.Lyrics(lrc: body, translation: translation);
    case 'yrc':
      l = _karaoke(body, suffix: false);
    case 'qrc':
      l = _karaoke(body, suffix: true);
    case 'ttml':
      l = _timedXml(body);
    default:
      return null;
  }
  if (l == null) return null;
  final lines = l.lrc.isNotEmpty ? lrc.parseLrc(l.lrc) : l.lines;
  if (lines.length > maxLyricsLines) return null;
  if (!lines.any((line) => line.text.trim().isNotEmpty)) return null;
  return l;
}

final _karaokeLine = RegExp(r'^\[(\d{1,9}),(\d{1,9})\]');
final _karaokeWord = RegExp(r'\((\d{1,9}),(\d{1,9})(?:,\d+)?\)');

m.Lyrics? _karaoke(String text, {required bool suffix}) {
  final lines = <m.LyricLine>[];
  for (final rawRow in text.split('\n')) {
    final row = rawRow.trim();
    final head = _karaokeLine.firstMatch(row);
    if (head == null) {
      if (row.isNotEmpty && !row.startsWith('[')) return null;
      continue;
    }
    final start = int.parse(head.group(1)!);
    final lineEnd = start + int.parse(head.group(2)!);
    final body = row.substring(head.end);
    final marks = _karaokeWord.allMatches(body).toList();
    if (marks.isEmpty || marks.length > maxWordsPerLine) return null;
    final words = <m.LyricWord>[];
    final whole = StringBuffer();
    var prev = 0;
    for (var i = 0; i < marks.length; i++) {
      final v = marks[i];
      final String word;
      if (suffix) {
        word = body.substring(prev, v.start);
      } else {
        if (i == 0 && v.start != 0) return null;
        final end = i + 1 < marks.length ? marks[i + 1].start : body.length;
        word = body.substring(v.end, end);
      }
      final at = int.parse(v.group(1)!);
      if (at < start || (i > 0 && at < words[i - 1].start)) return null;
      words.add(
        m.LyricWord(start: at, end: at + int.parse(v.group(2)!), text: word),
      );
      whole.write(word);
      prev = v.end;
    }
    if (suffix && prev != body.length) return null;
    lines.add(
      m.LyricLine(
        start: start,
        end: lineEnd,
        text: whole.toString(),
        words: words,
      ),
    );
  }
  final indexed = [for (var i = 0; i < lines.length; i++) (i, lines[i])]
    ..sort((a, b) {
      final c = a.$2.start.compareTo(b.$2.start);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return m.Lyrics(lines: [for (final e in indexed) e.$2]);
}

// A deliberately small TTML media-time profile: clock times and h/m/s/ms
// offsets, nested relative timing, line and span intervals. No frame/tick
// clocks, external resources, document types or styling. Implemented with
// a tight hand-rolled tokenizer (no new dependency, no entity expansion
// beyond the five predefined/numeric references).
int? _clock(String s) {
  double seconds;
  if (s.contains(':')) {
    final p = s.split(':');
    if (p.length != 3) return null;
    seconds = 0;
    for (var i = 0; i < 3; i++) {
      final v = double.tryParse(p[i]);
      if (v == null ||
          !v.isFinite ||
          v < 0 ||
          (i > 0 && v >= 60) ||
          (i < 2 && v != v.truncateToDouble())) {
        return null;
      }
      seconds = seconds * 60 + v;
    }
  } else {
    String? unit;
    for (final u in const ['ms', 's', 'm', 'h']) {
      if (s.endsWith(u)) {
        unit = u;
        break;
      }
    }
    if (unit == null) return null;
    final n = double.tryParse(s.substring(0, s.length - unit.length));
    if (n == null || !n.isFinite) return null;
    seconds = n * const {'ms': 0.001, 's': 1.0, 'm': 60.0, 'h': 3600.0}[unit]!;
  }
  if (!seconds.isFinite || seconds < 0 || seconds > 7 * 24 * 3600) {
    return null;
  }
  return (seconds * 1000).round();
}

String? _decodeEntities(String t) {
  if (!t.contains('&')) return t;
  final buf = StringBuffer();
  var i = 0;
  void writeCode(int n) {
    buf.write(
      n < 0 || n > 0x10FFFF || (n >= 0xD800 && n <= 0xDFFF)
          ? '\uFFFD'
          : String.fromCharCode(n),
    );
  }

  while (i < t.length) {
    final amp = t.indexOf('&', i);
    if (amp < 0) {
      buf.write(t.substring(i));
      break;
    }
    buf.write(t.substring(i, amp));
    final semi = t.indexOf(';', amp);
    if (semi < 0 || semi - amp > 12) return null;
    final ent = t.substring(amp + 1, semi);
    switch (ent) {
      case 'amp':
        buf.write('&');
      case 'lt':
        buf.write('<');
      case 'gt':
        buf.write('>');
      case 'quot':
        buf.write('"');
      case 'apos':
        buf.write("'");
      default:
        if (ent.startsWith('#x') || ent.startsWith('#X')) {
          final n = int.tryParse(ent.substring(2), radix: 16);
          if (n == null) return null;
          writeCode(n);
        } else if (ent.startsWith('#')) {
          final n = int.tryParse(ent.substring(1));
          if (n == null) return null;
          writeCode(n);
        } else {
          return null;
        }
    }
    i = semi + 1;
  }
  return buf.toString();
}

class _Frame {
  _Frame(this.name, this.start, this.end, this.timed, this.word);
  final String name;
  int start, end;
  final bool timed;
  int word;
}

m.Lyrics? _timedXml(String text) {
  final stack = <_Frame>[];
  final out = <m.LyricLine>[];
  var root = false;
  var pStart = 0, pEnd = 0;
  List<m.LyricWord>? pWords;
  final paragraph = StringBuffer();

  bool onText(String t) {
    if (pWords == null) return true;
    paragraph.write(t);
    final w = stack.isEmpty ? -1 : stack.last.word;
    if (w >= 0) {
      final word = pWords![w];
      if (utf8.encode(word.text).length + utf8.encode(t).length >
          _maxRowBytes) {
        return false;
      }
      pWords![w] = m.LyricWord(
        start: word.start,
        end: word.end,
        text: word.text + t,
      );
    }
    return true;
  }

  bool closeFrame(_Frame f) {
    if (f.name != 'p') return true;
    if (pWords == null) return false;
    if (!f.timed && pWords!.isEmpty) return false;
    out.add(
      m.LyricLine(
        start: pStart,
        end: pEnd,
        text: paragraph.toString().trim(),
        words: pWords!,
      ),
    );
    pWords = null;
    return true;
  }

  var i = 0;
  while (i < text.length) {
    if (text[i] != '<') {
      final next = text.indexOf('<', i);
      final raw = next < 0 ? text.substring(i) : text.substring(i, next);
      final decoded = _decodeEntities(raw);
      if (decoded == null || !onText(decoded)) return null;
      i = next < 0 ? text.length : next;
      continue;
    }
    if (text.startsWith('<!--', i)) {
      final end = text.indexOf('-->', i + 4);
      if (end < 0) return null;
      i = end + 3;
      continue;
    }
    if (text.startsWith('<![CDATA[', i)) {
      final end = text.indexOf(']]>', i + 9);
      if (end < 0) return null;
      if (!onText(text.substring(i + 9, end))) return null;
      i = end + 3;
      continue;
    }
    if (text.startsWith('<?', i)) {
      final end = text.indexOf('?>', i + 2);
      if (end < 0) return null;
      i = end + 2;
      continue;
    }
    if (text.startsWith('<!', i)) return null; // DTD/directive
    if (text.startsWith('</', i)) {
      final end = text.indexOf('>', i + 2);
      if (end < 0 || stack.isEmpty) return null;
      final name = text.substring(i + 2, end).trim();
      final local = name.contains(':') ? name.split(':').last : name;
      final f = stack.removeLast();
      if (f.name != local) return null;
      if (!closeFrame(f)) return null;
      i = end + 1;
      continue;
    }
    // Start tag.
    var j = i + 1;
    final nameStart = j;
    while (j < text.length && !' \t\r\n/>'.contains(text[j])) {
      j++;
    }
    if (j == nameStart) return null;
    final rawName = text.substring(nameStart, j);
    final name = rawName.contains(':') ? rawName.split(':').last : rawName;
    final attrs = <String, String>{};
    var selfClose = false;
    var closed = false;
    while (j < text.length) {
      while (j < text.length && ' \t\r\n'.contains(text[j])) {
        j++;
      }
      if (j >= text.length) return null;
      if (text.startsWith('/>', j)) {
        selfClose = true;
        closed = true;
        j += 2;
        break;
      }
      if (text[j] == '>') {
        closed = true;
        j++;
        break;
      }
      final aStart = j;
      while (j < text.length &&
          text[j] != '=' &&
          !' \t\r\n/>'.contains(text[j])) {
        j++;
      }
      if (j == aStart) return null;
      final aName = text.substring(aStart, j);
      while (j < text.length && ' \t\r\n'.contains(text[j])) {
        j++;
      }
      if (j >= text.length || text[j] != '=') return null;
      j++;
      while (j < text.length && ' \t\r\n'.contains(text[j])) {
        j++;
      }
      if (j >= text.length || (text[j] != '"' && text[j] != "'")) return null;
      final quote = text[j++];
      final vStart = j;
      final vEnd = text.indexOf(quote, j);
      if (vEnd < 0) return null;
      final decoded = _decodeEntities(text.substring(vStart, vEnd));
      if (decoded == null) return null;
      attrs[aName.contains(':') ? aName.split(':').last : aName] = decoded;
      j = vEnd + 1;
    }
    if (!closed) return null;

    if (stack.length >= 32) return null;
    if (stack.isEmpty) {
      if (root || name != 'tt') return null;
      root = true;
    }
    var start = 0, end = 0, word = -1, timed = false;
    var parentTimed = false;
    if (stack.isNotEmpty) {
      final parent = stack.last;
      start = parent.start;
      end = parent.end;
      word = parent.word;
      timed = parent.timed;
      parentTimed = parent.timed;
    }
    int? dur;
    var explicit = false;
    for (final e in attrs.entries) {
      switch (e.key) {
        case 'timeContainer':
          if (e.value != 'par') return null;
        case 'timeBase':
          if (e.value != 'media') return null;
        case 'begin':
          final t = _clock(e.value);
          if (t == null) return null;
          start = (stack.isEmpty ? 0 : stack.last.start) + t;
          timed = true;
          explicit = true;
        case 'end':
          final t = _clock(e.value);
          if (t == null) return null;
          end = (stack.isEmpty ? 0 : stack.last.start) + t;
        case 'dur':
          final t = _clock(e.value);
          if (t == null) return null;
          dur = t;
      }
    }
    if (dur != null) end = start + dur;
    if (end != 0 && end < start) return null;
    final f = _Frame(name, start, end, timed, word);
    switch (name) {
      case 'p':
        if (pWords != null || out.length >= maxLyricsLines) return null;
        pStart = f.start;
        pEnd = f.end;
        pWords = <m.LyricWord>[];
        paragraph.clear();
      case 'span':
        if (pWords != null && explicit) {
          if (pWords!.length >= maxWordsPerLine) return null;
          f.word = pWords!.length;
          pWords!.add(m.LyricWord(start: f.start, end: f.end, text: ''));
          if (pWords!.length == 1 && !parentTimed) pStart = f.start;
        }
      case 'br':
        if (pWords != null) paragraph.write('\n');
    }
    stack.add(f);
    if (selfClose) {
      stack.removeLast();
      if (!closeFrame(f)) return null;
    }
    i = j;
  }
  if (!root || stack.isNotEmpty) return null;
  final indexed = [for (var k = 0; k < out.length; k++) (k, out[k])]
    ..sort((a, b) {
      final c = a.$2.start.compareTo(b.$2.start);
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
  return m.Lyrics(lines: [for (final e in indexed) e.$2]);
}

bool _providerTime(Map<String, Object?> j) {
  bool ok(Object? v, num min) =>
      v is num &&
      v.isFinite &&
      v >= min &&
      v <= _maxTimeMs &&
      v == v.truncateToDouble();
  if (!ok(j['start'], 0)) return false;
  if (j['end'] == null) return true;
  return ok(j['end'], j['start'] as num);
}

/// Validate a raw lookupLyrics result object and convert it. Null is a miss.
m.Lyrics? parseLookupLyricsResult(Map<String, Object?> j) {
  String str(Object? v) => v is String ? v : '';
  // Bound both structured and raw forms before any format expansion.
  try {
    if (utf8.encode(jsonEncode(j)).length > maxLyricsBytes) return null;
  } catch (_) {
    return null;
  }
  final format = str(j['format']);
  if (format.isNotEmpty) {
    return parseProviderLyrics(
      format,
      str(j['text']),
      translation: str(j['translation']),
    );
  }
  final rawLines = j['lines'];
  if (rawLines is List && rawLines.isNotEmpty) {
    if (rawLines.length > maxLyricsLines) return null;
    for (final v in rawLines) {
      if (v is! Map) return null;
      final line = v.cast<String, Object?>();
      if (!_providerTime(line)) return null;
      final w = line['words'];
      if (w != null) {
        if (w is! List || w.length > maxWordsPerLine) return null;
        for (final e in w) {
          if (e is! Map || !_providerTime(e.cast<String, Object?>())) {
            return null;
          }
        }
      }
    }
    final l = m.Lyrics.fromJson(j);
    for (var i = 0; i < l.lines.length; i++) {
      final line = l.lines[i];
      if (line.start < 0 ||
          (i > 0 && line.start < l.lines[i - 1].start) ||
          (line.end != 0 && line.end < line.start)) {
        return null;
      }
    }
    return l.lines.any((line) => line.text.trim().isNotEmpty) ? l : null;
  }
  return parseProviderLyrics(
    'lrc',
    str(j['lrc']),
    translation: str(j['translation']),
  );
}
