import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/update_installer.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';

Future<void> showProblemReportDialog(
  BuildContext context,
  PlayerController controller,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => ProblemReportDialog(controller: controller),
  );
}

class ProblemReportDialog extends StatefulWidget {
  const ProblemReportDialog({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<ProblemReportDialog> createState() => _ProblemReportDialogState();
}

class _ProblemReportDialogState extends State<ProblemReportDialog> {
  UiProblemReport? _report;
  bool _loading = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rep = await widget.controller.buildProblemReport();
    if (!mounted) return;
    setState(() {
      _report = rep;
      _loading = false;
      if (rep == null) {
        _status = friendlyErrorMessage(
          widget.controller.lastError ?? t('Could not build problem report.'),
        );
      }
    });
  }

  Future<void> _copy() async {
    final text = _report?.report;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _status = t('Copied report to clipboard.'));
  }

  Future<void> _save() async {
    final text = _report?.report;
    if (text == null) return;
    try {
      final bytes = Uint8List.fromList(utf8.encode(text));
      final savedUri = await FilePicker.saveFile(
        dialogTitle: t('Save Problem Report'),
        fileName: 'neomodern-problem-report.txt',
        bytes: bytes,
      );
      if (savedUri == null) return;
      final outPath = savedUri.isScheme('file')
          ? savedUri.toFilePath()
          : savedUri.toString();
      if (!Platform.isAndroid && !Platform.isIOS && outPath.isNotEmpty) {
        await File(outPath).writeAsBytes(bytes, flush: true);
      }
      if (!mounted) return;
      setState(() => _status = t('Saved report to {path}', {'path': outPath}));
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = friendlyErrorMessage(e.toString()));
    }
  }

  Future<void> _openGithub() async {
    final raw = _report?.issueUrl;
    if (raw == null || raw.isEmpty) return;
    await UpdateInstaller.openReleaseUrl(raw);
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
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.all(20),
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
                          t('Problem Report'),
                          style: AppTheme.displayStyle(
                            fontSize: 19,
                            color: AppTheme.zinc100,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          t('Home folder paths are replaced with ~ before sharing.'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(AppIcons.close, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc950,
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(color: AppTheme.zinc800),
                  ),
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : SingleChildScrollView(
                          child: SelectableText(
                            _report?.report ?? '',
                            style: AppTheme.monoStyle(
                              fontSize: 11.5,
                              color: AppTheme.zinc300,
                            ),
                          ),
                        ),
                ),
              ),
              if (_status != null) ...[
                const SizedBox(height: 8),
                Text(
                  _status!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.accent400,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    onPressed: _report == null ? null : _save,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc800),
                    ),
                    icon: const Icon(AppIcons.download, size: 16),
                    label: Text(t('Save')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _report == null ? null : _openGithub,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc800),
                    ),
                    icon: const Icon(AppIcons.externalLink, size: 16),
                    label: Text(t('Report on GitHub')),
                  ),
                  FilledButton.icon(
                    onPressed: _report == null ? null : _copy,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                    ),
                    icon: const Icon(AppIcons.copy, size: 16),
                    label: Text(
                      t('Copy'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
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
