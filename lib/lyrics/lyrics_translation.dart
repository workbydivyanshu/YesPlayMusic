// Per-line lyric translation via MyMemory (opt-in, default OFF).
//
// Host live-probed during S9: https://api.mymemory.translated.net/get is the
// real API host. The pinned `langpair=auto|<target>` is rejected by the live
// API with responseStatus 403 ("'AUTO' IS AN INVALID SOURCE LANGUAGE"); the
// live API accepts `autodetect|<target>` (200), which is used instead.

import 'dart:async';

import '../data.dart';
import 'lyrics_providers.dart';

const myMemoryTranslateEndpoint =
    'https://api.mymemory.translated.net/get';

/// MyMemory target-language codes shown in the picker (system languages
/// subset with explicit codes).
const lyricsTranslationTargets = [
  'en',
  'zh-CN',
  'zh-TW',
  'ja',
  'ko',
  'de',
  'es',
  'fr',
  'ru',
  'pt',
  'it',
  'nl',
  'pl',
  'th',
  'tr',
  'vi',
  'id',
];

String lyricsTranslationCodeForAppLang(String appLangCode) =>
    switch (appLangCode) {
      'zh' => 'zh-CN',
      'zh_Hant' => 'zh-TW',
      'en' => 'en',
      final other => lyricsTranslationTargets.contains(other) ? other : 'en',
    };

String lyricsTranslationLabel(String code) => switch (code) {
  'en' => 'English',
  'zh-CN' => '简体中文',
  'zh-TW' => '繁體中文',
  'ja' => '日本語',
  'ko' => '한국어',
  'de' => 'Deutsch',
  'es' => 'Español',
  'fr' => 'Français',
  'ru' => 'Русский',
  'pt' => 'Português',
  'it' => 'Italiano',
  'nl' => 'Nederlands',
  'pl' => 'Polski',
  'th' => 'ไทย',
  'tr' => 'Türkçe',
  'vi' => 'Tiếng Việt',
  'id' => 'Bahasa Indonesia',
  _ => code,
};

typedef LineTranslator =
    Future<String?> Function(String line, String targetLang);

Future<String?> defaultMyMemoryTranslateLine(
  String line,
  String targetLang,
) async {
  final data = await lyricsHttpGetJson(
    myMemoryTranslateEndpoint,
    query: {'q': line, 'langpair': 'autodetect|$targetLang'},
    headers: const {
      'User-Agent':
          'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/124 Safari/537.36',
    },
  );
  if (data is! Map) return null;
  final status = data['responseStatus'];
  if (status is num && status.toInt() != 200) return null;
  if (status is String && int.tryParse(status) != 200) return null;
  final responseData = data['responseData'];
  if (responseData is! Map) return null;
  final text = responseData['translatedText'];
  if (text is! String || text.trim().isEmpty) return null;
  // MyMemory sometimes returns its error text in translatedText with 403;
  // status already filtered, but guard the known sentinel as well.
  if (text.toUpperCase().contains('INVALID SOURCE LANGUAGE')) return null;
  return text.trim();
}

/// Translates each timed line, preserving timestamps/durations/agents and
/// clearing word timings (word-sync degrades to line-sync while translation
/// is on). Returns null on any per-line failure so callers can keep the
/// original lines.
Future<List<LyricLine>?> translateLyricLines(
  List<LyricLine> lines, {
  required String targetLang,
  LineTranslator? translateLine,
}) async {
  final translate = translateLine ?? defaultMyMemoryTranslateLine;
  final out = <LyricLine>[];
  for (final line in lines) {
    final text = line.text.trim();
    if (text.isEmpty) {
      out.add(
        LyricLine(
          line.text,
          line.trans,
          line.start,
          line.clearAt,
          line.durationMs,
          const [],
          line.transliteration,
          line.agent,
        ),
      );
      continue;
    }
    String? translated;
    try {
      translated = await translate(text, targetLang);
    } catch (_) {
      translated = null;
    }
    if (translated == null || translated.trim().isEmpty) return null;
    out.add(
      LyricLine(
        line.text,
        translated.trim(),
        line.start,
        line.clearAt,
        line.durationMs,
        const [],
        line.transliteration,
        line.agent,
      ),
    );
  }
  return out;
}
