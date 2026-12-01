import 'package:material_ui/material_ui.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Extracts a normalized uppercase audio format badge label (e.g. `FLAC`,
/// `OPUS`, `MP3`, `M4A`, `WAV`) from a local track path, or `null` for stream
/// URLs and unknown extensions.
String? audioFormatFromPath(String? path) {
  if (path == null || path.isEmpty) return null;
  final trimmed = path.trim();
  if (trimmed.startsWith('http://') ||
      trimmed.startsWith('https://') ||
      trimmed.startsWith('subsonic://')) {
    return null;
  }
  final dot = trimmed.lastIndexOf('.');
  if (dot < 0 || dot == trimmed.length - 1) return null;
  final sep = trimmed.lastIndexOf(RegExp(r'[/\\]'));
  if (dot < sep) return null;
  final ext = trimmed.substring(dot + 1).toUpperCase();
  if (ext.length < 2 || ext.length > 5) return null;
  const known = {
    'FLAC',
    'WAV',
    'ALAC',
    'AIFF',
    'AIF',
    'APE',
    'WV',
    'DSF',
    'DFF',
    'OPUS',
    'OGG',
    'OGA',
    'MP3',
    'M4A',
    'AAC',
    'MP4',
    'WEBM',
    'WMA',
  };
  return known.contains(ext) ? ext : null;
}

bool _isLossless(String ext) {
  return ext == 'FLAC' ||
      ext == 'WAV' ||
      ext == 'ALAC' ||
      ext == 'AIFF' ||
      ext == 'AIF' ||
      ext == 'APE' ||
      ext == 'WV' ||
      ext == 'DSF' ||
      ext == 'DFF';
}

/// Compact K30 `JetBrains Mono` audio format tag (e.g. `FLAC`, `OPUS`, `MP3`).
class AudioFormatBadge extends StatelessWidget {
  const AudioFormatBadge({
    super.key,
    required this.path,
    this.visible = true,
  });

  final String? path;
  final bool visible;

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();
    final ext = audioFormatFromPath(path);
    if (ext == null) return const SizedBox.shrink();
    final lossless = _isLossless(ext);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: lossless
            ? AppTheme.accentMuted
            : AppTheme.zinc900.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(3),
        border: Border.all(
          color: lossless
              ? AppTheme.accent500.withValues(alpha: 0.35)
              : AppTheme.hairline,
        ),
      ),
      child: Text(
        ext,
        style: AppTheme.monoStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w600,
          color: lossless ? AppTheme.accent400 : AppTheme.zinc400,
        ),
      ),
    );
  }
}
