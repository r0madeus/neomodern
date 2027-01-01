import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/flatpak.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Formats downloaded/total byte counts into a concise MB string.
String formatUpdateBytes(int received, int? total) {
  final recMb = (received / (1024 * 1024)).toStringAsFixed(1);
  if (total != null && total > 0) {
    final totMb = (total / (1024 * 1024)).toStringAsFixed(1);
    final pct = ((received / total).clamp(0.0, 1.0) * 100).round();
    return '$recMb / $totMb MB ($pct%)';
  }
  return '$recMb MB';
}

/// Editorial Catalog top notification strip for available in-app updates.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.controller,
    this.compact = false,
  });

  final PlayerController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (!controller.showUpdateBanner) return const SizedBox.shrink();
    final info = controller.updateInfo;
    if (info == null || !info.updateAvailable) return const SizedBox.shrink();

    final version = info.version ?? '';
    final downloading = controller.downloadingUpdate;
    final downloaded = controller.downloadedUpdatePath != null;
    final error = controller.updateError;
    final notice = controller.updateNotice;
    final fraction = controller.updateDownloadFraction;

    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: AppTheme.zinc900,
        border: Border(bottom: BorderSide(color: AppTheme.zinc800)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 12 : 16,
              vertical: compact ? 8 : 7,
            ),
            child: Row(
              children: [
                Icon(
                  error != null
                      ? AppIcons.warning
                      : AppIcons.download,
                  size: 15,
                  color: error != null
                      ? AppTheme.danger
                      : AppTheme.accent500,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              downloading
                                  ? t('Downloading {progress}', {
                                      'progress': formatUpdateBytes(
                                        controller.updateDownloadReceived,
                                        controller.updateDownloadTotal,
                                      ),
                                    })
                                  : t('NeoModern {version} is available', {
                                      'version': 'v$version',
                                    }),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.zinc100,
                              ),
                            ),
                          ),
                          if (!downloading && version.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.accentMuted,
                                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                                border: Border.all(
                                  color: AppTheme.accent500.withAlpha(80),
                                ),
                              ),
                              child: Text(
                                'v$version',
                                style: AppTheme.monoStyle(
                                  fontSize: 10.5,
                                  color: AppTheme.accent400,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            error,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppTheme.danger,
                            ),
                          ),
                        )
                      else if (notice != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            t(notice),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (info.installable)
                  FilledButton(
                    onPressed:
                        downloading ? null : controller.downloadAndInstallUpdate,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                      disabledBackgroundColor: AppTheme.zinc800,
                      disabledForegroundColor: AppTheme.zinc500,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 28),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      downloading
                          ? t('Downloading update...')
                          : error != null
                              ? t('Retry')
                              : downloaded
                                  ? t('Install')
                                  : t('Update'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                else if (Flatpak.isActive)
                  OutlinedButton(
                    onPressed: controller.openFlathubPage,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc700),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 28),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      t('Open Flathub'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  )
                else if (info.url != null && info.url!.isNotEmpty)
                  OutlinedButton(
                    onPressed: controller.openUpdateReleasePage,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc700),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      minimumSize: const Size(0, 28),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(
                      t('View Release'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                if (!downloading) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: t('Dismiss'),
                    iconSize: 15,
                    padding: const EdgeInsets.all(4),
                    constraints: const BoxConstraints(),
                    color: AppTheme.zinc400,
                    icon: const Icon(AppIcons.close),
                    onPressed: controller.dismissUpdateBanner,
                  ),
                ],
              ],
            ),
          ),
          if (downloading)
            LinearProgressIndicator(
              value: fraction,
              minHeight: 2,
              backgroundColor: AppTheme.zinc800,
              valueColor: const AlwaysStoppedAnimation<Color>(
                AppTheme.accent500,
              ),
            ),
        ],
      ),
    );
  }
}
