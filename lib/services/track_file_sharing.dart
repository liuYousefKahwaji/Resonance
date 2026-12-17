import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart';

Future<File> prepareTrackShareFile(String title, String extension) async {
  final root = Directory(p.join((await getTemporaryDirectory()).path, 'resonance_share'));
  await root.create(recursive: true);
  final cutoff = DateTime.now().subtract(const Duration(days: 2));
  await for (final entry in root.list(followLinks: false)) {
    if (entry is Directory && (await entry.stat()).modified.isBefore(cutoff)) {
      try {
        await entry.delete(recursive: true);
      } on FileSystemException {
        // A recipient may still have an attachment open.
      }
    }
  }
  final folder = await root.createTemp('audio-');
  final sanitized = title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim().replaceAll(RegExp(r'[. ]+$'), '');
  final name = sanitized.isEmpty ? 'Resonance audio' : String.fromCharCodes(sanitized.runes.take(100));
  return File(p.join(folder.path, 'Track - $name$extension'));
}

Future<void> shareTrackFile(File file, {bool document = false}) async {
  if (Platform.isAndroid) {
    await const MethodChannel('resonance/share_audio').invokeMethod<void>(document ? 'document' : 'share', file.path);
  } else if (Platform.isWindows) {
    await _copyWindowsFile(file.absolute.path);
  } else {
    throw UnsupportedError('Sharing audio files is unavailable.');
  }
}

Future<void> _copyWindowsFile(String path) async {
  final utf16 = [...path.codeUnits, 0, 0];
  final headerLength = sizeOf<DROPFILES>();
  final memory = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, headerLength + utf16.length * sizeOf<Uint16>());
  if (memory == nullptr) throw StateError('Could not allocate the file clipboard.');
  var transferred = false;
  try {
    final buffer = GlobalLock(memory);
    if (buffer == nullptr) throw StateError('Could not access the file clipboard.');
    try {
      final header = buffer.cast<DROPFILES>().ref;
      header.pFiles = headerLength;
      header.fWide = 1;
      Pointer<Uint16>.fromAddress(buffer.address + headerLength).asTypedList(utf16.length).setAll(0, utf16);
    } finally {
      GlobalUnlock(memory);
    }
    for (var attempt = 0; attempt < 5; attempt++) {
      if (OpenClipboard(GetForegroundWindow()) != 0) {
        try {
          if (EmptyClipboard() == 0 || SetClipboardData(CF_HDROP, memory.address) == 0) {
            throw StateError('Could not copy the audio file.');
          }
          transferred = true;
          return;
        } finally {
          CloseClipboard();
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw StateError('The Windows clipboard is busy.');
  } finally {
    if (!transferred) GlobalFree(memory);
  }
}
