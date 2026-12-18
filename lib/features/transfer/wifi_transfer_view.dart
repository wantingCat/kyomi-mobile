import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/theme/kyomi_theme.dart';
import 'wifi_transfer_server.dart';

class WifiTransferView extends StatefulWidget {
  final WifiTransferServer server;

  const WifiTransferView({super.key, required this.server});

  @override
  State<WifiTransferView> createState() => _WifiTransferViewState();
}

class _WifiTransferViewState extends State<WifiTransferView> {
  StreamSubscription<TransferEvent>? _sub;
  bool _busy = false;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    widget.server.onStateChanged.add(_handleServerStateChanged);
    _sub = widget.server.events.listen((_) {
      if (mounted) setState(() {});
    });
  }

  void _handleServerStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.server.onStateChanged.remove(_handleServerStateChanged);
    widget.server.setViewKeepAwake(false);
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _toggleServer() async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      if (widget.server.isRunning) {
        widget.server.setViewKeepAwake(false);
        await widget.server.stop();
      } else {
        widget.server.setViewKeepAwake(true);
        await widget.server.start();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _actionError = e.toString());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restartServer() async {
    setState(() {
      _busy = true;
      _actionError = null;
    });
    try {
      widget.server.setViewKeepAwake(true);
      await widget.server.restart();
    } catch (e) {
      if (mounted) {
        setState(() => _actionError = e.toString());
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final running = widget.server.isRunning;
    final starting = _busy || widget.server.isStarting;
    final url = widget.server.activeUrl;
    final candidateUrls = widget.server.candidateUrls;
    final alternateUrls =
        candidateUrls.where((u) => u != url && !u.contains('://127.0.0.1:')).toList();
    final errorMsg = _actionError ?? widget.server.lastError;
    final recentEvents = widget.server.recentEvents;
    final isLoopbackOnly = url != null && url.contains('://127.0.0.1:');

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Wi-Fi Sync & Transfer',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: KyomiColors.bgSurface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: KyomiColors.borderSubtle),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: running
                                ? const Color(0x224ADE80)
                                : KyomiColors.bgElevated,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            Icons.wifi_tethering_rounded,
                            size: 28,
                            color: running
                                ? KyomiColors.freqGreen
                                : KyomiColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                starting
                                    ? 'Starting Local Server...'
                                    : running
                                        ? 'Local Server Active (Screen Awake)'
                                        : 'Wi-Fi Server Stopped',
                                style: const TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 4),
                              const Text(
                                'Connect from Kyomi Desktop or open the address below in your PC browser on the same Wi-Fi network.',
                                style: TextStyle(
                                  color: KyomiColors.textSecondary,
                                  fontSize: 13.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (running)
                          IconButton(
                            tooltip: 'Refresh IP & Rebind Socket',
                            onPressed: starting ? null : _restartServer,
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        const SizedBox(width: 4),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: running
                                ? KyomiColors.danger
                                : KyomiColors.accent,
                          ),
                          onPressed: starting ? null : _toggleServer,
                          icon: Icon(
                            running
                                ? Icons.stop_rounded
                                : Icons.play_arrow_rounded,
                          ),
                          label: Text(running ? 'Stop' : 'Start'),
                        ),
                      ],
                    ),
                    if (errorMsg != null && errorMsg.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0x22EF5350),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0x66EF5350)),
                        ),
                        child: Text(
                          'Server error: $errorMsg',
                          style: const TextStyle(
                            color: KyomiColors.danger,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                    if (running && url != null) ...[
                      const SizedBox(height: 24),
                      const Divider(color: KyomiColors.borderSubtle),
                      const SizedBox(height: 24),
                      if (isLoopbackOnly)
                        Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 18),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0x22F59E0B),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0x66F59E0B)),
                          ),
                          child: const Text(
                            'No Wi-Fi LAN IP detected yet. Connect this device to the same Wi-Fi as your PC, then tap Refresh above.',
                            style: TextStyle(
                              color: Color(0xFFFCD34D),
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      Wrap(
                        spacing: 28,
                        runSpacing: 20,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: QrImageView(
                              data: url,
                              size: 148,
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'TYPE IN YOUR PC BROWSER OR KYOMI DESKTOP:',
                                style: TextStyle(
                                  fontSize: 11,
                                  letterSpacing: 1.2,
                                  fontWeight: FontWeight.w700,
                                  color: KyomiColors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  color: KyomiColors.bgElevated,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: const Color(0x557B93FF),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SelectableText(
                                      url,
                                      style: const TextStyle(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w700,
                                        color: KyomiColors.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    IconButton(
                                      tooltip: 'Copy URL',
                                      onPressed: () {
                                        Clipboard.setData(
                                          ClipboardData(text: url),
                                        );
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          const SnackBar(
                                            content: Text('Copied server URL'),
                                          ),
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.copy_rounded,
                                        size: 18,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (alternateUrls.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'Other local addresses: ${alternateUrls.join('  •  ')}',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: KyomiColors.textMuted,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              const Text(
                                '• Keep both devices on the same Wi-Fi (disable VPN/AP isolation if blocked)\n• On iPhone/iPad: allow Local Network access in Settings → Kyomi\n• Keep Kyomi open while transfers complete',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: KyomiColors.textSecondary,
                                  height: 1.5,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (recentEvents.isNotEmpty) ...[
            const SizedBox(height: 24),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Live Transfer Activity',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final ev in recentEvents)
                      Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: KyomiColors.bgSurface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: KyomiColors.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    ev.fileName,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  ev.error != null
                                      ? 'Failed'
                                      : ev.completed
                                          ? 'Done ✓'
                                          : ev.mbps != null && ev.mbps! > 0.05
                                              ? '${(ev.progress * 100).round()}% · ${ev.mbps!.toStringAsFixed(1)} MB/s'
                                              : '${(ev.progress * 100).round()}%',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: ev.error != null
                                        ? KyomiColors.danger
                                        : ev.completed
                                            ? KyomiColors.freqGreen
                                            : KyomiColors.accent,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              ev.error ?? ev.targetLabel,
                              style: const TextStyle(
                                fontSize: 12,
                                color: KyomiColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: ev.progress,
                                minHeight: 4,
                                color: ev.completed
                                    ? KyomiColors.freqGreen
                                    : KyomiColors.accent,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
