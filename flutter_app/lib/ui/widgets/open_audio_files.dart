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
      final path = f.path?.trim();
      if (path != null && path.isNotEmpty) {
        paths.add(path);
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
