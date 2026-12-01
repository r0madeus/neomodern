import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/state/system_tools.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/online_queue_menu.dart';

class ExternalSourcesSettingsSection extends StatefulWidget {
  const ExternalSourcesSettingsSection({
    super.key,
    required this.controller,
    this.onDetectSystemTools,
    this.onAttachDetectedTools,
    this.isAndroidOverride,
  });

  final PlayerController controller;
  final DetectedSystemTools Function()? onDetectSystemTools;
  final Future<void> Function(DetectedSystemTools tools)? onAttachDetectedTools;
  final bool? isAndroidOverride;

  @override
  State<ExternalSourcesSettingsSection> createState() =>
      _ExternalSourcesSettingsSectionState();
}

class _ExternalSourcesSettingsSectionState
    extends State<ExternalSourcesSettingsSection> {
  bool _attachingTools = false;

  bool get _isAndroid => widget.isAndroidOverride ?? Platform.isAndroid;

  @override
  void initState() {
    super.initState();
    if (!_isAndroid &&
        (widget.onDetectSystemTools != null ||
            !widget.controller.systemToolsChecked)) {
      widget.controller.refreshDetectedSystemTools(
        detector: widget.onDetectSystemTools,
        notify: false,
      );
    }
  }

  Future<void> _attachTools(DetectedSystemTools tools) async {
    if (_attachingTools) return;
    setState(() => _attachingTools = true);
    try {
      if (widget.onAttachDetectedTools != null) {
        await widget.onAttachDetectedTools!(tools);
      }
      await widget.controller.attachDetectedSystemTools(tools);
    } finally {
      if (mounted) {
        setState(() => _attachingTools = false);
      }
    }
  }

  Future<void> _showAddDialog(BuildContext context) async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    String? error;
    var saving = false;

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          backgroundColor: AppTheme.zinc900,
          title: const Text('Add External Source'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Configure a neutral external provider: HTTP/JSON (http:// or https://), OpenSubsonic / Navidrome (subsonic://user:pass@host or subsonics://), or a desktop CLI/JSON adapter (cli:/path/to/adapter).',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppTheme.zinc400,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  enabled: !saving,
                  decoration: const InputDecoration(
                    labelText: 'Name',
                    hintText: 'Navidrome / Local Bridge',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: urlCtrl,
                  enabled: !saving,
                  decoration: const InputDecoration(
                    labelText: 'Endpoint',
                    hintText: 'subsonics://user:pass@host:4533',
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.danger,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      setState(() {
                        saving = true;
                        error = null;
                      });
                      final err = await widget.controller.addSourceProvider(
                        nameCtrl.text,
                        urlCtrl.text,
                      );
                      if (!context.mounted) return;
                      if (err != null) {
                        setState(() {
                          saving = false;
                          error = err;
                        });
                      } else {
                        Navigator.of(context).pop();
                      }
                    },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );

    nameCtrl.dispose();
    urlCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;

    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final providers = ctrl.sourceProviders;
        final showSystemToolsCard =
            !_isAndroid && ctrl.hasUnconfiguredDetectedSystemTools;

        return Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppTheme.zinc900,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.zinc800),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('External Sources (HTTP/JSON)'),
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.zinc100,
                          ),
                        ),
                        Text(
                          t('Optional external catalog and stream providers'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () => _showAddDialog(context),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                    ),
                    icon: const Icon(AppIcons.plus, size: 17),
                    label: Text(
                      t('Add Source'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              if (showSystemToolsCard) ...[
                const SizedBox(height: 14),
                _SystemToolsSuggestionCard(
                  tools: ctrl.detectedSystemTools,
                  attaching: _attachingTools,
                  onAttach: () => _attachTools(ctrl.detectedSystemTools),
                  onDismiss: ctrl.dismissDetectedSystemTools,
                ),
              ],
              const SizedBox(height: 14),
              if (providers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    t('No external sources configured. Add a neutral HTTP/JSON provider (e.g. self-hosted bridge) to search and stream external catalogs.'),
                    style: const TextStyle(
                        fontSize: 13, color: AppTheme.zinc400),
                  ),
                )
              else
                for (var i = 0; i < providers.length; i++) ...[
                  if (i > 0) const Divider(height: 12, color: AppTheme.zinc800),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.hub_rounded,
                          size: 18,
                          color: AppTheme.accent500,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                providers[i].name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                              Text(
                                providers[i].baseUrl,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: providers[i].enabled,
                          onChanged: (enabled) => ctrl.toggleSourceProvider(
                            providers[i].id,
                            enabled,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Remove source',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(
                            AppIcons.delete,
                            size: 18,
                            color: AppTheme.zinc400,
                          ),
                          onPressed: () =>
                              ctrl.removeSourceProvider(providers[i].id),
                        ),
                      ],
                    ),
                  ),
                ],
            ],
          ),
        );
      },
    );
  }
}

class _SystemToolsSuggestionCard extends StatelessWidget {
  const _SystemToolsSuggestionCard({
    required this.tools,
    required this.attaching,
    required this.onAttach,
    required this.onDismiss,
  });

  final DetectedSystemTools tools;
  final bool attaching;
  final VoidCallback onAttach;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.zinc950,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTheme.accent500.withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                AppIcons.terminal,
                size: 18,
                color: AppTheme.accent500,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('Detected on this system: {tools}', {
                        'tools': tools.names.join(' / '),
                      }),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      t('Add as external tool? NeoModern never downloads these tools automatically.'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: attaching ? null : onAttach,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                child: Text(
                  t('Add detected tools'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: attaching ? null : onDismiss,
                child: Text(t('Dismiss')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SourcesView extends StatefulWidget {
  const SourcesView({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<SourcesView> createState() => _SourcesViewState();
}

class _SourcesViewState extends State<SourcesView> {
  final TextEditingController _queryCtrl = TextEditingController();
  String? _selectedProviderId;
  bool _searching = false;
  String? _error;
  List<UiExternalTrack> _results = const [];
  bool _searchedOnce = false;

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  String? _activeProviderId(List<UiSourceProvider> enabled) {
    if (enabled.isEmpty) return null;
    if (_selectedProviderId != null &&
        enabled.any((p) => p.id == _selectedProviderId)) {
      return _selectedProviderId;
    }
    return enabled.first.id;
  }

  Future<void> _runSearch(String providerId) async {
    final query = _queryCtrl.text.trim();
    if (query.isEmpty) return;
    setState(() {
      _searching = true;
      _error = null;
      _searchedOnce = true;
    });
    try {
      final items = await widget.controller.searchExternalSource(
        providerId,
        query,
        limit: 30,
      );
      if (!mounted) return;
      setState(() {
        _searching = false;
        _results = items;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _error = e.toString();
        _results = const [];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.controller.enabledSourceProviders;
    final activeId = _activeProviderId(enabled);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 14),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('Sources'),
                      style: AppTheme.displayStyle(
                        fontSize: 26,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      t('Search and stream from configured HTTP/JSON providers'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              if (enabled.length > 1 && activeId != null)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: DropdownButton<String>(
                    value: activeId,
                    dropdownColor: AppTheme.zinc900,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final p in enabled)
                        DropdownMenuItem(
                          value: p.id,
                          child: Text(p.name),
                        ),
                    ],
                    onChanged: (id) {
                      if (id != null) {
                        setState(() => _selectedProviderId = id);
                      }
                    },
                  ),
                ),
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: TextField(
                    controller: _queryCtrl,
                    enabled: activeId != null && !_searching,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: t('Search external catalog...'),
                      prefixIcon: const Icon(
                        AppIcons.search,
                        size: 18,
                        color: AppTheme.zinc500,
                      ),
                    ),
                    onSubmitted: (_) {
                      if (activeId != null) _runSearch(activeId);
                    },
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: activeId != null && !_searching
                    ? () => _runSearch(activeId)
                    : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                child: Text(
                  t('Search'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: AppTheme.zinc800),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 13, color: AppTheme.danger),
            ),
          ),
        Expanded(
          child: activeId == null
              ? Center(
                  child: Text(
                    t('Enable an external source in Settings to search and stream.'),
                    style: const TextStyle(color: AppTheme.zinc400),
                  ),
                )
              : _searching
                  ? const Center(child: CircularProgressIndicator())
                  : !_searchedOnce
                      ? Center(
                          child: Text(
                            t('Enter a query above to search this provider.'),
                            style:
                                const TextStyle(color: AppTheme.zinc400),
                          ),
                        )
                      : _results.isEmpty
                          ? Center(
                              child: Text(
                                t('No matching tracks found.'),
                                style: const TextStyle(
                                    color: AppTheme.zinc400),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 12,
                              ),
                              itemCount: _results.length,
                              separatorBuilder: (_, _) => const Divider(
                                height: 1,
                                color: AppTheme.zinc800,
                              ),
                              itemBuilder: (context, index) {
                                final track = _results[index];
                                return ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  leading: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: AppTheme.zinc900,
                                      borderRadius: BorderRadius.circular(6),
                                      border:
                                          Border.all(color: AppTheme.zinc800),
                                    ),
                                    child: const Icon(
                                      AppIcons.songs,
                                      color: AppTheme.accent500,
                                      size: 20,
                                    ),
                                  ),
                                  title: Text(
                                    track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppTheme.zinc100,
                                    ),
                                  ),
                                  subtitle: Text(
                                    track.album != null &&
                                            track.album!.isNotEmpty
                                        ? '${track.artist} · ${track.album}'
                                        : track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.zinc400,
                                    ),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (track.durationMs != null)
                                        Text(
                                          formatDurationMs(track.durationMs),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.zinc500,
                                            fontFeatures: [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      const SizedBox(width: 8),
                                      if (widget.controller
                                          .isLoadingExternalTrack(track))
                                        const Padding(
                                          padding: EdgeInsets.all(10),
                                          child: SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          ),
                                        )
                                      else ...[
                                        IconButton(
                                          tooltip: 'Play stream',
                                          icon: const Icon(
                                            AppIcons.play,
                                            color: AppTheme.accent500,
                                          ),
                                          onPressed: () => widget.controller
                                              .playExternalTrack(track),
                                        ),
                                        OnlineTrackQueueMenu.external(
                                          controller: widget.controller,
                                          track: track,
                                        ),
                                      ],
                                    ],
                                  ),
                                  onTap: () => widget.controller
                                      .playExternalTrack(track),
                                );
                              },
                            ),
        ),
      ],
    );
  }
}
