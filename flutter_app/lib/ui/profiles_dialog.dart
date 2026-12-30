import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/profile_avatar.dart';

Color parseProfileColor(String hex) {
  final cleaned = hex.trim().replaceFirst('#', '');
  if (cleaned.length == 6) {
    final value = int.tryParse('FF$cleaned', radix: 16);
    if (value != null) return Color(value);
  }
  return AppTheme.accent500;
}

class ProfileBadgeButton extends StatelessWidget {
  const ProfileBadgeButton({
    super.key,
    required this.controller,
    required this.onTap,
  });

  final PlayerController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = controller.activeProfile;
    final name = active?.name ?? t('Profile');
    final dotColor =
        active != null ? parseProfileColor(active.color) : AppTheme.accent500;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Material(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          hoverColor: AppTheme.zinc800,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(color: AppTheme.zinc800),
            ),
            child: Row(
              children: [
                ProfileAvatar(
                  profileId: active?.id.toInt() ?? 0,
                  name: name,
                  color: dotColor,
                  size: 26,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.zinc100,
                    ),
                  ),
                ),
                if (active?.hasPin == true) ...[
                  const Icon(
                    AppIcons.lock,
                    size: 13.5,
                    color: AppTheme.zinc500,
                  ),
                  const SizedBox(width: 6),
                ],
                const Icon(
                  AppIcons.swapHoriz,
                  size: 16,
                  color: AppTheme.zinc400,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showProfilesDialog(
  BuildContext context,
  PlayerController controller,
) {
  return showDialog<void>(
    context: context,
    builder: (context) => ProfilesDialog(controller: controller),
  );
}

Future<bool> _pickProfilePhotoFile(int profileId) async {
  final picked = await FilePicker.pickFiles(
    type: FileType.image,
    dialogTitle: t('Choose profile photo'),
  );
  if (picked.isEmpty) return false;
  final path = picked.first.path;
  if (path == null || path.isEmpty) return false;
  final saved = await ProfileAvatarStore.setAvatar(profileId, path);
  return saved != null;
}

/// Editorial welcome card shown right after creating a new profile.
/// Explains what is personal vs shared and lets the user set a profile photo.
Future<void> showProfileWelcomeDialog(
  BuildContext context,
  UiProfile profile,
) {
  final color = parseProfileColor(profile.color);
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.zinc800),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: ProfileAvatar(
                  profileId: profile.id.toInt(),
                  name: profile.name,
                  color: color,
                  size: 64,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                t('Welcome, {name}!', {'name': profile.name}),
                textAlign: TextAlign.center,
                style: AppTheme.displayStyle(
                  fontSize: 21,
                  color: AppTheme.editorialPaper,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                t('Your personal listening space is ready.'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  color: AppTheme.zinc400,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.zinc950.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: Column(
                  children: [
                    _ProfileWelcomeBullet(
                      icon: AppIcons.star,
                      title: t('Personal favorites, playlists & Recap'),
                      subtitle: t(
                        'Your likes, playlists, queue, and listening stats stay separate from other profiles.',
                      ),
                    ),
                    const SizedBox(height: 10),
                    _ProfileWelcomeBullet(
                      icon: AppIcons.folder,
                      title: t('Shared music library'),
                      subtitle: t(
                        'Music folders already added on this device are immediately ready to play.',
                      ),
                    ),
                    const SizedBox(height: 10),
                    _ProfileWelcomeBullet(
                      icon: AppIcons.lock,
                      title: t('Optional PIN & photo'),
                      subtitle: t(
                        'Personalize your avatar or add a PIN anytime from Profiles.',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () =>
                        unawaited(_pickProfilePhotoFile(profile.id.toInt())),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.zinc100,
                      side: const BorderSide(color: AppTheme.zinc800),
                    ),
                    icon: const Icon(AppIcons.camera, size: 16),
                    label: Text(t('Set photo')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                    ),
                    child: Text(
                      t('Start listening'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _ProfileWelcomeBullet extends StatelessWidget {
  const _ProfileWelcomeBullet({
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
          width: 28,
          height: 28,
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
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.zinc400,
                  height: 1.32,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class ProfilesDialog extends StatefulWidget {
  const ProfilesDialog({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<ProfilesDialog> createState() => _ProfilesDialogState();
}

class _ProfilesDialogState extends State<ProfilesDialog> {
  final TextEditingController _newNameCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _newNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _createProfile() async {
    final name = _newNameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = t('Enter a profile name.'));
      return;
    }
    final beforeIds = (widget.controller.profilesState?.profiles ?? const [])
        .map((p) => p.id)
        .toSet();
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.createProfile(name);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
      if (err == null) {
        _newNameCtrl.clear();
      }
    });
    if (err == null) {
      final after = widget.controller.profilesState?.profiles ?? const [];
      UiProfile? created;
      for (final p in after) {
        if (!beforeIds.contains(p.id)) {
          created = p;
          break;
        }
      }
      created ??= after.cast<UiProfile?>().lastWhere(
            (p) => p?.name == name,
            orElse: () => null,
          );
      if (created != null && mounted) {
        await showProfileWelcomeDialog(context, created);
      }
    }
  }

  Future<void> _managePhoto(UiProfile profile) async {
    final id = profile.id.toInt();
    final hasPhoto = await ProfileAvatarStore.hasAvatar(id);
    if (!mounted) return;
    if (!hasPhoto) {
      await _pickProfilePhotoFile(id);
      return;
    }
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(t('Profile photo')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ProfileAvatar(
              profileId: id,
              name: profile.name,
              color: parseProfileColor(profile.color),
              size: 72,
            ),
            const SizedBox(height: 12),
            Text(
              profile.name,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc100,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('remove'),
            child: Text(
              t('Remove photo'),
              style: const TextStyle(color: AppTheme.danger),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('change'),
            child: Text(t('Change photo')),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'remove') {
      await ProfileAvatarStore.clearAvatar(id);
    } else if (action == 'change') {
      await _pickProfilePhotoFile(id);
    }
  }

  Future<void> _switchTo(UiProfile profile) async {
    String? pin;
    if (profile.hasPin) {
      pin = await _promptForPin(
        context,
        title: t('Enter PIN for {name}', {'name': profile.name}),
        confirmLabel: t('Switch'),
      );
      if (pin == null || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.switchProfile(profile.id, pin: pin);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _busy = false;
        _error = err;
      });
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _renameProfile(UiProfile profile) async {
    final ctrl = TextEditingController(text: profile.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(t('Rename Profile')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: t('Profile name')),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(ctrl.text.trim()),
            child: Text(t('Save')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (newName == null || newName.isEmpty || newName == profile.name) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.renameProfile(profile.id, newName);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  Future<void> _managePin(UiProfile profile) async {
    final result = await _showPinManageDialog(context, profile);
    if (result == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.setProfilePin(
      profile.id,
      result.clearPin ? null : result.pin,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  Future<void> _deleteProfile(UiProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(t('Delete Profile')),
        content: Text(
          t(
            'Delete "{name}" and its favorites, podcasts, playlists, and listening history?',
            {'name': profile.name},
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.deleteProfile(profile.id);
    if (err == null) {
      unawaited(ProfileAvatarStore.clearAvatar(profile.id.toInt()));
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.profilesState;
        final profiles = state?.profiles ?? const <UiProfile>[];
        final activeId = state?.active;
        final maxProfiles = state?.maxProfiles ?? 8;
        final canCreate = profiles.length < maxProfiles;

        return Dialog(
          backgroundColor: AppTheme.zinc900,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            side: const BorderSide(color: AppTheme.zinc800),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 600),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(
                        t('Profiles'),
                        style: AppTheme.displayStyle(
                          fontSize: 20,
                          color: AppTheme.editorialPaper,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(AppIcons.close, size: 18),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    t('Each profile keeps its own queue, favorites, podcasts, playlists, and listening history.'),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.zinc400,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.danger.withAlpha(32),
                        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                        border: Border.all(
                          color: AppTheme.danger.withAlpha(90),
                        ),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.danger,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: profiles.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final p = profiles[index];
                        final isActive = p.id == activeId;
                        final color = parseProfileColor(p.color);
                        return Container(
                          decoration: BoxDecoration(
                            color: isActive
                                ? AppTheme.accentMuted
                                : AppTheme.zinc950,
                            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                            border: Border.all(
                              color: isActive
                                  ? AppTheme.accent500
                                  : AppTheme.zinc800,
                            ),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                            onTap: _busy || isActive ? null : () => _switchTo(p),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Tooltip(
                                    message: t('Profile photo'),
                                    child: InkWell(
                                      customBorder: const CircleBorder(),
                                      onTap: _busy
                                          ? null
                                          : () => _managePhoto(p),
                                      child: ProfileAvatar(
                                        profileId: p.id.toInt(),
                                        name: p.name,
                                        color: color,
                                        size: 34,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(
                                                p.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppTheme.zinc100,
                                                ),
                                              ),
                                            ),
                                            if (isActive) ...[
                                              const SizedBox(width: 8),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: AppTheme.accentMuted,
                                                  borderRadius:
                                                      BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  t('Active'),
                                                  style: const TextStyle(
                                                    fontSize: 10.5,
                                                    fontWeight: FontWeight.w600,
                                                    color: AppTheme.accent500,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        if (p.hasPin)
                                          Text(
                                            t('PIN protected'),
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppTheme.zinc500,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: t('Profile photo'),
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      AppIcons.camera,
                                      size: 16,
                                      color: AppTheme.zinc400,
                                    ),
                                    onPressed:
                                        _busy ? null : () => _managePhoto(p),
                                  ),
                                  IconButton(
                                    tooltip: t('Rename'),
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 16,
                                      color: AppTheme.zinc400,
                                    ),
                                    onPressed:
                                        _busy ? null : () => _renameProfile(p),
                                  ),
                                  IconButton(
                                    tooltip: p.hasPin
                                        ? t('Change / Clear PIN')
                                        : t('Set PIN'),
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      p.hasPin
                                          ? AppIcons.lock
                                          : AppIcons.lockOpen,
                                      size: 16,
                                      color: p.hasPin
                                          ? AppTheme.accent500
                                          : AppTheme.zinc400,
                                    ),
                                    onPressed:
                                        _busy ? null : () => _managePin(p),
                                  ),
                                  IconButton(
                                    tooltip: isActive
                                        ? t('Switch away before deleting')
                                        : t('Delete profile'),
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(
                                      AppIcons.delete,
                                      size: 16,
                                      color: isActive || profiles.length <= 1
                                          ? AppTheme.zinc500
                                          : AppTheme.zinc400,
                                    ),
                                    onPressed: _busy ||
                                            isActive ||
                                            profiles.length <= 1
                                        ? null
                                        : () => _deleteProfile(p),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Divider(height: 1, color: AppTheme.zinc800),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _newNameCtrl,
                          enabled: canCreate && !_busy,
                          decoration: InputDecoration(
                            hintText: canCreate
                                ? t('New profile name')
                                : t(
                                    'Maximum of {n} profiles reached',
                                    {'n': '$maxProfiles'},
                                  ),
                          ),
                          onSubmitted: (_) {
                            if (canCreate && !_busy) {
                              _createProfile();
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed:
                            canCreate && !_busy ? _createProfile : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accent500,
                          foregroundColor: AppTheme.zinc950,
                        ),
                        icon: const Icon(AppIcons.personAdd, size: 16),
                        label: Text(t('Add')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<String?> _promptForPin(
  BuildContext context, {
  required String title,
  required String confirmLabel,
}) async {
  final ctrl = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: AppTheme.zinc900,
      title: Text(title),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        obscureText: true,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(8),
        ],
        decoration: InputDecoration(hintText: t('4 to 8 digits')),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(ctrl.text),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  ctrl.dispose();
  return result;
}

class _PinDialogResult {
  const _PinDialogResult({this.pin, this.clearPin = false});
  final String? pin;
  final bool clearPin;
}

Future<_PinDialogResult?> _showPinManageDialog(
  BuildContext context,
  UiProfile profile,
) async {
  final ctrl = TextEditingController();
  String? validation;
  final result = await showDialog<_PinDialogResult>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(
          profile.hasPin
              ? t('Manage PIN ({name})', {'name': profile.name})
              : t('Set PIN ({name})', {'name': profile.name}),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: InputDecoration(
                hintText: t('Enter 4–8 digit PIN'),
              ),
            ),
            if (validation != null) ...[
              const SizedBox(height: 8),
              Text(
                validation!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
          ],
        ),
        actions: [
          if (profile.hasPin)
            TextButton(
              onPressed: () => Navigator.of(context).pop(
                const _PinDialogResult(clearPin: true),
              ),
              child: Text(
                t('Remove PIN'),
                style: const TextStyle(color: AppTheme.danger),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            onPressed: () {
              final pin = ctrl.text.trim();
              if (pin.length < 4 || pin.length > 8) {
                setState(() => validation = t('PIN must be 4 to 8 digits.'));
                return;
              }
              Navigator.of(context).pop(_PinDialogResult(pin: pin));
            },
            child: Text(t('Save PIN')),
          ),
        ],
      ),
    ),
  );
  ctrl.dispose();
  return result;
}

class ProfileLockOverlay extends StatefulWidget {
  const ProfileLockOverlay({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<ProfileLockOverlay> createState() => _ProfileLockOverlayState();
}

class _ProfileLockOverlayState extends State<ProfileLockOverlay> {
  final TextEditingController _pinCtrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    final pin = _pinCtrl.text.trim();
    if (pin.isEmpty) {
      setState(() => _error = t('Enter your PIN.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.unlockActiveProfile(pin);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
      if (err == null) {
        _pinCtrl.clear();
      }
    });
  }

  Future<void> _switchProfile(UiProfile profile) async {
    String? pin;
    if (profile.hasPin) {
      pin = await _promptForPin(
        context,
        title: t('Enter PIN for {name}', {'name': profile.name}),
        confirmLabel: t('Switch'),
      );
      if (pin == null || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.controller.switchProfile(profile.id, pin: pin);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
      if (err == null) {
        _pinCtrl.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.controller.activeProfile;
    final profiles = widget.controller.profilesState?.profiles ?? const [];
    final others = profiles.where((p) => p.id != active?.id).toList();
    final dotColor =
        active != null ? parseProfileColor(active.color) : AppTheme.accent500;

    return Positioned.fill(
      child: Material(
        color: AppTheme.zinc950.withAlpha(246),
        child: Center(
          child: Container(
            width: 380,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.zinc900,
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.zinc800),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      ProfileAvatar(
                        profileId: active?.id.toInt() ?? 0,
                        name: active?.name ?? t('Locked Profile'),
                        color: dotColor,
                        size: 56,
                      ),
                      Positioned(
                        right: -2,
                        bottom: -2,
                        child: Container(
                          width: 22,
                          height: 22,
                          decoration: BoxDecoration(
                            color: AppTheme.zinc900,
                            shape: BoxShape.circle,
                            border: Border.all(color: dotColor, width: 1.2),
                          ),
                          child: Icon(AppIcons.lock, color: dotColor, size: 12),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  active?.name ?? t('Locked Profile'),
                  textAlign: TextAlign.center,
                  style: AppTheme.displayStyle(
                    fontSize: 20,
                    color: AppTheme.editorialPaper,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  t('Enter PIN to unlock this profile'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc400,
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _pinCtrl,
                  autofocus: true,
                  obscureText: true,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(8),
                  ],
                  decoration: InputDecoration(hintText: t('PIN (4–8 digits)')),
                  onSubmitted: (_) {
                    if (!_busy) _unlock();
                  },
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.danger,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: _busy ? null : _unlock,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent500,
                    foregroundColor: AppTheme.zinc950,
                  ),
                  child: Text(
                    t('Unlock'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const Divider(height: 1, color: AppTheme.zinc800),
                  const SizedBox(height: 12),
                  Text(
                    t('Or switch profile'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.zinc500,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in others)
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _switchProfile(p),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.zinc100,
                            side: const BorderSide(color: AppTheme.zinc800),
                          ),
                          icon: ProfileAvatar(
                            profileId: p.id.toInt(),
                            name: p.name,
                            color: parseProfileColor(p.color),
                            size: 18,
                          ),
                          label: Text(p.name),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
