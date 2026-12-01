import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';

const List<String> kSupportedAudioExtensions = [
  'mp3',
  'flac',
  'opus',
  'ogg',
  'oga',
  'm4a',
  'aac',
  'wav',
  'wma',
  'ape',
  'wv',
  'aiff',
  'aif',
  'alac',
  'dsf',
  'dff',
  'mp4',
  'webm',
  'mka',
];

const int _maxStagedAudioBytes = 150 * 1024 * 1024;

String _sanitizeAudioFileName(String raw) {
  final base = raw.trim().split(RegExp(r'[/\\]')).last;
  final cleaned = base.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_').trim();
  return cleaned.isEmpty ? 'opened_audio.bin' : cleaned;
}

/// Writes SAF-read audio bytes to a sanitized temporary file, returning `null`
/// if empty or larger than [_maxStagedAudioBytes].
Future<String?> stageAudioBytes(
  String fileName,
  List<int> bytes, {
  Directory? stagingRoot,
}) async {
  if (bytes.isEmpty || bytes.length > _maxStagedAudioBytes) {
    return null;
  }
  final root = stagingRoot ??
      Directory('${Directory.systemTemp.path}${Platform.pathSeparator}neomodern_opened');
  if (!root.existsSync()) {
    root.createSync(recursive: true);
  }
  final safeName = _sanitizeAudioFileName(fileName);
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final dest = File('${root.path}${Platform.pathSeparator}${stamp}_$safeName');
  await dest.writeAsBytes(bytes, flush: true);
  return dest.path;
}

/// Resolves a picked [PlatformFile] to a playable local path, staging Android
/// SAF `content://` streams into a temporary directory when no direct path is
/// exposed.
Future<String?> resolvePlayableAudioPath(
  PlatformFile file, {
  Directory? stagingRoot,
}) async {
  final rawPath = file.path?.trim();
  if (rawPath != null && rawPath.isNotEmpty && File(rawPath).existsSync()) {
    return rawPath;
  }
  try {
    final bytes = await file.readAsBytes();
    return await stageAudioBytes(file.name, bytes, stagingRoot: stagingRoot);
  } catch (_) {
    return null;
  }
}

/// Picks one or more local audio files and either plays them immediately or
/// appends them to the queue without adding them to the library.
Future<int> pickAndOpenAudioFiles(
  BuildContext context,
  PlayerController controller, {
  bool enqueueOnly = false,
}) async {
  try {
    final files = await FilePicker.pickFiles(
      dialogTitle: enqueueOnly ? t('Add Audio Files to Queue') : t('Open Audio Files'),
      type: Platform.isAndroid ? FileType.audio : FileType.custom,
      allowedExtensions: Platform.isAndroid ? null : kSupportedAudioExtensions,
    );
    if (files.isEmpty) return 0;

    final paths = <String>[];
    for (final f in files) {
      final resolved = await resolvePlayableAudioPath(f);
      if (resolved != null && resolved.isNotEmpty) {
        paths.add(resolved);
      }
    }
    if (paths.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('Selected files have no local path and cannot be played directly.'),
            ),
          ),
        );
      }
      return 0;
    }

    if (enqueueOnly) {
      await controller.enqueueTracks(paths);
    } else {
      await controller.playTracks(paths, 0, context: t('Opened files'));
    }
    return paths.length;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(friendlyErrorMessage(e.toString()))),
      );
    }
    return 0;
  }
}
