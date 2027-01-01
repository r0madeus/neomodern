import 'dart:io';

import 'package:flutter/foundation.dart';

/// Detects whether the app is running inside a Flatpak sandbox.
///
/// Flatpak sets `FLATPAK_ID` and mounts `/.flatpak-info`. Inside Flatpak,
/// updates and helper tools come from Flathub and the runtime instead of the
/// in-app downloader.
class Flatpak {
  Flatpak._();

  static const String appId = 'io.github.r0madeus.neomodern';
  static const String storeUrl = 'https://flathub.org/apps/$appId';

  /// Test hook: overrides the environment/file detection.
  @visibleForTesting
  static bool? debugIsActiveOverride;

  static bool get isActive {
    final override = debugIsActiveOverride;
    if (override != null) return override;
    if (!Platform.isLinux) return false;
    return detect(
      environment: Platform.environment,
      hasInfoFile: File('/.flatpak-info').existsSync(),
    );
  }

  @visibleForTesting
  static bool detect({
    required Map<String, String> environment,
    required bool hasInfoFile,
  }) {
    final id = environment['FLATPAK_ID']?.trim();
    return (id != null && id.isNotEmpty) || hasInfoFile;
  }
}
