import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/platform/flatpak.dart';
import 'package:neomodern/platform/update_installer.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/update_banner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Flatpak.debugIsActiveOverride = false;
  });

  tearDown(() {
    Flatpak.debugIsActiveOverride = null;
    AndroidPlatformBridge.debugIsAndroidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AndroidPlatformBridge.channel, null);
  });

  group('Flatpak.detect', () {
    test('accepts FLATPAK_ID or the sandbox info file', () {
      expect(
        Flatpak.detect(
          environment: const {'FLATPAK_ID': Flatpak.appId},
          hasInfoFile: false,
        ),
        isTrue,
      );
      expect(
        Flatpak.detect(environment: const {}, hasInfoFile: true),
        isTrue,
      );
      expect(
        Flatpak.detect(
          environment: const {'FLATPAK_ID': '  '},
          hasInfoFile: false,
        ),
        isFalse,
      );
      expect(
        Flatpak.detect(environment: const {}, hasInfoFile: false),
        isFalse,
      );
    });
  });

  group('AndroidPlatformBridge.installApk', () {
    test('returns null on non-Android platforms', () async {
      AndroidPlatformBridge.debugIsAndroidOverride = false;
      final res = await AndroidPlatformBridge.installApk('/tmp/update.apk');
      expect(res, isNull);
    });

    test('forwards path over platform MethodChannel on Android', () async {
      AndroidPlatformBridge.debugIsAndroidOverride = true;
      MethodCall? seen;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(AndroidPlatformBridge.channel, (call) async {
        seen = call;
        return 'launched';
      });

      final res = await AndroidPlatformBridge.installApk(
        '/data/cache/updates/NeoModern-0.13.0-android-arm64.apk',
      );
      expect(res, 'launched');
      expect(seen?.method, 'installApk');
      expect(
        (seen?.arguments as Map?)?['path'],
        '/data/cache/updates/NeoModern-0.13.0-android-arm64.apk',
      );
    });

    test('UpdateInstaller maps permission_required outcome on Android',
        () async {
      AndroidPlatformBridge.debugIsAndroidOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(AndroidPlatformBridge.channel, (call) async {
        return 'permission_required';
      });

      final outcome = await UpdateInstaller.install(
        '/data/cache/updates/NeoModern-0.13.0-android-arm64.apk',
      );
      expect(outcome, UpdateInstallOutcome.permissionRequired);
    });
  });

  group('UpdateInstaller', () {
    test('rejects non-NeoModern release URLs', () async {
      final opened = await UpdateInstaller.openReleaseUrl(
        'https://example.com/releases/v1.0.0',
      );
      expect(opened, isFalse);
    });

    test('replaceAppImage atomically replaces target file on Linux', () async {
      if (!Platform.isLinux) return;
      final dir = await Directory.systemTemp.createTemp('nm_update_test_');
      try {
        final target = File('${dir.path}/NeoModern.AppImage');
        final downloaded = File('${dir.path}/downloaded.AppImage');
        await target.writeAsString('old-binary');
        await downloaded.writeAsString('new-binary-payload');

        await UpdateInstaller.replaceAppImage(
          downloadedPath: downloaded.path,
          targetAppImagePath: target.path,
        );

        expect(await target.readAsString(), 'new-binary-payload');
        expect(await File('${target.path}.new').exists(), isFalse);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });

  group('UpdateBanner', () {
    Widget wrap(PlayerController ctrl) {
      return MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: ctrl,
            builder: (context, _) => UpdateBanner(controller: ctrl),
          ),
        ),
      );
    }

    testWidgets('shows installable update and dismisses cleanly', (
      tester,
    ) async {
      final ctrl = PlayerController();
      addTearDown(ctrl.dispose);

      ctrl.setUpdateStateForTest(
        info: const UiUpdateInfo(
          currentVersion: '0.12.0',
          updateAvailable: true,
          version: '0.13.0',
          url: 'https://github.com/r0madeus/neomodern/releases/tag/v0.13.0',
          installable: true,
        ),
      );

      await tester.pumpWidget(wrap(ctrl));
      expect(find.textContaining('v0.13.0'), findsWidgets);
      expect(find.text('Update'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pump();
      expect(find.text('Update'), findsNothing);
    });

    testWidgets('shows progress bar while downloading', (tester) async {
      final ctrl = PlayerController();
      addTearDown(ctrl.dispose);

      ctrl.setUpdateStateForTest(
        info: const UiUpdateInfo(
          currentVersion: '0.12.0',
          updateAvailable: true,
          version: '0.13.0',
          url: 'https://github.com/r0madeus/neomodern/releases/tag/v0.13.0',
          installable: true,
        ),
        downloading: true,
        received: 10 * 1024 * 1024,
        total: 40 * 1024 * 1024,
      );

      await tester.pumpWidget(wrap(ctrl));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('25%'), findsOneWidget);
      expect(find.byTooltip('Dismiss'), findsNothing);
    });

    testWidgets('shows View Release when not installable', (tester) async {
      final ctrl = PlayerController();
      addTearDown(ctrl.dispose);

      ctrl.setUpdateStateForTest(
        info: const UiUpdateInfo(
          currentVersion: '0.12.0',
          updateAvailable: true,
          version: '0.13.0',
          url: 'https://github.com/r0madeus/neomodern/releases/tag/v0.13.0',
          installable: false,
        ),
      );

      await tester.pumpWidget(wrap(ctrl));
      expect(find.text('View Release'), findsOneWidget);
      expect(find.text('Update'), findsNothing);
    });

    testWidgets('points Flatpak builds to Flathub instead of releases', (
      tester,
    ) async {
      Flatpak.debugIsActiveOverride = true;
      final ctrl = PlayerController();
      addTearDown(ctrl.dispose);

      ctrl.setUpdateStateForTest(
        info: const UiUpdateInfo(
          currentVersion: '0.12.0',
          updateAvailable: true,
          version: '0.13.0',
          url: 'https://github.com/r0madeus/neomodern/releases/tag/v0.13.0',
          installable: false,
        ),
      );

      await tester.pumpWidget(wrap(ctrl));
      expect(find.text('Open Flathub'), findsOneWidget);
      expect(find.text('View Release'), findsNothing);
      expect(find.text('Update'), findsNothing);
    });
  });
}
