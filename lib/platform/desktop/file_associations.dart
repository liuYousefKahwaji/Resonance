import 'dart:io';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../l10n/app_strings.dart';
import 'windows_startup.dart';

const videoAudioTypes = ['mp4', 'mkv', 'mov', 'avi', 'm4v', 'mpeg', 'mpg'];
const audioTypes = ['mp3', 'wav', 'm4a', 'ogg', 'opus', 'webm', 'aac', 'flac'];

class FileAssociations {
  static const classes = r'HKCU\Software\Classes';
  static const caps = r'HKCU\Software\Resonance\Capabilities';
  static const apps = r'HKCU\Software\RegisteredApplications';
  static const application = '$classes\\Applications\\resonance.exe';
  static Future<ProcessResult> reg(List<String> args) =>
      Process.run(Platform.environment['SystemRoot']! + r'\System32\reg.exe', args);
  static Future<void> set(String key, String name, String value, {bool remove = false}) async {
    final result = await reg([
      remove ? 'delete' : 'add',
      key,
      if (name.isEmpty) '/ve' else ...['/v', name],
      if (!remove) ...['/d', value],
      '/f',
    ]);
    if (!remove && result.exitCode != 0) throw StateError('Could not register file types.');
  }

  static Future<void> configure(bool remove) async {
    if (!WindowsStartup.available) return;
    final exe = Platform.resolvedExecutable;
    final command = '"$exe" --open-file "%1"';
    if (remove &&
        !(await reg(['query', caps, '/v', 'Owner'])).stdout.toString().toLowerCase().contains(exe.toLowerCase())) {
      throw StateError('This installation does not own the registration.');
    }
    if (!remove) {
      await set(caps, 'Owner', exe);
      await set(caps, 'ApplicationName', 'Resonance');
      await set(caps, 'ApplicationDescription', 'Play songs and Resonance tracks');
      await set('$application\\shell\\open\\command', '', command);
    }
    for (final type in ['Audio', 'Track']) {
      final id = 'Resonance.$type.1';
      final key = '$classes\\$id';
      if (!remove) {
        await set(key, '', 'Resonance $type');
        await set('$key\\DefaultIcon', '', '"$exe",0');
        await set('$key\\shell\\open\\command', '', command);
      }
      for (final ext in type == 'Track' ? ['reso'] : [...audioTypes, ...videoAudioTypes]) {
        await set('$classes\\.$ext\\OpenWithProgids', id, '', remove: remove);
        if (!remove) {
          await set('$caps\\FileAssociations', '.$ext', id);
          await set('$application\\SupportedTypes', '.$ext', '');
        }
      }
      if (remove) await reg(['delete', key, '/f']);
    }
    await set(apps, 'Resonance', caps.substring(5), remove: remove);
    if (remove) {
      for (final k in [application, caps]) {
        await reg(['delete', k, '/f']);
      }
    }
  }
}

class AssociationSettings extends StatefulWidget {
  const AssociationSettings({super.key});
  @override
  State<AssociationSettings> createState() => _AssociationSettingsState();
}

class _AssociationSettingsState extends State<AssociationSettings> {
  bool busy = false;
  Future<void> change(bool remove) async {
    setState(() => busy = true);
    try {
      await FileAssociations.configure(remove);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr(remove ? 'Registration removed' : 'Choose Resonance in Default apps'))),
        );
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    leading: const Icon(Icons.file_open_outlined),
    title: Text(context.tr('File associations')),
    children: [
      Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Text(context.tr('Register audio and .reso files for Open with. Register again after moving Resonance.')),
            Wrap(
              children: [
                TextButton(onPressed: busy ? null : () => change(false), child: Text(context.tr('Register or repair'))),
                TextButton(
                  onPressed: () => launchUrl(Uri.parse('ms-settings:defaultapps')),
                  child: Text(context.tr('Default apps')),
                ),
                TextButton(onPressed: busy ? null : () => change(true), child: Text(context.tr('Remove registration'))),
              ],
            ),
          ],
        ),
      ),
    ],
  );
}
