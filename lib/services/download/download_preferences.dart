import 'package:shared_preferences/shared_preferences.dart';

enum AudioDownloadFormat { original, mp3, reso }

enum AudioDownloadQuality { best, economical }

class DownloadPreferences {
  static const qualityKey = 'audio_download_quality';
  static const bestSelector = 'bestaudio[has_drm!=?true]/best[has_drm!=?true]';
  static const economicalSelector = 'bestaudio[abr<=96][has_drm!=?true]/worstaudio[has_drm!=?true]/$bestSelector';

  static Future<AudioDownloadQuality> quality() async =>
      (await SharedPreferences.getInstance()).getString(qualityKey) == AudioDownloadQuality.economical.name
      ? AudioDownloadQuality.economical
      : AudioDownloadQuality.best;

  static Future<void> setQuality(AudioDownloadQuality value) async {
    await (await SharedPreferences.getInstance()).setString(qualityKey, value.name);
  }

  static const formatKey = 'audio_download_format';
  static Future<AudioDownloadFormat> format() async {
    final value = (await SharedPreferences.getInstance()).getString(formatKey);
    return AudioDownloadFormat.values.where((format) => format.name == value).firstOrNull ?? AudioDownloadFormat.reso;
  }

  static Future<void> setFormat(AudioDownloadFormat value) async {
    await (await SharedPreferences.getInstance()).setString(formatKey, value.name);
  }
}
