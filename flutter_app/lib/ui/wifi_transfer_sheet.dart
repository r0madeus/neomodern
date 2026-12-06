import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the bidirectional manual Wi-Fi Track Transfer sheet (PC <-> Phone)
/// over the existing Noise-encrypted LAN sync link.
Future<void> showWifiTransferSheet({
  required BuildContext context,
  required PlayerController controller,
  String? peerName,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => WifiTransferSheet(
      controller: controller,
      peerName: peerName,
    ),
  );
}

class WifiTransferSheet extends StatefulWidget {
  const WifiTransferSheet({
    super.key,
    required this.controller,
    this.peerName,
  });

  final PlayerController controller;
  final String? peerName;

  @override
  State<WifiTransferSheet> createState() => _WifiTransferSheetState();
}

class _WifiTransferSheetState extends State<WifiTransferSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  int _tab = 0; // 0 = From PC (pull), 1 = Send to PC (push)
  List<UiTransferTrackInfo> _pcResults = const [];
  List<UiTrackRow> _localResults = const [];
  final Set<int> _busyIds = <int>{};
  final Set<int> _doneIds = <int>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_search(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), () {
      unawaited(_search(value));
    });
  }

  void _switchTab(int next) {
    if (_tab == next) return;
    setState(() {
      _tab = next;
      _error = null;
      _doneIds.clear();
    });
    unawaited(_search(_searchCtrl.text));
  }

  Future<void> _search(String query) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    if (_tab == 0) {
      final rows = await widget.controller.transferSearch(query, limit: 40);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _pcResults = rows ?? const [];
        if (rows == null) {
          _error = widget.controller.lastError ??
              t('Could not reach the paired computer.');
        }
      });
    } else {
      try {
        final rows = await widget.controller.searchTracks(query, limit: 40);
        if (!mounted) return;
        setState(() {
          _loading = false;
          _localResults = rows;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _localResults = const [];
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _pull(UiTransferTrackInfo track) async {
    final id = track.trackId.toInt();
    if (_busyIds.contains(id)) return;
    setState(() {
      _busyIds.add(id);
      _error = null;
    });
    final savedPath = await widget.controller.transferPullTrack(track.trackId);
    if (!mounted) return;
    setState(() {
      _busyIds.remove(id);
      if (savedPath != null) {
        _doneIds.add(id);
      } else {
        _error = widget.controller.lastError ?? t('Track transfer failed.');
      }
    });
    if (savedPath != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Copied "{title}" to this device', {'title': track.title}),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _push(UiTrackRow track) async {
    final id = track.id.toInt();
    if (_busyIds.contains(id)) return;
    setState(() {
      _busyIds.add(id);
      _error = null;
    });
    final savedPath = await widget.controller.transferPushTrack(track.id);
    if (!mounted) return;
    setState(() {
      _busyIds.remove(id);
      if (savedPath != null) {
        _doneIds.add(id);
      } else {
        _error = widget.controller.lastError ?? t('Track transfer failed.');
      }
    });
    if (savedPath != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('Sent "{title}" to PC', {'title': track.title})),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  String _formatSize(BigInt bytes) {
    final b = bytes.toInt();
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.peerName != null && widget.peerName!.isNotEmpty
        ? '${t('Wi-Fi Transfer')} · ${widget.peerName!}'
        : t('Wi-Fi Transfer');

    return Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.zinc800),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 580),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 10),
              child: Row(
                children: [
                  Icon(
                    _tab == 0 ? AppIcons.download : AppIcons.upload,
                    size: 19,
                    color: AppTheme.accent400,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: 20,
                        color: AppTheme.zinc100,
                      ),
                    ),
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
                    label: Text(t('From PC')),
                    selected: _tab == 0,
                    onSelected: (_) => _switchTab(0),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text(t('Send to PC')),
                    selected: _tab == 1,
                    onSelected: (_) => _switchTab(1),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: TextField(
                controller: _searchCtrl,
                onChanged: _onQueryChanged,
                style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc100),
                decoration: InputDecoration(
                  hintText: _tab == 0
                      ? t('Search songs on your computer...')
                      : t('Search songs on this device...'),
                  hintStyle: const TextStyle(color: AppTheme.zinc500),
                  prefixIcon: const Icon(AppIcons.search, size: 17),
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
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  _error!,
                  style: const TextStyle(fontSize: 12.5, color: AppTheme.danger),
                ),
              ),
            const Divider(height: 1, color: AppTheme.zinc800),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _tab == 0
                      ? (_pcResults.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  t('No matching tracks on computer.'),
                                  style: const TextStyle(
                                    color: AppTheme.zinc400,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              itemCount: _pcResults.length,
                              separatorBuilder: (_, _) => const Divider(
                                height: 1,
                                color: AppTheme.zinc800,
                              ),
                              itemBuilder: (context, index) {
                                final tr = _pcResults[index];
                                final id = tr.trackId.toInt();
                                final busy = _busyIds.contains(id);
                                final done = _doneIds.contains(id);
                                final sub = [
                                  if (tr.artist.isNotEmpty) tr.artist,
                                  if (tr.album.isNotEmpty) tr.album,
                                  _formatSize(tr.size),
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
                                    sub,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.zinc400,
                                    ),
                                  ),
                                  trailing: busy
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : done
                                          ? const Icon(
                                              AppIcons.saveChecked,
                                              size: 20,
                                              color: AppTheme.accent400,
                                            )
                                          : IconButton(
                                              tooltip: t('Copy to this device'),
                                              onPressed: () => _pull(tr),
                                              icon: const Icon(
                                                AppIcons.download,
                                                size: 18,
                                                color: AppTheme.accent400,
                                              ),
                                            ),
                                );
                              },
                            ))
                      : (_localResults.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  t('No matching songs on this device.'),
                                  style: const TextStyle(
                                    color: AppTheme.zinc400,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              itemCount: _localResults.length,
                              separatorBuilder: (_, _) => const Divider(
                                height: 1,
                                color: AppTheme.zinc800,
                              ),
                              itemBuilder: (context, index) {
                                final tr = _localResults[index];
                                final id = tr.id.toInt();
                                final busy = _busyIds.contains(id);
                                final done = _doneIds.contains(id);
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
                                  trailing: busy
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : done
                                          ? const Icon(
                                              AppIcons.saveChecked,
                                              size: 20,
                                              color: AppTheme.accent400,
                                            )
                                          : IconButton(
                                              tooltip: t('Send to PC (Wi-Fi)'),
                                              onPressed: () => _push(tr),
                                              icon: const Icon(
                                                AppIcons.upload,
                                                size: 18,
                                                color: AppTheme.accent400,
                                              ),
                                            ),
                                );
                              },
                            )),
            ),
          ],
        ),
      ),
    );
  }
}
