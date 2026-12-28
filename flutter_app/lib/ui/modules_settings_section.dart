import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/sources_view.dart';

/// Unified "Modules & Extensions" settings panel (K29/K30).
///
/// Renders Core Modules and External Providers as clean sibling cards
/// without nested containers, using Editorial Catalog typography and
/// sage-mineral switches.
class ModulesSettingsSection extends StatelessWidget {
  const ModulesSettingsSection({
    super.key,
    required this.controller,
  });

  final PlayerController controller;

  Widget _switch({
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Transform.scale(
      scale: 0.84,
      alignment: Alignment.centerRight,
      child: Switch(
        value: value,
        onChanged: onChanged,
        activeThumbColor: AppTheme.zinc950,
        activeTrackColor: AppTheme.accent500,
        inactiveThumbColor: AppTheme.zinc400,
        inactiveTrackColor: AppTheme.zinc800,
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final net = controller.netSettings;
    final offline = net?.offlineMode ?? controller.offlineMode;
    final partyOn = controller.partyStatus?.enabled ?? false;
    final pairedCount = controller.syncStatus?.peers.length ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppTheme.zinc900,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(color: AppTheme.hairline),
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
                          t('Modules & Extensions'),
                          style: AppTheme.displayStyle(
                            fontSize: 20,
                            color: AppTheme.editorialPaper,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          offline
                              ? t('Offline mode active — network modules are paused')
                              : t('Toggle built-in modules and external providers'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (offline)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.05),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: AppTheme.hairline),
                      ),
                      child: Text(
                        t('OFFLINE'),
                        style: AppTheme.monoStyle(
                          fontSize: 10,
                          color: AppTheme.zinc400,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              _ModuleRow(
                icon: AppIcons.lyrics,
                title: t('Synced Lyrics'),
                subtitle: t('LRCLIB synced & plain lyrics and local .lrc files'),
                trailing: _switch(
                  value: net?.lyrics ?? true,
                  onChanged: offline
                      ? null
                      : (v) => controller.setNetFeature('lyrics', v),
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.podcasts,
                title: t('Podcasts'),
                subtitle: t('RSS/OPML feeds, directory search, artwork and downloads'),
                trailing: _switch(
                  value: net?.podcasts ?? true,
                  onChanged: offline
                      ? null
                      : (v) => controller.setNetFeature('podcasts', v),
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.albums,
                title: t('Metadata & Artist Info'),
                subtitle: t('MusicBrainz album tags, tracklists, and artist info'),
                trailing: _switch(
                  value: net?.metadata ?? true,
                  onChanged: offline
                      ? null
                      : (v) => controller.setNetFeature('metadata', v),
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.sources,
                title: t('External Sources'),
                subtitle: Platform.isAndroid
                    ? t('Allow configured HTTP/JSON and OpenSubsonic providers')
                    : t('Allow configured HTTP/JSON, OpenSubsonic, and CLI providers'),
                trailing: _switch(
                  value: net?.online ?? true,
                  onChanged: offline
                      ? null
                      : (v) => controller.setNetFeature('online', v),
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.queue,
                title: t('Party Queue (Jam)'),
                subtitle: t('Host a LAN Jam so nearby devices can queue songs'),
                trailing: _switch(
                  value: partyOn,
                  onChanged: controller.setPartyEnabled,
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.refresh,
                title: t('Release Updates'),
                subtitle: t('Check GitHub Releases for new Neomodern builds'),
                trailing: _switch(
                  value: net?.updates ?? true,
                  onChanged: offline
                      ? null
                      : (v) => controller.setNetFeature('updates', v),
                ),
              ),
              const Divider(height: 16, color: AppTheme.hairline),
              _ModuleRow(
                icon: AppIcons.cloud,
                title: t('LAN Sync & Remote'),
                subtitle: pairedCount > 0
                    ? t('{n} paired device(s) on local Wi-Fi', {
                        'n': pairedCount,
                      })
                    : t('Manage paired devices in the Sync tab'),
                trailing: Text(
                  pairedCount > 0 ? '$pairedCount' : '—',
                  style: AppTheme.monoStyle(
                    fontSize: 12,
                    color: pairedCount > 0
                        ? AppTheme.accent400
                        : AppTheme.zinc500,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ExternalSourcesSettingsSection(controller: controller),
      ],
    );
  }
}

class _ModuleRow extends StatelessWidget {
  const _ModuleRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 17, color: AppTheme.zinc400),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.zinc100,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.zinc400,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        trailing,
      ],
    );
  }
}
