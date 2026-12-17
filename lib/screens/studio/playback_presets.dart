import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:math';

import '../../core/audio/audio_service.dart';
import '../../core/audio/playback_preferences.dart';
import '../../core/audio/track_audio_edit_store.dart';
import '../../core/storage/file_service.dart';
import '../../l10n/app_strings.dart';
import '../../services/google_drive/google_drive_service.dart';
import '../../services/portable_file_export.dart';
import '../../services/track_file_sharing.dart';

enum _Group {
  rate('Speed and pitch'),
  eq('Equalizer'),
  effects('Effects'),
  volume('Track volume');

  const _Group(this.label);
  final String label;
}

Future<void> applyPresetToSelection(BuildContext context, PlayerHandler handler, Iterable<String> paths) async {
  final store = _PresetLibrary.instance;
  await store.ready;
  if (!context.mounted) return;
  final picked = await showDialog<_Preset>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(context.tr('Apply preset to selected tracks')),
      children: [
        if (store.active.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(context.tr('Save a preset from Playback Settings first.')),
          ),
        for (final preset in store.active)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, preset),
            child: ListTile(
              title: Text(preset.name),
              subtitle: Text(preset.groups.map((group) => context.tr(group.label)).join(' · ')),
            ),
          ),
      ],
    ),
  );
  if (picked == null || !context.mounted) return;
  await PlaybackPresetBar(
    adjustments: handler.presetAdjustments,
    onApply: (_) {},
    handler: handler,
  )._bulk(context, picked, selected: paths);
}

class _Preset {
  const _Preset(this.id, this.revision, this.parent, this.name, this.groups, this.values, {this.deleted = false});
  final String id, revision, name;
  final String? parent;
  final Set<_Group> groups;
  final PlaybackAdjustments values;
  final bool deleted;
  static final _random = Random.secure();
  static String newId() => List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  factory _Preset.fromJson(Object? input) {
    if (input is! Map ||
        input['id'] is! String ||
        input['revision'] is! String ||
        input['name'] is! String ||
        input['groups'] is! List ||
        input['values'] is! Map) {
      throw const FormatException('Invalid playback preset.');
    }
    final name = input['name'] as String;
    final groups = (input['groups'] as List).map((name) => _Group.values.byName(name as String)).toSet();
    final values = PlaybackAdjustments.fromJson(input['values']);
    if (name.trim().isEmpty ||
        name.length > 80 ||
        groups.isEmpty ||
        jsonEncode(values.toJson()) != jsonEncode(input['values'])) {
      throw const FormatException('Invalid playback preset settings.');
    }
    return _Preset(
      input['id'] as String,
      input['revision'] as String,
      input['parent'] as String?,
      name,
      groups,
      values,
      deleted: input['deleted'] == true,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'revision': revision,
    'parent': parent,
    'name': name,
    'groups': [
      for (final group in _Group.values)
        if (groups.contains(group)) group.name,
    ],
    'values': values.toJson(),
    if (deleted) 'deleted': true,
  };

  _Preset revise({String? name, Set<_Group>? groups, PlaybackAdjustments? values, bool deleted = false}) =>
      _Preset(id, newId(), revision, name ?? this.name, groups ?? this.groups, values ?? this.values, deleted: deleted);
  _Preset copy(String name) => _Preset(newId(), newId(), null, name, groups, values);

  PlaybackAdjustments apply(PlaybackAdjustments base, {bool global = false}) => base.copyWith(
    ratePreset: groups.contains(_Group.rate) ? values.ratePreset : null,
    speed: groups.contains(_Group.rate) ? values.manualSpeed : null,
    pitch: groups.contains(_Group.rate) ? values.manualPitch : null,
    equalizer: groups.contains(_Group.eq) ? values.equalizer : null,
    effects: groups.contains(_Group.effects) ? values.effects : null,
    volumePercent: !global && groups.contains(_Group.volume) ? values.volumePercent : null,
  );
}

class _PresetLibrary extends ChangeNotifier {
  static final instance = _PresetLibrary();
  static const storageKey = 'studio_playback_presets_v1';
  static const accountKey = 'studio_preset_drive_account';
  late final Future<void> ready = _load();
  final _entries = <String, _Preset>{};
  Timer? _syncTimer;
  Future<void> _writes = Future.value();
  bool _syncing = false;
  String? account, error;

  List<_Preset> get active => _entries.values.where((preset) => !preset.deleted).toList();

  static List<_Preset> decode(String raw) {
    if (raw.length > 256 * 1024) throw const FormatException('Preset document is too large.');
    final data = jsonDecode(raw);
    if (data is! Map || data['version'] != 1 || data['presets'] is! List || (data['presets'] as List).length > 500) {
      throw const FormatException('Invalid preset document.');
    }
    return (data['presets'] as List).map(_Preset.fromJson).toList();
  }

  static String encode(Iterable<_Preset> presets) =>
      jsonEncode({'version': 1, 'presets': presets.map((preset) => preset.toJson()).toList()});

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw != null) {
      try {
        for (final item in decode(raw)) {
          _entries[item.id] = item;
        }
      } on FormatException {
        error = 'Could not read saved presets.';
      }
    }
    account = prefs.getString(accountKey);
    notifyListeners();
    if (account != null) {
      GoogleDriveService.instance.addListener(_driveChanged);
      _scheduleSync();
    }
  }

  void _driveChanged() {
    if (account == GoogleDriveService.instance.account?.id && !_syncing) _scheduleSync();
  }

  Future<void> _persist() {
    final raw = encode(_entries.values);
    _writes = _writes.catchError((Object _) {}).then((_) async {
      if (!await (await SharedPreferences.getInstance()).setString(storageKey, raw)) {
        throw StateError('Could not save presets.');
      }
    });
    return _writes;
  }

  Future<void> put(_Preset preset) async {
    await ready;
    _entries[preset.id] = preset;
    await _persist();
    notifyListeners();
    _scheduleSync();
  }

  void _scheduleSync() {
    if (account == null) return;
    _syncTimer?.cancel();
    _syncTimer = Timer(const Duration(seconds: 2), sync);
  }

  Future<void> toggleSync() async {
    final drive = GoogleDriveService.instance;
    await drive.initialize();
    final prefs = await SharedPreferences.getInstance();
    if (account != null) {
      account = null;
      _syncTimer?.cancel();
      drive.removeListener(_driveChanged);
      await prefs.remove(accountKey);
    } else {
      final id = drive.account?.id;
      if (id == null) throw StateError('Connect Google Drive in Settings first.');
      account = id;
      drive.addListener(_driveChanged);
      await prefs.setString(accountKey, id);
      _scheduleSync();
    }
    notifyListeners();
  }

  static void _merge(Map<String, _Preset> items, _Preset incoming) {
    final local = items[incoming.id];
    if (local == null || incoming.parent == local.revision) {
      items[incoming.id] = incoming;
      return;
    }
    if (local.revision == incoming.revision || local.parent == incoming.revision) return;
    final sorted = [local, incoming]..sort((a, b) => a.revision.compareTo(b.revision));
    final winner = sorted.firstWhere((item) => item.deleted, orElse: () => sorted.first);
    final other = identical(winner, local) ? incoming : local;
    items[incoming.id] = winner;
    if (!other.deleted) {
      final id = '${other.id}.${other.revision}';
      items.putIfAbsent(
        id,
        () => _Preset(
          id,
          other.revision,
          null,
          '${other.name.substring(0, other.name.length.clamp(0, 68))} (conflict)',
          other.groups,
          other.values,
        ),
      );
    }
  }

  Future<void> sync() async {
    if (_syncing || account == null) return;
    final drive = GoogleDriveService.instance;
    final owner = account;
    _syncing = true;
    error = null;
    try {
      await drive.initialize();
      if (drive.account?.id != owner || account != owner) return;
      final document = await drive.syncPresetDocument((documents) {
        final merged = Map<String, _Preset>.of(_entries);
        for (final raw in documents) {
          for (final item in decode(raw)) {
            _merge(merged, item);
          }
        }
        final ordered = merged.values.toList()..sort((a, b) => a.id.compareTo(b.id));
        return encode(ordered);
      });
      if (drive.account?.id != owner || account != owner) return;
      for (final item in decode(document)) {
        _merge(_entries, item);
      }
      await _persist();
    } catch (exception) {
      error = '$exception';
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }
}

class PlaybackPresetBar extends StatelessWidget {
  const PlaybackPresetBar({super.key, required this.adjustments, required this.onApply, this.handler});
  final PlaybackAdjustments adjustments;
  final ValueChanged<PlaybackAdjustments> onApply;
  final PlayerHandler? handler;
  _PresetLibrary get _library => _PresetLibrary.instance;

  Future<void> _edit(BuildContext context, [_Preset? preset]) async {
    final name = TextEditingController(text: preset?.name ?? '');
    final groups = <_Group>{
      ...(preset?.groups ?? {_Group.rate, _Group.eq, _Group.effects}),
    };
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(context.tr(preset == null ? 'Save preset' : 'Edit preset')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  maxLength: 80,
                  autofocus: true,
                  decoration: InputDecoration(labelText: context.tr('Name')),
                  onChanged: (_) => setState(() {}),
                ),
                for (final group in _Group.values)
                  CheckboxListTile(
                    title: Text(context.tr(group.label)),
                    value: groups.contains(group),
                    onChanged: (value) {
                      setState(() {
                        if (value == true) {
                          groups.add(group);
                        } else {
                          groups.remove(group);
                        }
                      });
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
            FilledButton(
              onPressed: groups.isEmpty || name.text.trim().isEmpty ? null : () => Navigator.pop(context, true),
              child: Text(context.tr('Save')),
            ),
          ],
        ),
      ),
    );
    final label = name.text.trim();
    WidgetsBinding.instance.addPostFrameCallback((_) => name.dispose());
    if (accepted != true || !context.mounted) return;
    await _library.put(
      preset?.revise(name: label, groups: groups) ??
          _Preset(_Preset.newId(), _Preset.newId(), null, label, groups, adjustments),
    );
  }

  Future<void> _manage(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: SizedBox(
          width: 470,
          height: 480,
          child: ListenableBuilder(
            listenable: _library,
            builder: (context, _) => Column(
              children: [
                ListTile(
                  title: Text(context.tr('My presets')),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: context.tr('Close'),
                    onPressed: () => Navigator.pop(context),
                  ),
                ),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton(
                      onPressed: () => _action(context, () => _import(context)),
                      child: Text(context.tr('Import')),
                    ),
                    TextButton(
                      onPressed: () => _action(context, _library.toggleSync),
                      child: Text(
                        context.tr(_library.account == null ? 'Sync presets to Drive' : 'Disable preset sync'),
                      ),
                    ),
                    if (_library.account != null)
                      IconButton(
                        onPressed: _library.sync,
                        tooltip: context.tr('Sync now'),
                        icon: const Icon(Icons.sync),
                      ),
                  ],
                ),
                if (_library.error != null) Padding(padding: const EdgeInsets.all(8), child: Text(_library.error!)),
                Expanded(
                  child: ListView(
                    children: [
                      for (final preset in _library.active)
                        ListTile(
                          title: Text(preset.name),
                          subtitle: Text(preset.groups.map((group) => context.tr(group.label)).join(' · ')),
                          trailing: PopupMenuButton<String>(
                            onSelected: (action) => _action(context, () => _manageAction(context, preset, action)),
                            itemBuilder: (_) => [
                              for (final (id, label) in [
                                ('edit', 'Rename or edit groups'),
                                ('update', 'Update using current sound'),
                                ('duplicate', 'Duplicate'),
                                ('export', 'Export'),
                                if (handler != null) ('global', 'Apply globally'),
                                if (handler != null) ('track', 'Apply to current track'),
                                if (handler != null) ('playlist', 'Apply to playlist'),
                                ('delete', 'Delete'),
                              ])
                                PopupMenuItem(value: id, child: Text(context.tr(label))),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _action(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    }
  }

  Future<void> _manageAction(BuildContext context, _Preset preset, String action) async {
    switch (action) {
      case 'edit':
        await _edit(context, preset);
      case 'update':
        await _library.put(preset.revise(values: adjustments));
      case 'duplicate':
        await _library.put(preset.copy('${preset.name.substring(0, preset.name.length.clamp(0, 72))} (copy)'));
      case 'delete':
        await _library.put(preset.revise(deleted: true));
      case 'export':
        final output = await prepareTrackShareFile(preset.name, '.json');
        await output.writeAsString(_PresetLibrary.encode([preset]));
        await savePortableFile(output.path, name: p.basename(output.path), mime: 'application/json');
      case 'global':
        await handler!.applyGlobalPreset(preset.apply(handler!.globalPresetAdjustments, global: true));
      case 'track':
        final id = handler!.mediaItem.value?.id;
        if (id == null) return;
        final saved = await handler!.savedTrackRecipe(id);
        await handler!.saveStudioRecipe(id, _withAdjustments(saved, preset.apply(saved.adjustments)));
      case 'playlist':
        await _bulk(context, preset);
    }
  }

  TrackAudioSnapshot _withAdjustments(TrackAudioSnapshot base, PlaybackAdjustments values) =>
      (adjustments: values, range: base.range, cut: base.cut, position: base.position);

  Future<void> _bulk(BuildContext context, _Preset preset, {Iterable<String>? selected}) async {
    final files = FileService();
    final number = await files.getActivePlaylistNumber();
    final tracks = (selected ?? await files.readPlaylistTracks(number)).toSet();
    final eligible = <String>[];
    for (final path in tracks) {
      if (!path.startsWith('http') &&
          !handler!.isLockedMix(path) &&
          !handler!.isExternal(path) &&
          await File(path).exists()) {
        eligible.add(path);
      }
    }
    if (!context.mounted) return;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr(selected == null ? 'Apply preset to playlist?' : 'Apply preset to selected tracks?')),
        content: Text(
          context.tr('{0} local tracks will change. Shared tracks will also change in their other playlists.', [
            eligible.length,
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Cancel'))),
          FilledButton(
            onPressed: eligible.isEmpty ? null : () => Navigator.pop(context, true),
            child: Text(context.tr('Apply')),
          ),
        ],
      ),
    );
    if (proceed != true || !context.mounted) return;
    final changes = <String, ({TrackAudioSnapshot before, TrackAudioSnapshot applied})>{};
    Object? failure;
    try {
      for (final path in eligible) {
        final before = await handler!.savedTrackRecipe(path);
        final applied = _withAdjustments(before, preset.apply(before.adjustments));
        await handler!.saveStudioRecipe(path, applied);
        changes[path] = (before: before, applied: applied);
      }
    } catch (error) {
      failure = error;
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(failure == null ? context.tr('Preset applied') : '$failure'),
        action: changes.isEmpty
            ? null
            : SnackBarAction(
                label: context.tr('Undo'),
                onPressed: () async {
                  for (final entry in changes.entries) {
                    final now = await handler!.savedTrackRecipe(entry.key);
                    final applied = entry.value.applied;
                    if (now.adjustments == applied.adjustments &&
                        now.range == applied.range &&
                        now.cut == applied.cut) {
                      await handler!.saveStudioRecipe(entry.key, entry.value.before);
                    }
                  }
                },
              ),
      ),
    );
  }

  Future<void> _import(BuildContext context) async {
    final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['json']);
    final path = picked?.files.single.path;
    if (path == null || !context.mounted) return;
    final file = File(path);
    if (await file.length() > 256 * 1024) throw const FormatException('Preset file is too large.');
    final presets = _PresetLibrary.decode(await file.readAsString()).where((preset) => !preset.deleted);
    for (final preset in presets) {
      final existing = _library.active.where((item) => item.name == preset.name).firstOrNull;
      if (existing == null) {
        await _library.put(preset.copy(preset.name));
      } else if (context.mounted) {
        final replace = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(preset.name),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: Text(context.tr('Cancel'))),
              OutlinedButton(onPressed: () => Navigator.pop(context, false), child: Text(context.tr('Keep both'))),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(context.tr('Replace'))),
            ],
          ),
        );
        if (replace != null) {
          await _library.put(
            replace ? existing.revise(groups: preset.groups, values: preset.values) : preset.copy(preset.name),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _library.ready,
    builder: (context, _) => ListenableBuilder(
      listenable: _library,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(child: Text(context.tr('My presets'), style: Theme.of(context).textTheme.titleMedium)),
              IconButton(
                tooltip: context.tr('Save preset'),
                onPressed: () => _action(context, () => _edit(context)),
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: context.tr('Manage presets'),
                onPressed: () => _manage(context),
                icon: const Icon(Icons.more_horiz),
              ),
            ],
          ),
          if (_library.active.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final preset in _library.active)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ActionChip(
                        label: Text(preset.name),
                        tooltip: preset.groups.map((group) => context.tr(group.label)).join(' · '),
                        onPressed: () => onApply(preset.apply(adjustments)),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}
