import 'package:material_ui/material_ui.dart';

import 'screens/control_plane_screen.dart';
import 'screens/file_explorer_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/terminal_screen.dart';
import 'screens/wizard_home_screen.dart';
import 'services/bridge_client.dart';
import 'services/notification_service.dart';
import 'theme/wizard_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.instance.init(requestPermissionIfNeeded: true);
  final client = BridgeClient();
  await client.init();
  runApp(OmarchyWizardApp(client: client));
}

class OmarchyWizardApp extends StatefulWidget {
  const OmarchyWizardApp({
    super.key,
    required this.client,
  });

  final BridgeClient client;

  @override
  State<OmarchyWizardApp> createState() => _OmarchyWizardAppState();
}

class _OmarchyWizardAppState extends State<OmarchyWizardApp>
    with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();
  int _tabIndex = 0;
  bool _pairingDialogOpen = false;
  bool _shareDialogOpen = false;
  bool _ringDialogOpen = false;
  BuildContext? _ringDialogContext;
  PendingPairingRequest? _displayedPairingRequest;
  BuildContext? _pairingDialogContext;
  PendingShareRequest? _displayedShareRequest;
  BuildContext? _shareDialogContext;
  bool _handoffDialogOpen = false;
  PendingPhoneHandoffRequest? _displayedHandoffRequest;
  BuildContext? _handoffDialogContext;
  bool _mirrorDialogOpen = false;
  PendingMirrorRequest? _displayedMirrorRequest;
  BuildContext? _mirrorDialogContext;
  bool _isForeground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.client.addListener(_checkPendingSecurityPrompts);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkPendingSecurityPrompts());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final fg = state == AppLifecycleState.resumed;
    if (_isForeground != fg) {
      setState(() => _isForeground = fg);
    }
    widget.client.setAppLifecycle(isForeground: fg);
  }

  @override
  void dispose() {
    widget.client.removeListener(_checkPendingSecurityPrompts);
    WidgetsBinding.instance.removeObserver(this);
    widget.client.dispose();
    super.dispose();
  }

  void _checkPendingSecurityPrompts() {
    if (!mounted) return;
    final ctx = _navKey.currentContext;
    if (ctx == null) return;

    if (_ringDialogOpen && !widget.client.isRinging) {
      final rCtx = _ringDialogContext;
      _ringDialogContext = null;
      if (rCtx != null && rCtx.mounted) {
        Navigator.of(rCtx).pop();
      }
    } else if (widget.client.isRinging && !_ringDialogOpen) {
      _ringDialogOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.client.isRinging) {
          _ringDialogOpen = false;
          return;
        }
        _showFindMyPhoneDialog();
      });
      return;
    }

    final pendingPair = widget.client.pendingPairing;
    if (_pairingDialogOpen && _displayedPairingRequest != null) {
      final displayed = _displayedPairingRequest!;
      if (pendingPair == null ||
          !identical(pendingPair, displayed) ||
          !pendingPair.matches(displayed)) {
        widget.client.dismissPendingPairing(displayed);
        final dCtx = _pairingDialogContext;
        _pairingDialogContext = null;
        if (dCtx != null && dCtx.mounted) {
          Navigator.of(dCtx).pop(false);
        }
        return;
      }
    }

    final pendingShare = widget.client.pendingShare;
    if (_shareDialogOpen && _displayedShareRequest != null) {
      final displayed = _displayedShareRequest!;
      if (pendingShare == null ||
          !identical(pendingShare, displayed) ||
          !pendingShare.matches(displayed)) {
        widget.client.dismissPendingShare(displayed);
        final dCtx = _shareDialogContext;
        _shareDialogContext = null;
        if (dCtx != null && dCtx.mounted) {
          Navigator.of(dCtx).pop(false);
        }
        return;
      }
    }

    if (pendingPair != null && !_pairingDialogOpen) {
      _pairingDialogOpen = true;
      _displayedPairingRequest = pendingPair;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _pairingDialogOpen = false;
          _displayedPairingRequest = null;
          return;
        }
        _showPairingConfirmation(pendingPair);
      });
      return;
    }

    if (pendingShare != null && !_shareDialogOpen && !_pairingDialogOpen) {
      _shareDialogOpen = true;
      _displayedShareRequest = pendingShare;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _shareDialogOpen = false;
          _displayedShareRequest = null;
          return;
        }
        _showShareConfirmation(pendingShare);
      });
      return;
    }

    final pendingHandoff = widget.client.pendingPhoneHandoff;
    if (_handoffDialogOpen && _displayedHandoffRequest != null) {
      final displayed = _displayedHandoffRequest!;
      if (pendingHandoff == null ||
          !identical(pendingHandoff, displayed) ||
          !pendingHandoff.matches(displayed)) {
        widget.client.dismissPendingPhoneHandoff(displayed);
        final dCtx = _handoffDialogContext;
        _handoffDialogContext = null;
        if (dCtx != null && dCtx.mounted) {
          Navigator.of(dCtx).pop(false);
        }
        return;
      }
    }

    if (pendingHandoff != null &&
        !_handoffDialogOpen &&
        !_pairingDialogOpen &&
        !_shareDialogOpen) {
      _handoffDialogOpen = true;
      _displayedHandoffRequest = pendingHandoff;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _handoffDialogOpen = false;
          _displayedHandoffRequest = null;
          return;
        }
        _showPhoneHandoffConfirmation(pendingHandoff);
      });
      return;
    }

    final pendingMirror = widget.client.pendingMirror;
    if (_mirrorDialogOpen && _displayedMirrorRequest != null) {
      final displayed = _displayedMirrorRequest!;
      if (pendingMirror == null ||
          !identical(pendingMirror, displayed) ||
          !pendingMirror.matches(displayed)) {
        widget.client.dismissPendingMirror(displayed);
        final dCtx = _mirrorDialogContext;
        _mirrorDialogContext = null;
        if (dCtx != null && dCtx.mounted) {
          Navigator.of(dCtx).pop(false);
        }
        return;
      }
    }

    if (pendingMirror != null &&
        !_mirrorDialogOpen &&
        !_pairingDialogOpen &&
        !_shareDialogOpen &&
        !_handoffDialogOpen) {
      _mirrorDialogOpen = true;
      _displayedMirrorRequest = pendingMirror;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          _mirrorDialogOpen = false;
          _displayedMirrorRequest = null;
          return;
        }
        _showPhoneMirrorConfirmation(pendingMirror);
      });
    }
  }

  Future<void> _showPairingConfirmation(PendingPairingRequest req) async {
    final ctx = _navKey.currentContext;
    final current = widget.client.pendingPairing;
    if (ctx == null ||
        current == null ||
        !identical(current, req) ||
        !current.matches(req)) {
      _pairingDialogOpen = false;
      _displayedPairingRequest = null;
      _pairingDialogContext = null;
      widget.client.dismissPendingPairing(req);
      return;
    }
    final hasPin = req.tlsFingerprint.length == 64;
    final fpPreview = hasPin
        ? '${req.tlsFingerprint.substring(0, 16)}...${req.tlsFingerprint.substring(48)}'
        : 'None (unpinned)';
    final confirmed = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) {
        _pairingDialogContext = dialogCtx;
        return AlertDialog(
          backgroundColor: WizardColors.surfaceCard,
          title: Text(
            'Pair with New Omarchy Host?',
            style: TextStyle(color: WizardColors.textPrimary),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Confirming will switch your OmaLink destination and may relay private phone notifications, clipboard contents, and desktop controls to:',
                style: TextStyle(color: WizardColors.textMuted, fontSize: 13),
              ),
              const SizedBox(height: 12),
              Text(
                'Host: ${req.host}:${req.port}',
                style: TextStyle(
                  color: WizardColors.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Transport: ${req.useTls ? 'TLS Encrypted' : 'WARNING: Unencrypted HTTP'}',
                style: TextStyle(
                  color: req.useTls ? WizardColors.emeraldSage : WizardColors.coralError,
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                ),
              ),
              if (req.useTls) ...[
                const SizedBox(height: 4),
                Text(
                  'Cert SHA-256: $fpPreview',
                  style: TextStyle(
                    color: hasPin ? WizardColors.cyanArcane : WizardColors.coralError,
                    fontSize: 11,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
              if (req.useTls && !hasPin) ...[
                const SizedBox(height: 8),
                Text(
                  'Warning: Missing SHA-256 certificate pin. Self-signed TLS connections without a pin will be rejected.',
                  style: TextStyle(color: WizardColors.coralError, fontSize: 12),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final latest = widget.client.pendingPairing;
                final matchesDisplayed = latest != null &&
                    identical(latest, req) &&
                    latest.matches(req);
                Navigator.of(dialogCtx).pop(matchesDisplayed);
              },
              child: const Text('Confirm & Pair'),
            ),
          ],
        );
      },
    );
    _pairingDialogContext = null;
    _displayedPairingRequest = null;
    _pairingDialogOpen = false;
    if (confirmed == true) {
      await widget.client.confirmPendingPairing(req);
    } else {
      widget.client.dismissPendingPairing(req);
    }
    _checkPendingSecurityPrompts();
  }

  Future<void> _showShareConfirmation(PendingShareRequest req) async {
    final ctx = _navKey.currentContext;
    final current = widget.client.pendingShare;
    if (ctx == null ||
        current == null ||
        !identical(current, req) ||
        !current.matches(req)) {
      _shareDialogOpen = false;
      _displayedShareRequest = null;
      _shareDialogContext = null;
      widget.client.dismissPendingShare(req);
      return;
    }
    final summary = req.isFile ? 'File: ${req.filename}' : req.text;
    final confirmed = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) {
        _shareDialogContext = dialogCtx;
        return AlertDialog(
          backgroundColor: WizardColors.surfaceCard,
          title: Text(
            req.isFile ? 'Send File to Omarchy?' : 'Continue on Omarchy?',
            style: TextStyle(color: WizardColors.textPrimary),
          ),
          content: Text(
            summary.length > 260 ? '${summary.substring(0, 260)}...' : summary,
            style: TextStyle(color: WizardColors.textMuted, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final latest = widget.client.pendingShare;
                final matchesDisplayed = latest != null &&
                    identical(latest, req) &&
                    latest.matches(req);
                Navigator.of(dialogCtx).pop(matchesDisplayed);
              },
              child: const Text('Send to Omarchy'),
            ),
          ],
        );
      },
    );
    _shareDialogContext = null;
    _displayedShareRequest = null;
    _shareDialogOpen = false;
    if (confirmed == true) {
      await widget.client.confirmPendingShare(req);
    } else {
      widget.client.dismissPendingShare(req);
    }
    _checkPendingSecurityPrompts();
  }

  Future<void> _showPhoneHandoffConfirmation(PendingPhoneHandoffRequest req) async {
    final ctx = _navKey.currentContext;
    final current = widget.client.pendingPhoneHandoff;
    if (ctx == null ||
        current == null ||
        !identical(current, req) ||
        !current.matches(req)) {
      _handoffDialogOpen = false;
      _displayedHandoffRequest = null;
      _handoffDialogContext = null;
      widget.client.dismissPendingPhoneHandoff(req);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) {
        _handoffDialogContext = dialogCtx;
        return AlertDialog(
          backgroundColor: WizardColors.surfaceCard,
          title: Text(
            'Continue on Phone?',
            style: TextStyle(color: WizardColors.textPrimary),
          ),
          content: Text(
            req.url.length > 260 ? '${req.url.substring(0, 260)}...' : req.url,
            style: TextStyle(
              color: WizardColors.cyanArcane,
              fontSize: 13,
              fontFamily: 'monospace',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('Dismiss'),
            ),
            FilledButton(
              onPressed: () {
                final latest = widget.client.pendingPhoneHandoff;
                final matchesDisplayed = latest != null &&
                    identical(latest, req) &&
                    latest.matches(req);
                Navigator.of(dialogCtx).pop(matchesDisplayed);
              },
              child: const Text('Open Link'),
            ),
          ],
        );
      },
    );
    _handoffDialogContext = null;
    _displayedHandoffRequest = null;
    _handoffDialogOpen = false;
    if (confirmed == true) {
      await widget.client.confirmPendingPhoneHandoff(req);
    } else {
      widget.client.dismissPendingPhoneHandoff(req);
    }
    _checkPendingSecurityPrompts();
  }

  Future<void> _showPhoneMirrorConfirmation(PendingMirrorRequest req) async {
    final ctx = _navKey.currentContext;
    final current = widget.client.pendingMirror;
    if (ctx == null ||
        current == null ||
        !identical(current, req) ||
        !current.matches(req)) {
      _mirrorDialogOpen = false;
      _displayedMirrorRequest = null;
      _mirrorDialogContext = null;
      widget.client.dismissPendingMirror(req);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) {
        _mirrorDialogContext = dialogCtx;
        return AlertDialog(
          backgroundColor: WizardColors.surfaceCard,
          title: Text(
            'Mirror Screen to Omarchy?',
            style: TextStyle(color: WizardColors.textPrimary),
          ),
          content: Text(
            'Your paired Omarchy desktop requested a live mirror stream of OmaLink while the app is open on screen.',
            style: TextStyle(color: WizardColors.textMuted, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: const Text('Deny'),
            ),
            FilledButton(
              onPressed: () {
                final latest = widget.client.pendingMirror;
                final matchesDisplayed = latest != null &&
                    identical(latest, req) &&
                    latest.matches(req);
                Navigator.of(dialogCtx).pop(matchesDisplayed);
              },
              child: const Text('Start Mirroring'),
            ),
          ],
        );
      },
    );
    _mirrorDialogContext = null;
    _displayedMirrorRequest = null;
    _mirrorDialogOpen = false;
    if (confirmed == true) {
      await widget.client.confirmPendingMirror(req);
    } else {
      widget.client.dismissPendingMirror(req);
    }
    _checkPendingSecurityPrompts();
  }

  Future<void> _showFindMyPhoneDialog() async {
    final ctx = _navKey.currentContext;
    if (ctx == null || !widget.client.isRinging) {
      _ringDialogOpen = false;
      _ringDialogContext = null;
      return;
    }
    await showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (dialogCtx) {
        _ringDialogContext = dialogCtx;
        return AlertDialog(
          backgroundColor: WizardColors.surfaceCard,
          title: Row(
            children: [
              Icon(Icons.notifications_active_rounded, color: WizardColors.goldStarlight, size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Find My Phone Alert',
                  style: TextStyle(color: WizardColors.textPrimary),
                ),
              ),
            ],
          ),
          content: Text(
            'Playing an alert sound triggered from your Omarchy desktop.',
            style: TextStyle(color: WizardColors.textMuted, fontSize: 13),
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: WizardColors.coralError,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () async {
                  await widget.client.stopRinging();
                  if (dialogCtx.mounted) {
                    Navigator.of(dialogCtx).pop();
                  }
                },
                icon: const Icon(Icons.volume_off_rounded),
                label: const Text(
                  'Stop Ringing',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        );
      },
    );
    _ringDialogContext = null;
    _ringDialogOpen = false;
    if (widget.client.isRinging) {
      await widget.client.stopRinging();
    }
    _checkPendingSecurityPrompts();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.client,
      builder: (context, _) {
        final palette = widget.client.activePalette;
        WizardColors.apply(palette);
        return MaterialApp(
          navigatorKey: _navKey,
          title: 'OmaLink',
          debugShowCheckedModeBanner: false,
          theme: WizardTheme.fromPalette(palette),
          home: Scaffold(
            body: TickerMode(
              enabled: _isForeground,
              child: IndexedStack(
                index: _tabIndex,
                children: [
                  WizardHomeScreen(
                    client: widget.client,
                    onOpenSettings: () => setState(() => _tabIndex = 4),
                  ),
                  ControlPlaneScreen(client: widget.client),
                  TerminalScreen(
                    client: widget.client,
                    isActive: _tabIndex == 2 && _isForeground,
                    onOpenSettings: () => setState(() => _tabIndex = 4),
                  ),
                  FileExplorerScreen(
                    client: widget.client,
                    onCastWizardInPath: () => setState(() => _tabIndex = 0),
                    onOpenTerminalInPath: () => setState(() => _tabIndex = 2),
                  ),
                  SettingsScreen(client: widget.client),
                ],
              ),
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tabIndex,
              onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.auto_fix_high_outlined),
                  selectedIcon: Icon(Icons.auto_fix_high),
                  label: 'Wizard',
                ),
                NavigationDestination(
                  icon: Icon(Icons.tune_outlined),
                  selectedIcon: Icon(Icons.tune),
                  label: 'Control',
                ),
                NavigationDestination(
                  icon: Icon(Icons.terminal_outlined),
                  selectedIcon: Icon(Icons.terminal),
                  label: 'Terminal',
                ),
                NavigationDestination(
                  icon: Icon(Icons.folder_outlined),
                  selectedIcon: Icon(Icons.folder),
                  label: 'Files',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: 'Sanctum',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
