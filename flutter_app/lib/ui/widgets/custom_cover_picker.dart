import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Picks a local image file cleanly on both desktop and Android SAF (staging
/// `content://` URIs into a temp file via `PlatformFile.readAsBytes()`).
Future<String?> pickLocalImageFile() async {
  final files = await FilePicker.pickFiles(
    dialogTitle: t('Choose cover image'),
    type: FileType.image,
  );
  if (files.isEmpty) return null;
  final picked = files.first;
  final rawPath = picked.path;
  if (rawPath != null && rawPath.isNotEmpty && File(rawPath).existsSync()) {
    return rawPath;
  }
  final bytes = await picked.readAsBytes();
  if (bytes.isEmpty) return null;
  final safeName = picked.name.isNotEmpty ? picked.name : 'cover.jpg';
  final tempFile = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}'
    'neomodern_cover_${DateTime.now().millisecondsSinceEpoch}_$safeName',
  );
  await tempFile.writeAsBytes(bytes, flush: true);
  return tempFile.path;
}

/// Shows a confirmation dialog warning the user that fetching an automatic
/// cover from the internet will replace their manually added `custom_` cover.
Future<bool> confirmOverwriteCustomCover(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogCtx) => AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      title: Text(
        t('Replace custom cover?'),
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: AppTheme.zinc100,
        ),
      ),
      content: Text(
        t('You manually set a custom cover for this item. Fetching automatically from the internet will replace your custom cover. Continue?'),
        style: const TextStyle(
          fontSize: 13,
          height: 1.4,
          color: AppTheme.zinc300,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogCtx).pop(false),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogCtx).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.accent500,
            foregroundColor: AppTheme.zinc950,
          ),
          child: Text(t('Replace')),
        ),
      ],
    ),
  );
  return ok ?? false;
}
