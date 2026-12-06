import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:path_provider/path_provider.dart';

/// File-backed store for per-profile avatar photos (PP) under
/// `<appSupportDir>/avatars/profile_<id>.img`.
///
/// Uses file paths directly (never base64 over FFI) and notifies all mounted
/// [ProfileAvatar] widgets immediately via [revision].
class ProfileAvatarStore {
  ProfileAvatarStore._();

  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static Directory? _cachedDir;
  static final Map<int, File?> _fileCache = {};

  static Future<Directory?> _avatarsDir() async {
    if (_cachedDir != null) return _cachedDir;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}avatars');
      _cachedDir = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  static Future<File?> resolve(int profileId) async {
    if (_fileCache.containsKey(profileId)) {
      final cached = _fileCache[profileId];
      if (cached == null || cached.existsSync()) return cached;
    }
    final dir = await _avatarsDir();
    if (dir == null) return null;
    final file = File(
      '${dir.path}${Platform.pathSeparator}profile_$profileId.img',
    );
    final result = file.existsSync() ? file : null;
    _fileCache[profileId] = result;
    return result;
  }

  static Future<bool> hasAvatar(int profileId) async {
    return (await resolve(profileId)) != null;
  }

  static Future<File?> setAvatar(int profileId, String sourcePath) async {
    final src = File(sourcePath);
    if (!src.existsSync()) return null;
    final dir = await _avatarsDir();
    if (dir == null) return null;
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    final dest = File(
      '${dir.path}${Platform.pathSeparator}profile_$profileId.img',
    );
    await src.copy(dest.path);
    await FileImage(dest).evict();
    _fileCache[profileId] = dest;
    revision.value++;
    return dest;
  }

  static Future<void> clearAvatar(int profileId) async {
    final dir = await _avatarsDir();
    if (dir == null) return;
    final dest = File(
      '${dir.path}${Platform.pathSeparator}profile_$profileId.img',
    );
    if (dest.existsSync()) {
      await FileImage(dest).evict();
      try {
        await dest.delete();
      } catch (_) {}
    }
    _fileCache[profileId] = null;
    revision.value++;
  }
}

/// Circular profile avatar displaying the user's custom photo (PP) when set,
/// or a crisp K30 Editorial monogram on the profile's accent color otherwise.
class ProfileAvatar extends StatefulWidget {
  const ProfileAvatar({
    super.key,
    required this.profileId,
    required this.name,
    required this.color,
    this.size = 32,
  });

  final int profileId;
  final String name;
  final Color color;
  final double size;

  @override
  State<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<ProfileAvatar> {
  File? _file;

  @override
  void initState() {
    super.initState();
    ProfileAvatarStore.revision.addListener(_refresh);
    _refresh();
  }

  @override
  void didUpdateWidget(covariant ProfileAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profileId != widget.profileId) {
      _refresh();
    }
  }

  @override
  void dispose() {
    ProfileAvatarStore.revision.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _refresh() async {
    final resolved = await ProfileAvatarStore.resolve(widget.profileId);
    if (!mounted) return;
    if (resolved?.path != _file?.path) {
      setState(() => _file = resolved);
    }
  }

  String _initial() {
    final trimmed = widget.name.trim();
    if (trimmed.isEmpty) return 'P';
    return String.fromCharCode(trimmed.runes.first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final cachePx = (widget.size * dpr).round().clamp(64, 256);

    return ValueListenableBuilder<int>(
      valueListenable: ProfileAvatarStore.revision,
      builder: (context, rev, _) {
        final f = _file;
        return Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Color.lerp(AppTheme.editorialInk, widget.color, 0.42),
            border: Border.all(
              color: widget.color.withValues(alpha: 0.65),
              width: 1.2,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          alignment: Alignment.center,
          child: f != null
              ? Image.file(
                  f,
                  key: ValueKey('${f.path}:$rev'),
                  width: widget.size,
                  height: widget.size,
                  fit: BoxFit.cover,
                  filterQuality: FilterQuality.medium,
                  cacheWidth: cachePx,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _buildMonogram(),
                )
              : _buildMonogram(),
        );
      },
    );
  }

  Widget _buildMonogram() {
    return Text(
      _initial(),
      style: AppTheme.displayStyle(
        fontSize: (widget.size * 0.46).clamp(11.0, 26.0),
        color: AppTheme.editorialPaper,
        height: 1.0,
      ),
    );
  }
}
