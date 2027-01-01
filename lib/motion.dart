import 'package:flutter/widgets.dart';

/// Combines the OS reduce-motion flag with the in-app preference at one site
/// (the app root MediaQuery), so every `disableAnimationsOf` /
/// `maybeDisableAnimationsOf` consumer honors both automatically.
MediaQueryData withReduceMotion(MediaQueryData data, bool preferReduced) {
  if (!preferReduced || data.disableAnimations) return data;
  return data.copyWith(disableAnimations: true);
}
