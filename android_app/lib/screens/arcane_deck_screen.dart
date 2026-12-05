import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/system_control.dart';
import '../services/bridge_client.dart';
import '../theme/wizard_theme.dart';

/// Landscape/grid desk-stand Stream Deck macro pad live-synced to Omarchy's theme.
class ArcaneDeckScreen extends StatefulWidget {
  const ArcaneDeckScreen({
    super.key,
    required this.client,
  });

  final BridgeClient client;

  @override
  State<ArcaneDeckScreen> createState() => _ArcaneDeckScreenState();
}

class _ArcaneDeckScreenState extends State<ArcaneDeckScreen> {
  List<DevPortInfo> _ports = const [];

  @override
  void initState() {
    super.initState();
    unawaited(widget.client.refreshSystemState());
    unawaited(_loadPorts());
  }

  Future<void> _loadPorts() async {
    final ports = await widget.client.fetchDevPorts();
    if (mounted) {
      setState(() => _ports = ports);
    }
  }

  Future<void> _dispatch(String action, {Map<String, dynamic>? params}) async {
    HapticFeedback.lightImpact();
    final ok = await widget.client.sendControlAction(action, params: params);
    if (!mounted) return;
    final msg = widget.client.systemMessage;
    if (msg != null && msg.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(milliseconds: 1400),
          backgroundColor: ok ? null : WizardColors.coralError,
        ),
      );
    }
  }

  Future<void> _showPortPeek() async {
    await _loadPorts();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: WizardColors.surfaceCard,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'LOCAL DEV SERVERS (PORT PEEK)',
                  style: TextStyle(
                    color: WizardColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                  ),
                ),
                const SizedBox(height: 10),
                if (_ports.isEmpty)
                  Text(
                    'No active dev server ports detected (1024-65535).',
                    style: TextStyle(color: WizardColors.textMuted, fontSize: 13),
                  )
                else
                  ..._ports.take(8).map((p) {
                    final url = 'http://${widget.client.settings.host}:${p.port}';
                    return ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        p.lanExposed ? Icons.public_rounded : Icons.computer_rounded,
                        color: p.lanExposed ? WizardColors.emeraldSage : WizardColors.cyanArcane,
                      ),
                      title: Text(
                        ':${p.port}  (${p.process})',
                        style: TextStyle(
                          color: WizardColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        p.lanExposed ? url : '${p.address}:${p.port} (localhost)',
                        style: TextStyle(color: WizardColors.textMuted, fontSize: 12),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: url));
                          Navigator.of(ctx).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Copied $url')),
                          );
                        },
                        child: const Text('Copy URL'),
                      ),
                    );
                  }),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final s = widget.client.systemState;
        final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
        final cols = isLandscape ? 4 : 3;

        final tiles = <_DeckTileData>[
          _DeckTileData(
            label: s.audio.player.status == 'Playing' ? 'Pause Media' : 'Play Media',
            icon: s.audio.player.status == 'Playing'
                ? Icons.pause_circle_filled_rounded
                : Icons.play_circle_filled_rounded,
            accent: WizardColors.emeraldSage,
            active: s.audio.player.status == 'Playing',
            onTap: () => _dispatch('media.play_pause'),
          ),
          _DeckTileData(
            label: s.audio.micMuted ? 'Mic Muted' : 'Mute Mic',
            icon: s.audio.micMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
            accent: s.audio.micMuted ? WizardColors.coralError : WizardColors.cyanArcane,
            active: s.audio.micMuted,
            onTap: () => _dispatch('audio.toggle_mic_mute'),
          ),
          _DeckTileData(
            label: widget.client.audioStreaming ? 'Stop Audio' : 'PC -> Phone',
            icon: Icons.headphones_rounded,
            accent: WizardColors.violetArcane,
            active: widget.client.audioStreaming,
            onTap: () => unawaited(widget.client.toggleDesktopAudioStream()),
          ),
          _DeckTileData(
            label: 'Screenshot',
            icon: Icons.screenshot_monitor_rounded,
            accent: WizardColors.goldStarlight,
            onTap: () => _dispatch('system.screenshot'),
          ),
          _DeckTileData(
            label: s.toggles.nightlight ? 'Nightlight ON' : 'Nightlight',
            icon: Icons.nightlight_round,
            accent: WizardColors.goldStarlight,
            active: s.toggles.nightlight,
            onTap: () => _dispatch('toggle.nightlight'),
          ),
          _DeckTileData(
            label: 'Port Peek (${_ports.length})',
            icon: Icons.lan_rounded,
            accent: WizardColors.cyanArcane,
            onTap: _showPortPeek,
          ),
          _DeckTileData(
            label: 'Biometric Unlock',
            icon: Icons.fingerprint_rounded,
            accent: WizardColors.emeraldSage,
            onTap: () async {
              final messenger = ScaffoldMessenger.of(context);
              final ok = await widget.client.authenticateAndUnlockDesktop();
              if (!mounted) return;
              messenger.showSnackBar(
                SnackBar(
                  content: Text(ok ? 'Unlocked Omarchy desktop' : 'Unlock cancelled or failed'),
                ),
              );
            },
          ),
          _DeckTileData(
            label: 'Lock Screen',
            icon: Icons.lock_rounded,
            accent: WizardColors.coralError,
            onTap: () => _dispatch('system.lock'),
          ),
          for (var ws = 1; ws <= 4; ws++)
            _DeckTileData(
              label: 'WS $ws',
              icon: Icons.grid_view_rounded,
              accent: WizardColors.violetArcane,
              active: s.hyprland.workspaces.any((w) => w.id == ws && w.active),
              onTap: () => _dispatch('hyprland.workspace', params: {'id': ws}),
            ),
        ];

        return Scaffold(
          backgroundColor: WizardColors.obsidian,
          appBar: AppBar(
            backgroundColor: WizardColors.midnight,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Arcane Deck',
                  style: TextStyle(
                    color: WizardColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  'CPU ${s.cpuPercent.round()}%  ·  RAM ${s.memory.percent.round()}%'
                  '${s.gpu.available ? '  ·  GPU ${s.gpu.utilizationPercent.round()}%' : ''}',
                  style: TextStyle(color: WizardColors.textMuted, fontSize: 11),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Refresh',
                onPressed: () {
                  unawaited(widget.client.refreshSystemState());
                  unawaited(_loadPorts());
                },
                icon: Icon(Icons.refresh_rounded, color: WizardColors.cyanArcane),
              ),
            ],
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: GridView.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: isLandscape ? 1.35 : 1.05,
                ),
                itemCount: tiles.length,
                itemBuilder: (context, index) {
                  final t = tiles[index];
                  return Material(
                    color: t.active
                        ? t.accent.withValues(alpha: 0.22)
                        : WizardColors.surfaceCard,
                    borderRadius: BorderRadius.circular(16),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: t.onTap,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: t.active
                                ? t.accent
                                : WizardColors.borderSubtle,
                            width: t.active ? 1.8 : 1.0,
                          ),
                        ),
                        padding: const EdgeInsets.all(10),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(t.icon, color: t.accent, size: 28),
                            const SizedBox(height: 8),
                            Text(
                              t.label,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: WizardColors.textPrimary,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DeckTileData {
  const _DeckTileData({
    required this.label,
    required this.icon,
    required this.accent,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final IconData icon;
  final Color accent;
  final VoidCallback onTap;
  final bool active;
}
