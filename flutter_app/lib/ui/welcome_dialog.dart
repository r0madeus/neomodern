import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/neomodern_logo.dart';

Future<void> showWelcomeDialog({
  required BuildContext context,
  required PlayerController controller,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => WelcomeDialog(controller: controller),
  );
}

class WelcomeDialog extends StatefulWidget {
  const WelcomeDialog({
    super.key,
    required this.controller,
    this.onFetchDefaultDir,
    this.onAddAndScan,
    this.onPickDirectory,
    this.onDismiss,
  });

  final PlayerController controller;
  final Future<String?> Function()? onFetchDefaultDir;
  final Future<void> Function(String path)? onAddAndScan;
  final Future<String?> Function()? onPickDirectory;
  final Future<void> Function()? onDismiss;

  @override
  State<WelcomeDialog> createState() => _WelcomeDialogState();
}

class _WelcomeDialogState extends State<WelcomeDialog> {
  String? _defaultDir;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDefaultDir());
  }

  Future<void> _loadDefaultDir() async {
    try {
      final fetcher =
          widget.onFetchDefaultDir ?? widget.controller.fetchDefaultMusicDir;
      final dir = await fetcher();
      if (mounted) {
        setState(() {
          _defaultDir = dir;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _addAndScan(String path) async {
    setState(() => _busy = true);
    final adder = widget.onAddAndScan ?? widget.controller.addFolder;
    await adder(path);
    final dismisser = widget.onDismiss ?? widget.controller.dismissWelcome;
    await dismisser();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _chooseFolder() async {
    String? path;
    if (widget.onPickDirectory != null) {
      path = await widget.onPickDirectory!();
    } else {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: t('Select music folder'),
      );
      if (uri != null) {
        path = uri.isScheme('file') ? uri.toFilePath() : uri.toString();
      }
    }
    if (path != null && path.isNotEmpty) {
      await _addAndScan(path);
    }
  }

  Future<void> _skip() async {
    setState(() => _busy = true);
    final dismisser = widget.onDismiss ?? widget.controller.dismissWelcome;
    await dismisser();
    if (mounted) {
      Navigator.of(context).pop();
    }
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
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: AppTheme.accentMuted,
                      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    ),
                    alignment: Alignment.center,
                    child: const NeoModernLogo(
                      size: 22,
                      color: AppTheme.accent500,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('Welcome to NeoModern'),
                          style: AppTheme.displayStyle(
                            fontSize: 20,
                            color: AppTheme.editorialPaper,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          t('Set up your music library'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.zinc950.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: Column(
                  children: [
                    _WelcomeFeatureRow(
                      icon: AppIcons.songs,
                      title: t('Local & online music'),
                      subtitle: t(
                        'Play lossless local files or search and stream online tracks in one place.',
                      ),
                    ),
                    const SizedBox(height: 8),
                    _WelcomeFeatureRow(
                      icon: AppIcons.sparkles,
                      title: t('Smart tags & synced lyrics'),
                      subtitle: t(
                        'Auto-complete missing tags and covers via MusicBrainz and follow live lyrics.',
                      ),
                    ),
                    const SizedBox(height: 8),
                    _WelcomeFeatureRow(
                      icon: AppIcons.smartphone,
                      title: t('Profiles & Wi-Fi sync'),
                      subtitle: t(
                        'Keep separate favorites and podcasts per profile and sync or remote-control across devices.',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Text(
                t('Choose where NeoModern should scan your local music files. Your files stay in place.'),
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.zinc400,
                ),
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_defaultDir != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc950,
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(color: AppTheme.zinc800),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        AppIcons.folder,
                        size: 18,
                        color: AppTheme.accent500,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t('Detected Music Folder'),
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppTheme.zinc500,
                              ),
                            ),
                            Text(
                              _defaultDir!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.zinc100,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              else
                Text(
                  t('No default Music folder was detected automatically.'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc500,
                  ),
                ),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _skip,
                    child: Text(t('Skip')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _chooseFolder,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc800),
                    ),
                    icon: const Icon(AppIcons.folderOpen, size: 17),
                    label: Text(t('Choose Folder')),
                  ),
                  if (_defaultDir != null)
                    FilledButton.icon(
                      onPressed:
                          _busy ? null : () => _addAndScan(_defaultDir!),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.accent500,
                        foregroundColor: AppTheme.zinc950,
                      ),
                      icon: const Icon(AppIcons.play, size: 18),
                      label: Text(t('Add & Scan')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WelcomeFeatureRow extends StatelessWidget {
  const _WelcomeFeatureRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: AppTheme.accentMuted,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 14, color: AppTheme.accent400),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.zinc100,
                ),
              ),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.zinc400,
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
