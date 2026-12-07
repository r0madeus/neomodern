import 'dart:io';

import 'package:flutter/services.dart';

/// Bridges desktop Close-to-Tray settings and native tray menu actions
/// (`Show`, `Play / Pause`, `Next Track`, `Quit`) on Windows and Linux.
/// Safe no-op on Android/mobile.
class DesktopTrayBridge {
  DesktopTrayBridge._();

  static const MethodChannel _channel = MethodChannel(
    'io.github.r0madeus.neomodern/desktop_tray',
  );

  static bool get isDesktop => Platform.isWindows || Platform.isLinux;

  static void attach({
    required Future<void> Function() onPlayPause,
    required Future<void> Function() onNext,
    void Function(bool visible)? onWindowVisibilityChanged,
  }) {
    if (!isDesktop) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onTrayAction') {
        final action = call.arguments as String?;
        if (action == 'playPause') {
          await onPlayPause();
        } else if (action == 'next') {
          await onNext();
        }
      } else if (call.method == 'onWindowVisibilityChanged') {
        final visible = call.arguments as bool?;
        if (visible != null) {
          onWindowVisibilityChanged?.call(visible);
        }
      }
    });
  }

  static Future<void> setCloseToTray(bool enabled) async {
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod<void>(
        'setCloseToTray',
        <String, Object?>{'enabled': enabled},
      );
    } catch (_) {
      // Headless / test environment without native desktop runner.
    }
  }

  static Future<void> quit() async {
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod<void>('quit');
    } catch (_) {}
  }
}
