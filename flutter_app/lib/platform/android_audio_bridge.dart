import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:neomodern/src/rust/android_engine.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';

/// Bridges Rust `AudioEngine` commands and Kotlin Media3/ExoPlayer events
/// over Flutter platform channels on Android. No-op on other platforms.
class AndroidAudioBridge {
  AndroidAudioBridge._();

  static final AndroidAudioBridge instance = AndroidAudioBridge._();

  static const MethodChannel _methodChannel = MethodChannel(
    'io.github.r0madeus.neomodern/audio',
  );
  static const EventChannel _eventChannel = EventChannel(
    'io.github.r0madeus.neomodern/audio_events',
  );

  bool _started = false;
  StreamSubscription<UiAndroidAudioCmd>? _cmdSub;
  StreamSubscription<dynamic>? _eventSub;
  Future<void> _cmdChain = Future<void>.value();

  void start() {
    if (!Platform.isAndroid || _started) return;
    _started = true;

    _eventSub = _eventChannel.receiveBroadcastStream().listen(
      _onPlatformEvent,
      onError: (Object error) {
        _reportSafely(UiAndroidAudioEvent.error(error.toString()));
      },
    );

    _cmdSub = subscribeAndroidAudioCmds().listen(
      (cmd) {
        _cmdChain = _cmdChain.then((_) => _dispatchCmd(cmd));
      },
      onError: (Object error) {
        _reportSafely(UiAndroidAudioEvent.error(error.toString()));
      },
    );
  }

  Future<void> stop() async {
    _started = false;
    await _cmdSub?.cancel();
    _cmdSub = null;
    await _eventSub?.cancel();
    _eventSub = null;
  }

  Future<void> _dispatchCmd(UiAndroidAudioCmd cmd) async {
    final encoded = encodeAndroidAudioCmd(cmd);
    try {
      await _methodChannel.invokeMethod<dynamic>(encoded.$1, encoded.$2);
    } catch (error) {
      await _reportSafely(UiAndroidAudioEvent.error(error.toString()));
    }
  }

  VoidCallback? onToggleShuffle;
  VoidCallback? onToggleFavorite;

  void _onPlatformEvent(dynamic raw) {
    if (raw is Map && raw['type'] == 'notificationAction') {
      final action = raw['action'];
      if (action == 'toggleShuffle') {
        onToggleShuffle?.call();
      } else if (action == 'toggleFavorite') {
        onToggleFavorite?.call();
      }
      return;
    }
    final parsed = parseAndroidAudioEvent(raw);
    if (parsed != null) {
      unawaited(_reportSafely(parsed));
    }
  }

  Future<void> updateNotificationState({
    required bool shuffle,
    required bool isFavorite,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod<void>(
        'updateNotificationState',
        <String, Object?>{'shuffle': shuffle, 'isFavorite': isFavorite},
      );
    } catch (_) {
      // Best-effort Media3 notification custom button sync.
    }
  }

  Future<void> updateMetadata({
    required String path,
    required String title,
    required String artist,
    String? album,
    String? coverPath,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod<void>('updateMetadata', <String, Object?>{
        'path': path,
        'title': title,
        'artist': artist,
        'album': album,
        'coverPath': coverPath,
      });
    } catch (_) {
      // Best-effort metadata sync for lock screen & notification.
    }
  }

  /// Tells the Android audio bridge whether the Flutter UI is in the foreground
  /// so background playback can throttle position ticks and save battery.
  Future<void> setForeground(bool inForeground) async {
    if (!Platform.isAndroid) return;
    try {
      await _methodChannel.invokeMethod<void>('setForeground', <String, Object?>{
        'inForeground': inForeground,
      });
    } catch (_) {
      // Best-effort battery optimization signal.
    }
  }

  Future<void> _reportSafely(UiAndroidAudioEvent event) async {
    try {
      await androidAudioReportEvent(event: event);
    } catch (error) {
      debugPrint('AndroidAudioBridge report error: $error');
    }
  }
}

/// Bridges Android-specific runtime permissions and native QR code scanning
/// over `io.github.r0madeus.neomodern/platform`.
///
/// Safe no-op on non-Android platforms.
class AndroidPlatformBridge {
  AndroidPlatformBridge._();

  static const MethodChannel channel = MethodChannel(
    'io.github.r0madeus.neomodern/platform',
  );

  /// Allows tests to simulate running on Android without mocking `Platform`.
  @visibleForTesting
  static bool? debugIsAndroidOverride;

  /// Whether the current host should be treated as Android.
  static bool get isAndroid => debugIsAndroidOverride ?? Platform.isAndroid;

  /// Returns `true` if audio storage permission is granted (always `true` on non-Android).
  static Future<bool> checkAudioPermission() async {
    if (!isAndroid) return true;
    final granted = await channel.invokeMethod<bool>('checkAudioPermission');
    return granted ?? false;
  }

  /// Requests audio storage permission on Android (always `true` on non-Android).
  static Future<bool> requestAudioPermission() async {
    if (!isAndroid) return true;
    final granted = await channel.invokeMethod<bool>('requestAudioPermission');
    return granted ?? false;
  }

  /// Launches the native Android QR code scanner and returns the scanned text,
  /// or `null` if cancelled or called on a non-Android platform.
  static Future<String?> scanQrCode() async {
    if (!isAndroid) return null;
    return channel.invokeMethod<String>('scanQrCode');
  }

  static final StreamController<void> _openNowPlayingCtrl =
      StreamController<void>.broadcast();
  static bool _handlerInstalled = false;

  static void _ensureMethodCallHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'openNowPlaying') {
        _openNowPlayingCtrl.add(null);
      }
    });
  }

  /// Emits whenever the user taps the Android media notification while the app
  /// is already running.
  static Stream<void> get onOpenNowPlaying {
    _ensureMethodCallHandler();
    return _openNowPlayingCtrl.stream;
  }

  /// Returns `true` if the Activity was cold-started from the Android media
  /// notification and clears the pending flag.
  static Future<bool> consumePendingOpenNowPlaying() async {
    if (!isAndroid) return false;
    _ensureMethodCallHandler();
    try {
      final pending = await channel.invokeMethod<bool>(
        'consumePendingOpenNowPlaying',
      );
      return pending ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Returns the currently active Android launcher icon id (`'default'`,
  /// `'paper'`, `'sage'`, `'terracotta'`, or `'mono'`).
  static Future<String> getAppIcon() async {
    if (!isAndroid) return 'default';
    try {
      final icon = await channel.invokeMethod<String>('getAppIcon');
      return icon ?? 'default';
    } catch (_) {
      return 'default';
    }
  }

  /// Switches the Android launcher icon via `activity-alias`.
  static Future<bool> setAppIcon(String icon) async {
    if (!isAndroid) return false;
    final ok = await channel.invokeMethod<bool>('setAppIcon', <String, Object?>{
      'icon': icon,
    });
    return ok ?? false;
  }

  /// Returns the running Android app's installed `base.apk` path
  /// (`applicationInfo.sourceDir`), used as the verified base for NMD1 binary
  /// delta updates. Returns `null` on non-Android platforms.
  static Future<String?> getInstalledApkPath() async {
    if (!isAndroid) return null;
    try {
      final path = await channel.invokeMethod<String>('getInstalledApkPath');
      return (path == null || path.isEmpty) ? null : path;
    } catch (_) {
      return null;
    }
  }

  /// Hands a verified update APK in `<cacheDir>/updates` to Android's package
  /// installer. Returns `'launched'` when the installer activity started,
  /// `'permission_required'` if the user was sent to enable unknown-sources
  /// installation for NeoModern, or `null` on non-Android platforms.
  static Future<String?> installApk(String path) async {
    if (!isAndroid) return null;
    return channel.invokeMethod<String>('installApk', <String, Object?>{
      'path': path,
    });
  }
}

@visibleForTesting
(String, Map<String, Object?>?) encodeAndroidAudioCmd(UiAndroidAudioCmd cmd) {
  return switch (cmd) {
    UiAndroidAudioCmd_Load(:final path, :final gain) => (
      'loadTrack',
      <String, Object?>{'path': path, 'gain': gain},
    ),
    UiAndroidAudioCmd_SetNext(:final path, :final gain) => (
      'setNextTrack',
      <String, Object?>{'path': path, 'gain': gain},
    ),
    UiAndroidAudioCmd_ClearNext() => (
      'setNextTrack',
      <String, Object?>{'path': null},
    ),
    UiAndroidAudioCmd_Play() => ('play', null),
    UiAndroidAudioCmd_Pause() => ('pause', null),
    UiAndroidAudioCmd_Stop() => ('stop', null),
    UiAndroidAudioCmd_Seek(:final seconds) => (
      'seek',
      <String, Object?>{'seconds': seconds},
    ),
    UiAndroidAudioCmd_SetVolume(:final percent) => (
      'setVolume',
      <String, Object?>{'percent': percent},
    ),
    UiAndroidAudioCmd_SetReplayGain(:final path, :final gain) => (
      'setGain',
      <String, Object?>{'path': path, 'gain': gain},
    ),
    UiAndroidAudioCmd_SetGapless(:final enabled) => (
      'setGapless',
      <String, Object?>{'enabled': enabled},
    ),
    UiAndroidAudioCmd_SetEqualizer(
      :final enabled,
      :final preampDb,
      :final gainsDb,
    ) =>
      (
        'setEqualizer',
        <String, Object?>{
          'enabled': enabled,
          'preampDb': preampDb,
          'gainsDb': gainsDb,
        },
      ),
    UiAndroidAudioCmd_SetCrossfade(:final seconds) => (
      'beginCrossfade',
      <String, Object?>{'seconds': seconds},
    ),
    UiAndroidAudioCmd_SetPlaybackSpeed(:final speed) => (
      'setPlaybackSpeed',
      <String, Object?>{'speed': speed},
    ),
  };
}

@visibleForTesting
UiAndroidAudioEvent? parseAndroidAudioEvent(dynamic raw) {
  if (raw is! Map) return null;
  final type = raw['type'];
  if (type is! String) return null;

  switch (type) {
    case 'position':
      final seconds = (raw['seconds'] as num?)?.toDouble();
      if (seconds == null) return null;
      final duration = (raw['duration'] as num?)?.toDouble();
      return UiAndroidAudioEvent.position(seconds: seconds, duration: duration);
    case 'started':
      final path = raw['path'];
      final auto = raw['auto'];
      if (path is! String || auto is! bool) return null;
      return UiAndroidAudioEvent.trackStarted(path: path, autoAdvanced: auto);
    case 'ended':
      final path = raw['path'];
      final reason = raw['reason'];
      if (path is! String || reason is! String) return null;
      return UiAndroidAudioEvent.trackEnded(path: path, reason: reason);
    case 'paused':
      final paused = raw['paused'];
      if (paused is! bool) return null;
      return UiAndroidAudioEvent.paused(paused: paused);
    case 'idle':
      return const UiAndroidAudioEvent.idle();
    case 'error':
      final message = raw['message'];
      if (message is! String) return null;
      return UiAndroidAudioEvent.error(message);
    case 'media':
      return switch (raw['action']) {
        'play' => const UiAndroidAudioEvent.mediaPlay(),
        'pause' => const UiAndroidAudioEvent.mediaPause(),
        'toggle' => const UiAndroidAudioEvent.mediaToggle(),
        'next' => const UiAndroidAudioEvent.mediaNext(),
        'previous' => const UiAndroidAudioEvent.mediaPrevious(),
        _ => null,
      };
    default:
      return null;
  }
}
