import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/src/rust/frb_generated.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/shell.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Bound decoded image/texture cache so large libraries do not balloon VRAM/commit.
  PaintingBinding.instance.imageCache.maximumSize = 200;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 48 << 20;
  await RustLib.init();
  // Send Flutter errors to the app log file so "Report a problem" includes
  // them; the Rust side also records panics.
  FlutterError.onError = (details) {
    unawaited(
      appLog(
        level: 'error',
        message:
            'FlutterError: ${details.exceptionAsString()}\n${details.stack ?? ''}',
      ),
    );
    FlutterError.presentError(details);
  };
  ui.PlatformDispatcher.instance.onError = (error, stack) {
    unawaited(
      appLog(level: 'error', message: 'Unhandled error: $error\n$stack'),
    );
    return true;
  };
  AndroidAudioBridge.instance.start();
  runApp(const NeoModernApp());
}

class NeoModernApp extends StatefulWidget {
  const NeoModernApp({super.key});

  @override
  State<NeoModernApp> createState() => _NeoModernAppState();
}

class _NeoModernAppState extends State<NeoModernApp>
    with WidgetsBindingObserver {
  late final PlayerController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = PlayerController();
    unawaited(_controller.init());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _controller.setAppInForeground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Neomodern',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark(),
      scrollBehavior: const AppScrollBehavior(),
      home: ListenableBuilder(
        listenable: _controller,
        builder: (context, child) => TickerMode(
          enabled: _controller.appInForeground,
          child: child!,
        ),
        child: AppShell(controller: _controller),
      ),
    );
  }
}
