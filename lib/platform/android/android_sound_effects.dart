import 'dart:io';

import 'package:flutter/services.dart';
import 'package:resonance/core/audio/playback_preferences.dart';

const _androidSoundEffects = MethodChannel('com.ryanheise.just_audio.methods');

/// Applies an effect to the player which owns the given Android audio session.
Future<bool> applyAndroidSoundEffect({required int audioSessionId, required SoundEffectsSettings effects}) async {
  if (!Platform.isAndroid || audioSessionId <= 0) return false;
  try {
    return await _androidSoundEffects.invokeMethod<bool>('setResonanceSoundEffect', {
          'audioSessionId': audioSessionId,
          ...effects.toJson(),
        }) ??
        false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}
