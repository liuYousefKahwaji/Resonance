import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart';

import 'multi_cut.dart';
import 'playback_preferences.dart';

typedef TrackAudioSnapshot = ({
  PlaybackAdjustments adjustments,
  PlaybackRange range,
  MultiCut? cut,
  Duration? position,
});

TrackAudioSnapshot trackAudioSnapshot(PlaybackPreferenceStore store, String path) => (
  adjustments: store.adjustmentsFor(path),
  range: store.rangeFor(path),
  cut: store.multiCutFor(path),
  position: store.positionFor(path),
);

Future<void> restoreTrackAudioSnapshot(PlaybackPreferenceStore store, String path, TrackAudioSnapshot state) async {
  final results = await Future.wait([
    state.adjustments == PlaybackAdjustments.neutral
        ? store.clearAdjustments(path)
        : store.saveAdjustments(path, state.adjustments),
    state.cut == null ? store.saveRange(path, state.range) : store.saveMultiCut(path, state.cut!),
    state.position == null ? store.clearPosition(path) : store.savePosition(path, state.position!),
  ]);
  if (results.contains(false)) throw StateError('Could not save track settings.');
}

class TrackAudioEditStore {
  const TrackAudioEditStore([this.directory]);
  final Directory? directory;

  Future<Directory> _root() async =>
      directory ?? Directory(p.join((await getApplicationSupportDirectory()).path, 'track_audio_undo'));

  String _key(String path) => sha256.convert(utf8.encode(playbackTrackIdentity(path))).toString();
  Future<Directory> _folder(String path) async => Directory(p.join((await _root()).path, _key(path)));

  Future<_TrackEditRecord?> _undoRecord(String path) async {
    final folder = await _folder(path);
    if (!await folder.exists()) return null;
    final records = await _records(folder);
    final latest = records.where((record) => record.committed).firstOrNull;
    if (latest == null || latest.undo || !await latest.matches(path)) return null;
    return latest;
  }

  Future<bool> canUndo(String path) async => await _undoRecord(path) != null;

  Future<({File audio, TrackAudioSnapshot snapshot})?> undoSource(String path) async {
    final record = await _undoRecord(path);
    return record == null ? null : (audio: record.audio, snapshot: record.snapshot);
  }

  Future<void> replace({
    required String path,
    required File output,
    required TrackAudioSnapshot current,
    required TrackAudioSnapshot replacement,
    required PlaybackPreferenceStore store,
    bool undo = false,
  }) async {
    final folder = await _folder(path);
    await folder.create(recursive: true);
    final directory = await folder.createTemp('edit-');
    final record = File(p.join(directory.path, 'record.json'));
    final backup = File(p.join(directory.path, 'original'));
    final stamp = await output.stat();
    final source = File(path);
    var installed = false;
    var journaled = false;
    try {
      await source.copy(backup.path);
      await record.writeAsString(
        jsonEncode({
          'path': source.absolute.path,
          'time': DateTime.now().microsecondsSinceEpoch,
          'undo': undo,
          'size': stamp.size,
          'modified': stamp.modified.microsecondsSinceEpoch,
          'adjustments': current.adjustments.toJson(),
          'range': current.range.toJson(),
          'cut': current.cut?.toJson(),
          'position': current.position?.inMilliseconds,
        }),
        flush: true,
      );
      journaled = true;
      await _replaceFile(output, source.absolute.path);
      installed = true;
      await restoreTrackAudioSnapshot(store, path, replacement);
      await File(p.join(directory.path, 'committed')).writeAsBytes([1], flush: true);
    } catch (_) {
      if (installed) {
        await _restoreBytes(backup, source.absolute.path);
        await restoreTrackAudioSnapshot(store, path, current);
      }
      if (journaled || await directory.exists()) await _remove(directory);
      rethrow;
    }
    for (final old in await _records(folder)) {
      if (old.directory.path != directory.path || undo) await _remove(old.directory);
    }
  }

  Future<void> recover(PlaybackPreferenceStore store) async {
    final root = await _root();
    if (!await root.exists()) return;
    await for (final folder in root.list(followLinks: false)) {
      if (folder is! Directory) continue;
      for (final record in await _records(folder)) {
        if (record.committed || p.basename(folder.path) != _key(record.path)) continue;
        if (!await File(record.path).exists() || await record.matches(record.path)) {
          await _restoreBytes(record.audio, record.path);
          await restoreTrackAudioSnapshot(store, record.path, record.snapshot);
        }
        await _remove(record.directory);
      }
    }
  }

  Future<void> forget(String path) async {
    final folder = await _folder(path);
    if (await folder.exists()) await _remove(folder);
  }

  Future<List<_TrackEditRecord>> _records(Directory folder) async {
    final records = <_TrackEditRecord>[];
    await for (final directory in folder.list(followLinks: false)) {
      if (directory is! Directory) continue;
      try {
        final json = jsonDecode(await File(p.join(directory.path, 'record.json')).readAsString()) as Map;
        records.add(_TrackEditRecord(directory, json, await File(p.join(directory.path, 'committed')).exists()));
      } on FileSystemException {
        // A process may have stopped before it wrote a journal.
      } on FormatException {
        // A partial journal never authorizes a replacement.
      }
    }
    return records..sort((a, b) => b.time.compareTo(a.time));
  }

  Future<void> _restoreBytes(File backup, String path) async {
    final staging = await File(path).parent.createTemp('.resonance-restore-');
    try {
      final copy = await backup.copy(p.join(staging.path, 'audio'));
      await _replaceFile(copy, path);
    } finally {
      await _remove(staging);
    }
  }

  Future<void> _replaceFile(File output, String path) async {
    if (!Platform.isWindows) {
      await output.rename(path);
      return;
    }
    final from = output.path.toNativeUtf16();
    final to = path.toNativeUtf16();
    try {
      if (MoveFileEx(from, to, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) == 0) {
        throw FileSystemException('Could not replace the audio file.', path, OSError('MoveFileEx', GetLastError()));
      }
    } finally {
      calloc.free(from);
      calloc.free(to);
    }
  }

  Future<void> _remove(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // Closed files can be cleaned up on a later edit.
    }
  }
}

class _TrackEditRecord {
  _TrackEditRecord(this.directory, this._json, this.committed);
  final Directory directory;
  final Map _json;
  final bool committed;
  String get path => _json['path'] as String;
  int get time => _json['time'] as int;
  bool get undo => _json['undo'] == true;
  File get audio => File(p.join(directory.path, 'original'));
  TrackAudioSnapshot get snapshot => (
    adjustments: PlaybackAdjustments.fromJson(_json['adjustments']),
    range: PlaybackRange.fromJson(_json['range']),
    cut: MultiCut.fromJson(_json['cut']),
    position: switch (_json['position']) {
      final int milliseconds => Duration(milliseconds: milliseconds),
      _ => null,
    },
  );

  Future<bool> matches(String path) async {
    final stat = await File(path).stat();
    return stat.size == _json['size'] && stat.modified.microsecondsSinceEpoch == _json['modified'];
  }
}
