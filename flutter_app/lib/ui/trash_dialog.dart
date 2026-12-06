import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the recoverable Trash dialog so users can restore or permanently
/// delete tracks moved to Trash.
Future<void> showTrashDialog({
  required BuildContext context,
  required PlayerController controller,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => TrashDialog(controller: controller),
  );
}

class TrashDialog extends StatefulWidget {
  const TrashDialog({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<TrashDialog> createState() => _TrashDialogState();
}

class _TrashDialogState extends State<TrashDialog> {
  int _tab = 0; // 0 = Trash, 1 = Hidden
  List<UiTrashedTrackRow> _items = const [];
  List<UiTrackRow> _hidden = const [];
  int _autoPurgeDays = 30;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final items = await widget.controller.listTrashedTracks();
    final hidden = await widget.controller.listHiddenTracks();
    final days = await widget.controller.getTrashAutoPurgeDays();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _autoPurgeDays = days;
      _items = items ?? const [];
      _hidden = hidden ?? const [];
      if (items == null && hidden == null) {
        _error = widget.controller.lastError ?? t('Could not load Trash.');
      }
    });
  }

  Future<void> _unhide(UiTrackRow track) async {
    setState(() => _busy = true);
    final ok = await widget.controller.hideTrack(track.id, hidden: false);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(t('Unhidden "{title}"', {'title': track.title})),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _setAutoPurgeDays(int days) async {
    setState(() => _busy = true);
    final updated = await widget.controller.setTrashAutoPurgeDays(days);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (updated != null) {
        _autoPurgeDays = updated;
      }
    });
    await _load();
  }

  Future<void> _restore(UiTrashedTrackRow item) async {
    setState(() => _busy = true);
    final ok = await widget.controller.restoreTrashedTrack(item.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) {
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(t('Restored "{title}"', {'title': item.title})),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } else {
      setState(() {
        _error = widget.controller.lastError ?? t('Could not restore track.');
      });
    }
  }

  Future<void> _deletePermanently(UiTrashedTrackRow item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(
          t('Delete permanently?'),
          style: const TextStyle(color: AppTheme.zinc100),
        ),
        content: Text(
          t(
            '"{title}" will be permanently removed from disk and cannot be recovered.',
            {'title': item.title},
          ),
          style: const TextStyle(color: AppTheme.zinc300, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t('Delete permanently')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    await widget.controller.deleteTrashedTrackPermanently(item.id);
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  Future<void> _emptyTrash() async {
    if (_items.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(
          t('Empty Trash?'),
          style: const TextStyle(color: AppTheme.zinc100),
        ),
        content: Text(
          t(
            'All {n} trashed tracks will be permanently removed from disk.',
            {'n': _items.length.toString()},
          ),
          style: const TextStyle(color: AppTheme.zinc300, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t('Empty Trash')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    await widget.controller.emptyTrash();
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
  }

  String _formatSize(BigInt bytes) {
    final b = bytes.toInt();
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.zinc800),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 560),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  const Icon(AppIcons.delete, size: 19, color: AppTheme.zinc200),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('Trash'),
                      style: AppTheme.displayStyle(
                        fontSize: 20,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  if (_tab == 0 && _items.isNotEmpty)
                    TextButton.icon(
                      onPressed: _busy ? null : _emptyTrash,
                      style: TextButton.styleFrom(
                        foregroundColor: AppTheme.danger,
                      ),
                      icon: const Icon(AppIcons.delete, size: 15),
                      label: Text(t('Empty Trash')),
                    ),
                  IconButton(
                    tooltip: t('Close'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(AppIcons.close, size: 18),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text('${t('Trash')} (${_items.length})'),
                    selected: _tab == 0,
                    onSelected: (_) => setState(() => _tab = 0),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text('${t('Hidden')} (${_hidden.length})'),
                    selected: _tab == 1,
                    onSelected: (_) => setState(() => _tab = 1),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: AppTheme.zinc800),
            if (_tab == 0) ...[
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        t('Auto-empty Trash'),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ),
                    DropdownButton<int>(
                      value: const [0, 7, 14, 30, 90].contains(_autoPurgeDays)
                          ? _autoPurgeDays
                          : 30,
                      dropdownColor: AppTheme.zinc900,
                      underline: const SizedBox.shrink(),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.zinc100,
                      ),
                      items: [
                        DropdownMenuItem(value: 0, child: Text(t('Off'))),
                        DropdownMenuItem(
                          value: 7,
                          child: Text(t('After {n} days', {'n': '7'})),
                        ),
                        DropdownMenuItem(
                          value: 14,
                          child: Text(t('After {n} days', {'n': '14'})),
                        ),
                        DropdownMenuItem(
                          value: 30,
                          child: Text(t('After {n} days', {'n': '30'})),
                        ),
                        DropdownMenuItem(
                          value: 90,
                          child: Text(t('After {n} days', {'n': '90'})),
                        ),
                      ],
                      onChanged: _busy
                          ? null
                          : (v) {
                              if (v != null) unawaited(_setAutoPurgeDays(v));
                            },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppTheme.zinc800),
            ],
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              _error!,
                              style: const TextStyle(color: AppTheme.danger),
                            ),
                          ),
                        )
                      : _tab == 1
                          ? (_hidden.isEmpty
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text(
                                      t('No hidden tracks.'),
                                      style: const TextStyle(
                                        color: AppTheme.zinc400,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 8),
                                  itemCount: _hidden.length,
                                  separatorBuilder: (_, _) => const Divider(
                                    height: 1,
                                    color: AppTheme.zinc800,
                                  ),
                                  itemBuilder: (context, index) {
                                    final tr = _hidden[index];
                                    final sub = [
                                      if (tr.artist.isNotEmpty) tr.artist,
                                      if (tr.album.isNotEmpty) tr.album,
                                    ].join(' · ');
                                    return ListTile(
                                      title: Text(
                                        tr.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                          color: AppTheme.zinc100,
                                        ),
                                      ),
                                      subtitle: Text(
                                        sub.isNotEmpty ? sub : tr.path,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.zinc400,
                                        ),
                                      ),
                                      trailing: OutlinedButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => _unhide(tr),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: AppTheme.accent400,
                                          side: const BorderSide(
                                            color: AppTheme.zinc800,
                                          ),
                                        ),
                                        icon: const Icon(
                                          AppIcons.eye,
                                          size: 15,
                                        ),
                                        label: Text(t('Unhide')),
                                      ),
                                    );
                                  },
                                ))
                          : _items.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  t('Trash is empty.'),
                                  style: const TextStyle(
                                    color: AppTheme.zinc400,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              itemCount: _items.length,
                              separatorBuilder: (_, _) => const Divider(
                                height: 1,
                                color: AppTheme.zinc800,
                              ),
                              itemBuilder: (context, index) {
                                final item = _items[index];
                                final sub = [
                                  if (item.artist.isNotEmpty) item.artist,
                                  if (item.album.isNotEmpty) item.album,
                                  _formatSize(item.size),
                                ].join(' · ');
                                return ListTile(
                                  title: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppTheme.zinc100,
                                    ),
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        sub,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: AppTheme.zinc400,
                                        ),
                                      ),
                                      Text(
                                        item.originalPath,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTheme.monoStyle(
                                          fontSize: 10.5,
                                          color: AppTheme.zinc500,
                                        ),
                                      ),
                                    ],
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: t('Restore'),
                                        onPressed: _busy
                                            ? null
                                            : () => _restore(item),
                                        icon: const Icon(
                                          AppIcons.restore,
                                          size: 18,
                                          color: AppTheme.accent400,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: t('Delete permanently'),
                                        onPressed: _busy
                                            ? null
                                            : () => _deletePermanently(item),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 18,
                                          color: AppTheme.danger,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
