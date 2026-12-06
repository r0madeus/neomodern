import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens a batch tag editor for all tracks of an album. Only non-empty fields
/// are applied; existing fields left blank are preserved.
Future<void> showAlbumBatchTagDialog({
  required BuildContext context,
  required PlayerController controller,
  required PlatformInt64 albumId,
  required String currentAlbumTitle,
  required String currentAlbumArtist,
  int? currentYear,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AlbumBatchTagDialog(
      controller: controller,
      albumId: albumId,
      currentAlbumTitle: currentAlbumTitle,
      currentAlbumArtist: currentAlbumArtist,
      currentYear: currentYear,
    ),
  );
}

class AlbumBatchTagDialog extends StatefulWidget {
  const AlbumBatchTagDialog({
    super.key,
    required this.controller,
    required this.albumId,
    required this.currentAlbumTitle,
    required this.currentAlbumArtist,
    this.currentYear,
  });

  final PlayerController controller;
  final PlatformInt64 albumId;
  final String currentAlbumTitle;
  final String currentAlbumArtist;
  final int? currentYear;

  @override
  State<AlbumBatchTagDialog> createState() => _AlbumBatchTagDialogState();
}

class _AlbumBatchTagDialogState extends State<AlbumBatchTagDialog> {
  late final TextEditingController _albumCtrl;
  late final TextEditingController _albumArtistCtrl;
  final TextEditingController _artistCtrl = TextEditingController();
  late final TextEditingController _yearCtrl;
  final TextEditingController _genreCtrl = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _albumCtrl = TextEditingController(text: widget.currentAlbumTitle);
    _albumArtistCtrl = TextEditingController(text: widget.currentAlbumArtist);
    _yearCtrl = TextEditingController(
      text: widget.currentYear != null ? widget.currentYear.toString() : '',
    );
  }

  @override
  void dispose() {
    _albumCtrl.dispose();
    _albumArtistCtrl.dispose();
    _artistCtrl.dispose();
    _yearCtrl.dispose();
    _genreCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final albumText = _albumCtrl.text.trim();
    final albumArtistText = _albumArtistCtrl.text.trim();
    final artistText = _artistCtrl.text.trim();
    final genreText = _genreCtrl.text.trim();
    final yearRaw = _yearCtrl.text.trim();
    int? parsedYear;
    if (yearRaw.isNotEmpty) {
      parsedYear = int.tryParse(yearRaw);
      if (parsedYear == null || parsedYear < 1000 || parsedYear > 2999) {
        setState(() => _error = t('Enter a valid 4-digit year.'));
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    final updated = await widget.controller.writeAlbumTagsBatch(
      albumId: widget.albumId,
      album: albumText != widget.currentAlbumTitle && albumText.isNotEmpty
          ? albumText
          : null,
      albumArtist: albumArtistText != widget.currentAlbumArtist &&
              albumArtistText.isNotEmpty
          ? albumArtistText
          : null,
      artist: artistText.isNotEmpty ? artistText : null,
      year: parsedYear != widget.currentYear ? parsedYear : null,
      genre: genreText.isNotEmpty ? genreText : null,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (updated != null) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Updated tags for {n} tracks', {'n': updated.toString()}),
          ),
        ),
      );
    } else {
      setState(() {
        _error = widget.controller.lastError ?? t('Could not update tags.');
      });
    }
  }

  Widget _field(TextEditingController ctrl, String label, {String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: ctrl,
        style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc100),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          labelStyle: const TextStyle(color: AppTheme.zinc400, fontSize: 12.5),
          hintStyle: const TextStyle(color: AppTheme.zinc500, fontSize: 12),
          isDense: true,
          filled: true,
          fillColor: AppTheme.zinc950,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            borderSide: const BorderSide(color: AppTheme.zinc800),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            borderSide: const BorderSide(color: AppTheme.zinc800),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.zinc900,
      title: Row(
        children: [
          const Icon(AppIcons.tag, size: 18, color: AppTheme.accent400),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t('Edit Album Tags'),
              style: const TextStyle(color: AppTheme.zinc100, fontSize: 18),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t('Leave a field blank to keep each track\'s existing value.'),
                style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
              ),
              const SizedBox(height: 14),
              _field(_albumCtrl, t('Album')),
              _field(_albumArtistCtrl, t('Album Artist')),
              _field(
                _artistCtrl,
                t('Track Artist'),
                hint: t('Unchanged if blank'),
              ),
              _field(_yearCtrl, t('Year'), hint: '2024'),
              _field(_genreCtrl, t('Genre'), hint: t('Unchanged if blank')),
              if (_error != null)
                Text(
                  _error!,
                  style: const TextStyle(fontSize: 12, color: AppTheme.danger),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.accent500,
            foregroundColor: AppTheme.zinc950,
          ),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(t('Apply to all tracks')),
        ),
      ],
    );
  }
}
