import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/album_batch_tag_dialog.dart';
import 'package:neomodern/ui/folders_view.dart';
import 'package:neomodern/ui/offline_cache_playlist_view.dart';
import 'package:neomodern/ui/party_guest_sheet.dart';
import 'package:neomodern/ui/problem_report_dialog.dart';
import 'package:neomodern/ui/remote_control_sheet.dart';
import 'package:neomodern/ui/sync_settings_section.dart';
import 'package:neomodern/ui/trash_dialog.dart';
import 'package:neomodern/ui/wifi_transfer_sheet.dart';
import 'package:neomodern/ui/widgets/open_audio_files.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    home: Scaffold(body: child),
  );
}

void main() {
  test('stageAudioBytes sanitizes filename and writes SAF bytes cleanly', () async {
    final dir = Directory.systemTemp.createTempSync('nm_open_saf_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final payload = Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0x00]);

    final resolved = await stageAudioBytes(
      '../my song?.mp3',
      payload,
      stagingRoot: dir,
    );
    expect(resolved, isNotNull);
    expect(File(resolved!).existsSync(), isTrue);
    expect(File(resolved).readAsBytesSync(), payload);
    expect(resolved.contains('..'), isFalse);
  });

  test('stageAudioBytes rejects empty byte payloads', () async {
    final dir = Directory.systemTemp.createTempSync('nm_open_empty_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final resolved = await stageAudioBytes('empty.mp3', const [], stagingRoot: dir);
    expect(resolved, isNull);
  });

  testWidgets('RemoteControlSheet renders waiting state cleanly', (tester) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      _wrap(RemoteControlSheet(controller: ctrl, peerName: 'Studio PC')),
    );
    await tester.pump();

    expect(find.textContaining('Studio PC'), findsWidgets);
    expect(find.textContaining('Waiting for playback state'), findsOneWidget);
  });

  testWidgets('PartyGuestSheet renders search bar, host header, and empty queue', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(_wrap(PartyGuestSheet(controller: ctrl)));
    await tester.pump();

    expect(find.textContaining('Party Queue'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('Host queue is empty'), findsOneWidget);
  });

  testWidgets('ProblemReportDialog renders header and action buttons', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(_wrap(ProblemReportDialog(controller: ctrl)));
    await tester.pump();

    expect(find.text('Problem Report'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Report on GitHub'), findsOneWidget);
  });

  testWidgets('SyncSettingsSection renders Find on Wi-Fi discovery control', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      _wrap(SingleChildScrollView(child: SyncSettingsSection(controller: ctrl))),
    );
    await tester.pump();

    expect(find.text('Find on Wi-Fi'), findsOneWidget);
    expect(find.text('Connect to a Computer'), findsOneWidget);
  });

  testWidgets('FoldersView renders Folders header cleanly', (tester) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(_wrap(FoldersView(controller: ctrl)));
    await tester.pump();

    expect(find.text('Folders'), findsOneWidget);
  });

  testWidgets('TrashDialog renders Trash header cleanly', (tester) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(_wrap(TrashDialog(controller: ctrl)));
    await tester.pump();

    expect(find.text('Trash'), findsOneWidget);
    expect(find.text('Auto-empty Trash'), findsOneWidget);
  });

  testWidgets('WifiTransferSheet renders header and search bar cleanly', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      _wrap(WifiTransferSheet(controller: ctrl, peerName: 'Studio PC')),
    );
    await tester.pump();

    expect(find.textContaining('Studio PC'), findsOneWidget);
    expect(find.text('From PC'), findsOneWidget);
    expect(find.text('Send to PC'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('OfflineCachePlaylistView renders Offline header cleanly', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(_wrap(OfflineCachePlaylistView(controller: ctrl)));
    await tester.pump();

    expect(find.text('Offline'), findsOneWidget);
  });

  testWidgets('AlbumBatchTagDialog renders fields and apply button', (
    tester,
  ) async {
    final ctrl = PlayerController();
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      _wrap(
        AlbumBatchTagDialog(
          controller: ctrl,
          albumId: 1,
          currentAlbumTitle: 'Demo Album',
          currentAlbumArtist: 'Demo Artist',
          currentYear: 2024,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Edit Album Tags'), findsOneWidget);
    expect(find.text('Apply to all tracks'), findsOneWidget);
  });
}
