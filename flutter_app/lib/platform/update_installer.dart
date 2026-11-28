import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';

/// Result of handing a verified update artifact to the host platform.
enum UpdateInstallOutcome {
  /// Installer or updated binary was launched and the app is exiting.
  restarting,

  /// System package installer was opened (Android).
  launched,

  /// Android requested enabling "Install unknown apps" for NeoModern first.
  permissionRequired,

  /// In-app installation is not available on this host.
  unsupported,
}

/// Launches verified update artifacts on Windows (NSIS), Linux (AppImage),
/// and Android (APK via [AndroidPlatformBridge]).
class UpdateInstaller {
  UpdateInstaller._();

  static const String _allowedReleasePrefix =
      'https://github.com/r0madeus/neomodern/releases/';

  /// Allows unit tests to intercept process exit.
  @visibleForTesting
  static void Function(int code) exitProcess = exit;

  /// Installs a verified update artifact at [downloadedPath].
  static Future<UpdateInstallOutcome> install(String downloadedPath) async {
    if (AndroidPlatformBridge.isAndroid) {
      final res = await AndroidPlatformBridge.installApk(downloadedPath);
      if (res == 'permission_required') {
        return UpdateInstallOutcome.permissionRequired;
      }
      if (res == 'launched') {
        return UpdateInstallOutcome.launched;
      }
      return UpdateInstallOutcome.unsupported;
    }

    if (Platform.isWindows) {
      await Process.start(
        downloadedPath,
        const <String>[],
        mode: ProcessStartMode.detached,
      );
      _scheduleExit();
      return UpdateInstallOutcome.restarting;
    }

    if (Platform.isLinux) {
      final appImage = Platform.environment['APPIMAGE']?.trim();
      if (appImage == null || appImage.isEmpty) {
        return UpdateInstallOutcome.unsupported;
      }
      await replaceAppImage(
        downloadedPath: downloadedPath,
        targetAppImagePath: appImage,
      );
      await Process.start(
        appImage,
        const <String>[],
        mode: ProcessStartMode.detached,
      );
      _scheduleExit();
      return UpdateInstallOutcome.restarting;
    }

    return UpdateInstallOutcome.unsupported;
  }

  /// Atomically replaces [targetAppImagePath] with [downloadedPath] by staging
  /// a sibling `.new` file on the same filesystem, marking it executable, and
  /// renaming it into place.
  @visibleForTesting
  static Future<void> replaceAppImage({
    required String downloadedPath,
    required String targetAppImagePath,
  }) async {
    final stagedPath = '$targetAppImagePath.new';
    final src = File(downloadedPath);
    final staged = File(stagedPath);
    try {
      await src.copy(stagedPath);
      final chmod = await Process.run('chmod', <String>['+x', stagedPath]);
      if (chmod.exitCode != 0) {
        throw ProcessException(
          'chmod',
          <String>['+x', stagedPath],
          chmod.stderr.toString(),
          chmod.exitCode,
        );
      }
      await staged.rename(targetAppImagePath);
    } catch (_) {
      if (await staged.exists()) {
        try {
          await staged.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  /// Opens a NeoModern GitHub release URL in the system browser.
  static Future<bool> openReleaseUrl(String url) async {
    if (!url.startsWith(_allowedReleasePrefix)) {
      return false;
    }
    try {
      if (Platform.isWindows) {
        await Process.start(
          'cmd',
          <String>['/c', 'start', '', url],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isLinux) {
        await Process.start(
          'xdg-open',
          <String>[url],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start(
          'open',
          <String>[url],
          mode: ProcessStartMode.detached,
        );
        return true;
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  static void _scheduleExit() {
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 300), () {
        exitProcess(0);
      }),
    );
  }
}
