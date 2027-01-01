// AutoEQ profile index + ParametricEQ.txt parsing and 10-band mapping.
//
// Live probes (S10): results/INDEX.md 200; profile files under
// results/<path>/<basename> ParametricEQ.txt (the plan's literal
// .../ParametricEQ.txt is 404 upstream; the filename carries the profile
// basename before " ParametricEQ.txt").

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'eq.dart';

const autoEqIndexUrl =
    'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/INDEX.md';
const autoEqRawBase =
    'https://raw.githubusercontent.com/jaakkopasanen/AutoEq/master/results/';

typedef AutoEqHttpGet = Future<String?> Function(String url);

class AutoEqProfile {
  const AutoEqProfile({
    required this.name,
    required this.path,
    required this.source,
  });

  final String name;
  final String path;
  final String source;

  String get url {
    final base = path.split('/').last;
    return '$autoEqRawBase$path/$base%20ParametricEQ.txt';
  }
}

final _indexLine = RegExp(r'^-\s*\[(.+?)\]\(\./(.+)\)(?:\s+by\s+(.*))?$');

List<AutoEqProfile> parseAutoEqIndex(String markdown) {
  final out = <AutoEqProfile>[];
  for (final raw in const LineSplitter().convert(markdown)) {
    final m = _indexLine.firstMatch(raw.trim());
    if (m == null) continue;
    final name = m.group(1)!.trim();
    final path = m.group(2)!.trim();
    final source = (m.group(3) ?? '').trim();
    if (name.isEmpty || path.isEmpty) continue;
    out.add(AutoEqProfile(name: name, path: path, source: source));
  }
  return out;
}

Future<String?> defaultAutoEqHttpGet(String url) async {
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = 'YesPlayMusic';
    final req = await client.getUrl(Uri.parse(url));
    final resp = await req.close().timeout(const Duration(seconds: 25));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      await resp.drain<void>();
      return null;
    }
    return await resp.transform(utf8.decoder).join();
  } catch (_) {
    return null;
  } finally {
    client?.close(force: true);
  }
}

Future<List<AutoEqProfile>> fetchAutoEqIndex({AutoEqHttpGet? httpGet}) async {
  final body = await (httpGet ?? defaultAutoEqHttpGet)(autoEqIndexUrl);
  if (body == null || body.isEmpty) return const [];
  return parseAutoEqIndex(body);
}

Future<String?> fetchAutoEqParametricText(
  String url, {
  AutoEqHttpGet? httpGet,
}) => (httpGet ?? defaultAutoEqHttpGet)(url);

class AutoEqFilter {
  const AutoEqFilter({required this.freq, required this.gain, required this.q});
  final double freq, gain, q;
}

final _pkLine = RegExp(
  r'Filter\s+\d+:\s+ON\s+PK\s+Fc\s+([\d.]+)\s+Hz\s+Gain\s+([+-]?[\d.]+)\s+dB\s+Q\s+([\d.]+)',
  caseSensitive: false,
);

/// Parses only PK (peaking) filters; preamp and shelf filters are ignored.
List<AutoEqFilter> parseAutoEqParametric(String text) {
  final out = <AutoEqFilter>[];
  for (final raw in const LineSplitter().convert(text)) {
    final m = _pkLine.firstMatch(raw.trim());
    if (m == null) continue;
    final freq = double.tryParse(m.group(1)!);
    final gain = double.tryParse(m.group(2)!);
    final q = double.tryParse(m.group(3)!);
    if (freq == null || gain == null || q == null || freq <= 0) continue;
    out.add(AutoEqFilter(freq: freq, gain: gain, q: q));
  }
  return out;
}

/// Maps each PK gain to the nearest of the 10 band centers (log-distance),
/// sums collisions, then clamps to the existing EQ limits.
List<double> mapAutoEqToBands(List<AutoEqFilter> filters) {
  final gains = List<double>.filled(eqBands.length, 0);
  for (final f in filters) {
    var best = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < eqBands.length; i++) {
      final dist = (math.log(f.freq / eqBands[i])).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = i;
      }
    }
    gains[best] += f.gain;
  }
  return [for (final g in gains) clampEqDb(g)];
}
