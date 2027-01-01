// Linux system volume control via pactl (PipeWire/PulseAudio).
import 'dart:io';

typedef ProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

int? parsePactlVolumePercent(String output) {
  final m = RegExp(r'(\d+)%').firstMatch(output);
  return m == null ? null : int.tryParse(m.group(1)!);
}

bool? parsePactlMute(String output) {
  final m = RegExp(
    r'Mute:\s*(yes|no)',
    caseSensitive: false,
  ).firstMatch(output);
  if (m == null) return null;
  return m.group(1)!.toLowerCase() == 'yes';
}

class SystemVolume {
  SystemVolume({ProcessRunner? run}) : _run = run ?? Process.run;

  final ProcessRunner _run;
  bool available = false;

  static const executable = 'pactl';

  Future<bool> probe() async {
    if (!Platform.isLinux) {
      available = false;
      return false;
    }
    try {
      final r = await _run(executable, ['get-default-sink']);
      final sink = '${r.stdout}'.trim();
      available = r.exitCode == 0 && sink.isNotEmpty;
    } catch (_) {
      available = false;
    }
    return available;
  }

  Future<int?> readVolumePercent() async {
    if (!available) return null;
    try {
      final r = await _run(executable, [
        'get-sink-volume',
        '@DEFAULT_SINK@',
      ]);
      if (r.exitCode != 0) return null;
      return parsePactlVolumePercent('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  Future<bool?> readMuted() async {
    if (!available) return null;
    try {
      final r = await _run(executable, ['get-sink-mute', '@DEFAULT_SINK@']);
      if (r.exitCode != 0) return null;
      return parsePactlMute('${r.stdout}');
    } catch (_) {
      return null;
    }
  }

  Future<void> setVolumePercent(int pct) async {
    if (!available) return;
    try {
      await _run(executable, [
        'set-sink-volume',
        '@DEFAULT_SINK@',
        '${pct.clamp(0, 100)}%',
      ]);
    } catch (_) {}
  }

  Future<void> setMute(bool muted) async {
    if (!available) return;
    try {
      await _run(executable, [
        'set-sink-mute',
        '@DEFAULT_SINK@',
        muted ? '1' : '0',
      ]);
    } catch (_) {}
  }
}
