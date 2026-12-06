import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/party_guest_sheet.dart';
import 'package:neomodern/ui/remote_control_sheet.dart';
import 'package:neomodern/ui/wifi_transfer_sheet.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';

class QrMatrixView extends StatelessWidget {
  const QrMatrixView({
    super.key,
    required this.matrix,
    required this.qrSize,
    this.displaySize = 152,
  });

  final List<bool> matrix;
  final int qrSize;
  final double displaySize;

  @override
  Widget build(BuildContext context) {
    if (qrSize <= 0 || matrix.length < qrSize * qrSize) {
      return const SizedBox.shrink();
    }
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      ),
      child: CustomPaint(
        size: Size.square(displaySize),
        painter: _QrPainter(matrix: matrix, qrSize: qrSize),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter({required this.matrix, required this.qrSize});

  final List<bool> matrix;
  final int qrSize;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = Colors.white;
    canvas.drawRect(Offset.zero & size, bg);

    final fg = Paint()..color = const Color(0xFF0D0F14);
    final cell = size.width / qrSize;
    for (var y = 0; y < qrSize; y++) {
      for (var x = 0; x < qrSize; x++) {
        if (matrix[y * qrSize + x]) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.35, cell + 0.35),
            fg,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) {
    return oldDelegate.qrSize != qrSize || oldDelegate.matrix != matrix;
  }
}

class SyncSettingsSection extends StatefulWidget {
  const SyncSettingsSection({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<SyncSettingsSection> createState() => _SyncSettingsSectionState();
}

class _SyncSettingsSectionState extends State<SyncSettingsSection> {
  final TextEditingController _deviceNameCtrl = TextEditingController();
  final TextEditingController _pairAddressCtrl = TextEditingController();
  final TextEditingController _pairCodeCtrl = TextEditingController();
  final TextEditingController _partyAddressCtrl = TextEditingController();
  final TextEditingController _partyCodeCtrl = TextEditingController();
  String? _seededDeviceName;
  String? _deviceNameError;
  bool _savingName = false;
  bool _pairingBusy = false;
  String? _pairError;
  String? _pairSuccess;
  bool _discovering = false;
  List<UiFoundComputer> _foundComputers = const [];
  bool _partyJoining = false;
  String? _partyJoinError;

  @override
  void dispose() {
    _deviceNameCtrl.dispose();
    _pairAddressCtrl.dispose();
    _pairCodeCtrl.dispose();
    _partyAddressCtrl.dispose();
    _partyCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _discoverComputers() async {
    setState(() {
      _discovering = true;
      _pairError = null;
    });
    final found = await widget.controller.discoverSyncComputers();
    if (!mounted) return;
    setState(() {
      _discovering = false;
      _foundComputers = found;
      if (found.isEmpty) {
        _pairError = t('No computers found on this Wi-Fi network.');
      }
    });
  }

  Future<void> _joinPartyManual() async {
    final address = _partyAddressCtrl.text.trim();
    final code = _partyCodeCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length < 6) {
      setState(() {
        _partyJoinError = t('Enter the 6-digit Party Queue code.');
      });
      return;
    }
    setState(() {
      _partyJoining = true;
      _partyJoinError = null;
    });
    final err = await widget.controller.joinPartyGuest(
      address: address.isEmpty ? null : address,
      code: code,
    );
    if (!mounted) return;
    setState(() {
      _partyJoining = false;
      _partyJoinError = err == null ? null : friendlyErrorMessage(err);
      if (err == null) {
        _partyCodeCtrl.clear();
      }
    });
    if (err == null && mounted) {
      await showPartyGuestSheet(context, widget.controller);
    }
  }

  Future<void> _joinPartyQr() async {
    setState(() {
      _partyJoining = true;
      _partyJoinError = null;
    });
    try {
      final scanned = await AndroidPlatformBridge.scanQrCode();
      final link = scanned?.trim();
      if (link == null || link.isEmpty) {
        if (mounted) setState(() => _partyJoining = false);
        return;
      }
      final err = await widget.controller.joinPartyGuestLink(link);
      if (!mounted) return;
      setState(() {
        _partyJoining = false;
        _partyJoinError = err == null ? null : friendlyErrorMessage(err);
      });
      if (err == null && mounted) {
        await showPartyGuestSheet(context, widget.controller);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _partyJoining = false;
        _partyJoinError = friendlyErrorMessage(e.toString());
      });
    }
  }

  Future<void> _connectManual() async {
    final address = _pairAddressCtrl.text.trim();
    final code = _pairCodeCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (address.isEmpty || code.length < 6) {
      setState(() {
        _pairSuccess = null;
        _pairError = t(
          'Enter your computer\'s IP:port and 6-digit pairing code, or scan its QR code.',
        );
      });
      return;
    }
    setState(() {
      _pairingBusy = true;
      _pairError = null;
      _pairSuccess = null;
    });
    final err = await widget.controller.connectPair(address, code);
    if (!mounted) return;
    setState(() {
      _pairingBusy = false;
      if (err == null) {
        _pairAddressCtrl.clear();
        _pairCodeCtrl.clear();
        _pairSuccess = t('Paired successfully!');
      } else {
        _pairError = friendlyErrorMessage(err);
      }
    });
  }

  Future<void> _connectQr() async {
    setState(() {
      _pairingBusy = true;
      _pairError = null;
      _pairSuccess = null;
    });
    try {
      final scanned = await AndroidPlatformBridge.scanQrCode();
      final link = scanned?.trim();
      if (link == null || link.isEmpty) {
        if (mounted) setState(() => _pairingBusy = false);
        return;
      }
      final err = await widget.controller.connectPairLink(link);
      if (!mounted) return;
      setState(() {
        _pairingBusy = false;
        if (err == null) {
          _pairSuccess = t('Paired successfully!');
        } else {
          _pairError = friendlyErrorMessage(err);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pairingBusy = false;
        _pairError = friendlyErrorMessage(e.toString());
      });
    }
  }

  Future<void> _saveDeviceName() async {
    final name = _deviceNameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _deviceNameError = 'Device name must not be empty.');
      return;
    }
    setState(() {
      _savingName = true;
      _deviceNameError = null;
    });
    final err = await widget.controller.setDeviceName(name);
    if (!mounted) return;
    setState(() {
      _savingName = false;
      _deviceNameError = err;
      if (err == null) {
        _seededDeviceName = name;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final sync = ctrl.syncStatus;
    final pairing = ctrl.pairingOpen;
    final party = ctrl.partyStatus;

    if (sync != null && _seededDeviceName != sync.deviceName) {
      _seededDeviceName = sync.deviceName;
      _deviceNameCtrl.text = sync.deviceName;
    }

    final allowPhones = sync?.allowPhoneConnections ?? false;
    final peers = sync?.peers ?? const <UiPeerStatus>[];
    final partyEnabled = party?.enabled ?? false;
    final partyRunning = party?.running ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionCard(
          title: t('Phone Sync & Remote Control'),
          subtitle: allowPhones && sync?.listeningPort != null
              ? 'Listening on port ${sync!.listeningPort}'
              : 'LAN-only encrypted sync and remote control',
          trailing: sync != null && peers.isNotEmpty
              ? OutlinedButton.icon(
                  onPressed: ctrl.triggerSyncNow,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.zinc100,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  icon: const Icon(AppIcons.refresh, size: 16),
                  label: Text(t('Sync Now')),
                )
              : null,
          children: [
            _RowToggle(
              title: t('Allow phone connections'),
              subtitle: t(
                'Listen on your local network so paired phones can sync and control playback',
              ),
              value: allowPhones,
              onChanged: ctrl.setAllowPhoneConnections,
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _deviceNameCtrl,
                    enabled: !_savingName,
                    decoration: InputDecoration(
                      labelText: t('Device name'),
                      hintText: t('My Computer'),
                    ),
                    onSubmitted: (_) => _saveDeviceName(),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _savingName ? null : _saveDeviceName,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.zinc100,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  child: Text(t('Save')),
                ),
              ],
            ),
            if (_deviceNameError != null) ...[
              const SizedBox(height: 6),
              Text(
                _deviceNameError!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
            if (allowPhones) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  FilledButton.icon(
                    onPressed: ctrl.openPairing,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                    ),
                    icon: const Icon(AppIcons.qrCode, size: 17),
                    label: Text(
                      pairing != null
                          ? t('Refresh Pairing Code')
                          : t('Pair Phone'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (pairing != null) ...[
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: ctrl.closePairing,
                      child: Text(t('Close')),
                    ),
                  ],
                  const Spacer(),
                  if (sync != null && sync.listeningAddresses.isNotEmpty)
                    Flexible(
                      child: Text(
                        '${sync.listeningAddresses.join(', ')}:${sync.listeningPort ?? 47321}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.zinc500,
                        ),
                      ),
                    ),
                ],
              ),
              if (pairing != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc950,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    border: Border.all(color: AppTheme.zinc800),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (pairing.qrMatrix.isNotEmpty && pairing.qrSize > 0)
                        QrMatrixView(
                          matrix: pairing.qrMatrix,
                          qrSize: pairing.qrSize,
                        ),
                      if (pairing.qrMatrix.isNotEmpty && pairing.qrSize > 0)
                        const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t('PAIRING CODE'),
                              style: const TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.9,
                                color: AppTheme.zinc500,
                              ),
                            ),
                            const SizedBox(height: 4),
                            SelectableText(
                              _formatPinCode(pairing.code),
                              style: const TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 3,
                                color: AppTheme.accent500,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              t(
                                'Profile: {name} · Expires in {secs}s',
                                {
                                  'name': pairing.profileName,
                                  'secs': '${pairing.remainingSecs}',
                                },
                              ),
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.zinc400,
                              ),
                            ),
                            if (pairing.addresses.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                'LAN: ${pairing.addresses.map((a) => '$a:${pairing.port}').join(', ')}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppTheme.zinc500,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
            const SizedBox(height: 16),
            Text(
              t('PAIRED DEVICES'),
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.9,
                color: AppTheme.zinc500,
              ),
            ),
            const SizedBox(height: 8),
            if (peers.isEmpty)
              Text(
                t('No paired devices yet.'),
                style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
              )
            else
              for (var i = 0; i < peers.length; i++) ...[
                if (i > 0) const Divider(height: 12, color: AppTheme.zinc800),
                _PeerRow(
                  peer: peers[i],
                  onRemove: () => ctrl.removeSyncPeer(peers[i].id),
                  onOpenRemote: peers[i].connected && peers[i].kind == 'computer'
                      ? () => showRemoteControlSheet(context, ctrl, peers[i].name)
                      : null,
                  onOpenTransfer:
                      peers[i].connected && peers[i].kind == 'computer'
                          ? () => showWifiTransferSheet(
                                context: context,
                                controller: ctrl,
                                peerName: peers[i].name,
                              )
                          : null,
                  onGuardDecide: peers[i].pendingGuard != null
                      ? (apply) => ctrl.decideSyncGuard(peers[i].id, apply)
                      : null,
                ),
              ],
          ],
        ),
        const SizedBox(height: 20),
        _SectionCard(
          title: t('Connect to a Computer'),
          subtitle: t(
            'Enter your computer\'s IP:port and 6-digit pairing code, or scan its QR code.',
          ),
          trailing: Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: (_pairingBusy || _discovering)
                    ? null
                    : _discoverComputers,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: _discovering
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.search, size: 16),
                label: Text(t('Find on Wi-Fi')),
              ),
              if (AndroidPlatformBridge.isAndroid)
                OutlinedButton.icon(
                  onPressed: _pairingBusy ? null : _connectQr,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.accent400,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  icon: const Icon(AppIcons.qrScan, size: 16),
                  label: Text(t('Scan QR')),
                ),
            ],
          ),
          children: [
            if (_foundComputers.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in _foundComputers)
                    ActionChip(
                      avatar: const Icon(
                        Icons.computer_rounded,
                        size: 16,
                        color: AppTheme.accent400,
                      ),
                      label: Text('${c.name} (${c.address})'),
                      onPressed: () {
                        setState(() {
                          _pairAddressCtrl.text = c.address;
                          _partyAddressCtrl.text = c.address;
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 220,
                  child: TextField(
                    controller: _pairAddressCtrl,
                    enabled: !_pairingBusy,
                    decoration: InputDecoration(
                      labelText: t('Address (e.g. 192.168.1.20:47321)'),
                      isDense: true,
                    ),
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _pairCodeCtrl,
                    enabled: !_pairingBusy,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: t('6-digit code'),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _connectManual(),
                  ),
                ),
                FilledButton(
                  onPressed: _pairingBusy ? null : _connectManual,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent500,
                    foregroundColor: AppTheme.zinc950,
                  ),
                  child: Text(
                    t('Connect'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (sync?.role == 'phone' && peers.isNotEmpty)
                  TextButton(
                    onPressed: _pairingBusy ? null : ctrl.forgetSyncComputer,
                    child: Text(
                      t('Forget Computer'),
                      style: const TextStyle(color: AppTheme.danger),
                    ),
                  ),
              ],
            ),
            if (_pairError != null) ...[
              const SizedBox(height: 8),
              Text(
                _pairError!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
            if (_pairSuccess != null) ...[
              const SizedBox(height: 8),
              Text(
                _pairSuccess!,
                style: const TextStyle(fontSize: 12, color: AppTheme.accent400),
              ),
            ],
          ],
        ),
        const SizedBox(height: 20),
        if (sync?.role == 'phone')
          _buildPartyGuestCard(context, ctrl)
        else
          _SectionCard(
          title: t('Experimental — Party Queue'),
          subtitle: partyRunning
              ? 'Session active (${party?.guests.length ?? 0} guests)'
              : 'Let guests on your local network add tracks to the queue',
          trailing: Switch(
            value: partyEnabled,
            onChanged: ctrl.setPartyEnabled,
          ),
          children: [
            if (!partyEnabled)
              Text(
                t('Disabled by default. Turn on to host a local Party Queue session.'),
                style: const TextStyle(
                    fontSize: 12.5, color: AppTheme.zinc400),
              )
            else ...[
              _RowToggle(
                title: t('Listen Together (sync playback)'),
                subtitle: t(
                  'Play the same track in sync on every connected guest device over LAN',
                ),
                value: party?.listenTogether ?? false,
                onChanged: ctrl.setPartyListenTogether,
              ),
              const Divider(height: 22, color: AppTheme.zinc800),
              if (!partyRunning) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('Start a local Party Queue so nearby devices can scan or enter a join code to append tracks.'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: ctrl.startParty,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                    ),
                    icon: const Icon(Icons.group_add_rounded, size: 17),
                    label: Text(
                      t('Start Session'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppTheme.zinc950,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  border: Border.all(color: AppTheme.zinc800),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (party != null &&
                        party.qrMatrix.isNotEmpty &&
                        party.qrSize > 0) ...[
                      QrMatrixView(
                        matrix: party.qrMatrix,
                        qrSize: party.qrSize,
                      ),
                      const SizedBox(width: 16),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t('JOIN CODE'),
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.9,
                              color: AppTheme.zinc500,
                            ),
                          ),
                          const SizedBox(height: 4),
                          SelectableText(
                            _formatPinCode(party?.code ?? '------'),
                            style: const TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 3,
                              color: AppTheme.accent500,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          if (party != null && party.addresses.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'LAN: ${party.addresses.join(', ')}',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: AppTheme.zinc500,
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: ctrl.newPartyCode,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppTheme.zinc100,
                                  side: const BorderSide(color: AppTheme.zinc800),
                                ),
                                icon: const Icon(AppIcons.refresh, size: 16),
                                label: Text(t('New Code')),
                              ),
                              FilledButton.icon(
                                onPressed: ctrl.endParty,
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppTheme.danger,
                                  foregroundColor: Colors.white,
                                ),
                                icon: const Icon(AppIcons.stop, size: 16),
                                label: Text(t('End Session')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                t('GUESTS'),
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.9,
                  color: AppTheme.zinc500,
                ),
              ),
              const SizedBox(height: 6),
              if (party == null || party.guests.isEmpty)
                Text(
                  t('No guests have joined yet.'),
                  style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
                )
              else
                for (final g in party.guests)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: g.connected
                                ? const Color(0xFF30A46C)
                                : AppTheme.zinc500,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            g.name,
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.zinc100,
                            ),
                          ),
                        ),
                        Text(
                          t('{n} added', {'n': '${g.added}'}),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: () => ctrl.removePartyGuest(g.id),
                          child: Text(
                            t('Remove'),
                            style: const TextStyle(color: AppTheme.danger),
                          ),
                        ),
                      ],
                    ),
                  ),
              if (party != null && party.recent.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  t('RECENT GUEST ADDITIONS'),
                  style: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.9,
                    color: AppTheme.zinc500,
                  ),
                ),
                const SizedBox(height: 6),
                for (final item in party.recent)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '${item.title} — ${item.artist} (by ${item.addedBy})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ),
              ],
            ],
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildPartyGuestCard(BuildContext context, PlayerController ctrl) {
    final guest = ctrl.partyGuestStatus;
    final state = ctrl.partyGuestState;
    final enabled = guest?.enabled ?? false;
    final joined = guest?.joined ?? false;

    return _SectionCard(
      title: t('Experimental — Party Queue (Guest)'),
      subtitle: joined
          ? t('Joined {host}', {'host': guest?.hostName ?? t('Host')})
          : t('Join a computer\'s local Party Queue or Listen Together session'),
      trailing: Switch(
        value: enabled,
        onChanged: ctrl.setPartyGuestEnabled,
      ),
      children: [
        if (!enabled)
          Text(
            t('Disabled by default. Turn on to join a nearby Party Queue.'),
            style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
          )
        else if (joined) ...[
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      state?.nowPlaying != null
                          ? '${state!.nowPlaying!.title} — ${state.nowPlaying!.artist}'
                          : t('Connected to {host}', {
                              'host': guest?.hostName ?? t('Host'),
                            }),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    if (state?.listenTogether == true)
                      Text(
                        t('Listen Together active — playback synced with host'),
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.accent400,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => showPartyGuestSheet(context, ctrl),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                child: Text(
                  t('Open Party Queue'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 6),
              TextButton(
                onPressed: ctrl.leavePartyGuest,
                child: Text(
                  t('Leave'),
                  style: const TextStyle(color: AppTheme.danger),
                ),
              ),
            ],
          ),
        ] else ...[
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 210,
                child: TextField(
                  controller: _partyAddressCtrl,
                  enabled: !_partyJoining,
                  decoration: InputDecoration(
                    labelText: t('Host IP:port (optional)'),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(
                width: 130,
                child: TextField(
                  controller: _partyCodeCtrl,
                  enabled: !_partyJoining,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: t('6-digit code'),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _joinPartyManual(),
                ),
              ),
              FilledButton(
                onPressed: _partyJoining ? null : _joinPartyManual,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                child: Text(
                  t('Join'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (AndroidPlatformBridge.isAndroid)
                OutlinedButton.icon(
                  onPressed: _partyJoining ? null : _joinPartyQr,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.accent400,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  icon: const Icon(AppIcons.qrScan, size: 16),
                  label: Text(t('Scan QR')),
                ),
            ],
          ),
          if (_partyJoinError != null || guest?.error != null) ...[
            const SizedBox(height: 8),
            Text(
              _partyJoinError ?? friendlyErrorMessage(guest!.error!),
              style: const TextStyle(fontSize: 12, color: AppTheme.danger),
            ),
          ],
        ],
      ],
    );
  }

  String _formatPinCode(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    return code;
  }
}

class _PeerRow extends StatelessWidget {
  const _PeerRow({
    required this.peer,
    required this.onRemove,
    this.onOpenRemote,
    this.onOpenTransfer,
    this.onGuardDecide,
  });

  final UiPeerStatus peer;
  final VoidCallback onRemove;
  final VoidCallback? onOpenRemote;
  final VoidCallback? onOpenTransfer;
  final Future<String?> Function(bool apply)? onGuardDecide;

  @override
  Widget build(BuildContext context) {
    final guard = peer.pendingGuard;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              peer.kind == 'phone'
                  ? AppIcons.smartphone
                  : Icons.computer_rounded,
              size: 18,
              color: peer.connected ? AppTheme.accent500 : AppTheme.zinc500,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          peer.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        peer.syncing
                            ? t('Syncing...')
                            : (peer.connected ? t('Connected') : t('Offline')),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: peer.connected
                              ? const Color(0xFF30A46C)
                              : AppTheme.zinc500,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    'Profile: ${peer.profileName} · ${peer.rounds} rounds',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
                  if (peer.lastError != null)
                    Text(
                      peer.lastError!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.danger,
                      ),
                    ),
                ],
              ),
            ),
            if (onOpenRemote != null) ...[
              OutlinedButton.icon(
                onPressed: onOpenRemote,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.accent400,
                  side: const BorderSide(color: AppTheme.zinc800),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                icon: const Icon(AppIcons.play, size: 14),
                label: Text(t('Remote')),
              ),
              const SizedBox(width: 6),
            ],
            if (onOpenTransfer != null) ...[
              OutlinedButton.icon(
                onPressed: onOpenTransfer,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                ),
                icon: const Icon(AppIcons.download, size: 14),
                label: Text(t('Transfer')),
              ),
              const SizedBox(width: 6),
            ],
            TextButton(
              onPressed: onRemove,
              child: Text(
                t('Remove'),
                style: const TextStyle(color: AppTheme.danger),
              ),
            ),
          ],
        ),
        if (guard != null && onGuardDecide != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.zinc950,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(color: AppTheme.danger.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t('Large deletion blocked by Sync Guard'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.danger,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  t(
                    'This sync would remove {favs} favorites and delete {pls} playlists. Apply anyway?',
                    {
                      'favs': guard.favoritesTurnedOff.toString(),
                      'pls': guard.playlistsDeleted.toString(),
                    },
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.zinc300,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: () => onGuardDecide!(false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.zinc200,
                        side: const BorderSide(color: AppTheme.zinc800),
                      ),
                      child: Text(t('Skip')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => onGuardDecide!(true),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.danger,
                        foregroundColor: Colors.white,
                      ),
                      child: Text(t('Apply')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: AppTheme.zinc800),
      ),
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
                      title,
                      style: AppTheme.displayStyle(
                        fontSize: 19,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc400,
                        ),
                      ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}

class _RowToggle extends StatelessWidget {
  const _RowToggle({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.zinc100,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTheme.zinc400,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 16),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}
