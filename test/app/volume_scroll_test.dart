import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yesplaymusic/shell.dart';
import 'package:yesplaymusic/state.dart';

PointerScrollEvent scroll(double dy, PointerDeviceKind kind) =>
    PointerScrollEvent(scrollDelta: Offset(0, dy), kind: kind);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('volumeScrollDelta', () {
    test('mouse wheel is one fixed 5% step per event, whatever the delta', () {
      for (final dy in [-240.0, -1.0, -1000.0]) {
        expect(
          volumeScrollDelta(scroll(dy, PointerDeviceKind.mouse)),
          0.05,
          reason: 'dy=$dy',
        );
      }
      for (final dy in [160.0, 1.0, 1000.0]) {
        expect(
          volumeScrollDelta(scroll(dy, PointerDeviceKind.mouse)),
          -0.05,
          reason: 'dy=$dy',
        );
      }
    });

    test('trackpad scrolls continuously, capped at one step per event', () {
      expect(
        volumeScrollDelta(scroll(-3, PointerDeviceKind.trackpad)),
        closeTo(0.005, 1e-12),
      );
      expect(
        volumeScrollDelta(scroll(6, PointerDeviceKind.trackpad)),
        closeTo(-0.01, 1e-12),
      );
      expect(volumeScrollDelta(scroll(-600, PointerDeviceKind.trackpad)), 0.05);
      expect(
        volumeScrollDelta(scroll(-1000, PointerDeviceKind.trackpad)),
        0.05,
      );
      // A large precise move still moves at most one step.
      expect(volumeScrollDelta(scroll(250, PointerDeviceKind.trackpad)), -0.05);
    });

    test('zero delta is a no-op for every kind', () {
      expect(volumeScrollDelta(scroll(0, PointerDeviceKind.mouse)), 0);
      expect(volumeScrollDelta(scroll(0, PointerDeviceKind.trackpad)), 0);
    });
  });

  group('volume wheel applied to AppState', () {
    late AppState app;

    setUp(() => app = AppState());
    tearDown(() => app.dispose());

    void applyWheel(PointerScrollEvent e) {
      final d = volumeScrollDelta(e);
      if (d != 0) app.setVolume(app.volume + d);
    }

    test('mouse wheel events move the volume by exactly 5%', () {
      app.setVolume(0.5);
      applyWheel(scroll(-240, PointerDeviceKind.mouse));
      expect(app.volume, closeTo(0.55, 1e-9));

      app.setVolume(0.5);
      applyWheel(scroll(-1, PointerDeviceKind.mouse));
      expect(app.volume, closeTo(0.55, 1e-9));

      app.setVolume(0.5);
      applyWheel(scroll(160, PointerDeviceKind.mouse));
      expect(app.volume, closeTo(0.45, 1e-9));
    });

    test('trackpad events move the volume continuously within the cap', () {
      app.setVolume(0.5);
      applyWheel(scroll(-3, PointerDeviceKind.trackpad));
      expect(app.volume, closeTo(0.505, 1e-9));

      applyWheel(scroll(-1000, PointerDeviceKind.trackpad));
      expect(app.volume, closeTo(0.555, 1e-9));

      applyWheel(scroll(0, PointerDeviceKind.trackpad));
      expect(app.volume, closeTo(0.555, 1e-9));
    });
  });
}
