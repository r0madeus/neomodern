import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Displays a clean K30 Editorial dialog listing desktop keyboard shortcuts
/// and power-user tips (`?` or `F1`).
Future<void> showShortcutsDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => const ShortcutsDialog(),
  );
}

class ShortcutsDialog extends StatelessWidget {
  const ShortcutsDialog({super.key});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500, maxHeight: 580),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    AppIcons.terminal,
                    size: 19,
                    color: AppTheme.accent400,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('Keyboard Shortcuts & Tips'),
                      style: AppTheme.displayStyle(
                        fontSize: 21,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: t('Close'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      AppIcons.close,
                      size: 18,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _SectionLabel(t('Playback')),
                      _ShortcutRow('Space', t('Play / Pause')),
                      _ShortcutRow('← / →', t('Seek backward / forward 5s')),
                      _ShortcutRow(
                        'Ctrl + ← / →',
                        t('Previous / Next track'),
                      ),
                      _ShortcutRow('Ctrl + ↑ / ↓', t('Volume up / down')),
                      _ShortcutRow('M', t('Mute / Unmute')),
                      _ShortcutRow('S', t('Toggle shuffle')),
                      _ShortcutRow('R', t('Cycle repeat mode')),
                      const SizedBox(height: 14),
                      _SectionLabel(t('Navigation & Library')),
                      _ShortcutRow('Ctrl + K', t('Focus search')),
                      _ShortcutRow('Ctrl + O', t('Open audio file or folder')),
                      _ShortcutRow(
                        'Shift / Ctrl + Click',
                        t('Select multiple tracks in Songs'),
                      ),
                      _ShortcutRow(
                        t('Right-click'),
                        t('Track actions, tag editor & queue'),
                      ),
                      _ShortcutRow('? / F1', t('Show this shortcuts guide')),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(t('Close')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text.toUpperCase(),
        style: AppTheme.monoStyle(
          fontSize: 10.5,
          letterSpacing: 1.0,
          color: AppTheme.zinc500,
        ),
      ),
    );
  }
}

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow(this.keys, this.description);

  final String keys;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              description,
              style: const TextStyle(
                fontSize: 13,
                color: AppTheme.zinc200,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppTheme.zinc950,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(color: AppTheme.hairline),
            ),
            child: Text(
              keys,
              style: AppTheme.monoStyle(
                fontSize: 11,
                color: AppTheme.zinc300,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
