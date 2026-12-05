import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../models/agent_session.dart';
import '../models/agent_task.dart';
import '../models/system_control.dart';
import '../models/wizard_avatar.dart';
import '../models/wizard_mood.dart';
import '../theme/wizard_theme.dart';
import 'continuity_service.dart';
import 'notification_service.dart';
import 'settings_store.dart';
import 'tls_overrides.dart';

enum BridgeConnectionState {
  disconnected,
  connecting,
  connected,
  demo,
}

class PendingPairingRequest {
  const PendingPairingRequest({
    required this.host,
    required this.port,
    required this.token,
    required this.useTls,
    required this.tlsFingerprint,
    this.tailscaleHost = '',
  });

  final String host;
  final int port;
  final String token;
  final bool useTls;
  final String tlsFingerprint;
  final String tailscaleHost;

  bool matches(PendingPairingRequest other) {
    return host == other.host &&
        port == other.port &&
        token == other.token &&
        useTls == other.useTls &&
        tlsFingerprint == other.tlsFingerprint &&
        tailscaleHost == other.tailscaleHost;
  }
}

class PendingShareRequest {
  const PendingShareRequest.text({
    required this.text,
    this.subject = '',
    this.packageName = '',
  })  : isFile = false,
        filename = '',
        dataBase64 = '';

  const PendingShareRequest.file({
    required this.filename,
    required this.dataBase64,
  })  : isFile = true,
        text = '',
        subject = '',
        packageName = '';

  final bool isFile;
  final String text;
  final String subject;
  final String packageName;
  final String filename;
  final String dataBase64;

  bool matches(PendingShareRequest other) {
    return isFile == other.isFile &&
        text == other.text &&
        subject == other.subject &&
        packageName == other.packageName &&
        filename == other.filename &&
        dataBase64 == other.dataBase64;
  }
}

class PendingPhoneHandoffRequest {
  const PendingPhoneHandoffRequest({required this.url});

  final String url;

  bool matches(PendingPhoneHandoffRequest other) => url == other.url;
}

class PendingMirrorRequest {
  const PendingMirrorRequest({required this.requestedAtMs});

  final int requestedAtMs;

  bool matches(PendingMirrorRequest other) => requestedAtMs == other.requestedAtMs;
}

class BridgeClient extends ChangeNotifier {
  BridgeClient({
    SettingsStore? settingsStore,
    NotificationService? notifications,
  })  : _settingsStore = settingsStore ?? SettingsStore(),
        _notifications = notifications ?? NotificationService.instance;

  final SettingsStore _settingsStore;
  final NotificationService _notifications;

  WizardSettings _settings = const WizardSettings();
  WizardSettings get settings => _settings;

  BridgeConnectionState _connectionState = BridgeConnectionState.demo;
  BridgeConnectionState get connectionState => _connectionState;

  HostStatus _hostStatus = HostStatus.demo();
  HostStatus get hostStatus => _hostStatus;

  final List<AgentTask> _tasks = <AgentTask>[];
  List<AgentTask> get tasks => List.unmodifiable(_tasks);

  List<AgentSession> _sessions = <AgentSession>[];
  List<AgentSession> get sessions => List.unmodifiable(_sessions);
  bool _sessionsLoading = false;
  bool get sessionsLoading => _sessionsLoading;
  final Map<String, List<SessionTranscriptMessage>> _demoTranscripts = {};

  int get sessionsNeedingResponseCount =>
      _sessions.where((s) => s.needsResponse).length;
  int get activeSessionsCount =>
      _sessions.where((s) => s.needsResponse || s.isRunning || s.isOpen).length;

  String? _selectedTaskId;
  AgentTask? get activeOrSelectedTask {
    if (_selectedTaskId != null) {
      for (final t in _tasks) {
        if (t.id == _selectedTaskId) return t;
      }
    }
    return _tasks.isNotEmpty ? _tasks.first : null;
  }

  String _selectedAgent = 'agy';
  String get selectedAgent => _selectedAgent;

  String _selectedMode = 'auto';
  String get selectedMode => _selectedMode;

  String _selectedEffort = 'high';
  String get selectedEffort => _selectedEffort;

  String _selectedWorkspace = '~/Work';
  String get selectedWorkspace => _selectedWorkspace;

  String? _lastError;
  String? get lastError => _lastError;

  WizardMood _mood = WizardMood.idle;
  WizardMood get mood => _mood;

  String _wizardQuip = WizardMood.idle.defaultQuip;
  String get wizardQuip => _wizardQuip;

  SystemState _systemState = SystemState.demo();
  SystemState get systemState => _systemState;

  bool _systemLoading = false;
  bool get systemLoading => _systemLoading;

  String? _systemMessage;
  String? get systemMessage => _systemMessage;

  DirectoryListing? _currentDirectory;
  DirectoryListing? get currentDirectory => _currentDirectory;

  bool _filesLoading = false;
  bool get filesLoading => _filesLoading;

  bool _showHiddenFiles = false;
  bool get showHiddenFiles => _showHiddenFiles;

  String? _filesError;
  String? get filesError => _filesError;

  String? _pendingPromptDraft;
  String? consumePendingPromptDraft() {
    final draft = _pendingPromptDraft;
    _pendingPromptDraft = null;
    return draft;
  }

  void stageAgentInDirectory(String dirPath, {String? filePath}) {
    _selectedWorkspace = dirPath;
    if (filePath != null && filePath.isNotEmpty) {
      _pendingPromptDraft = 'Inspect $filePath';
    }
    notifyListeners();
  }

  String? _pendingTerminalCwd;
  String? consumePendingTerminalCwd() {
    final cwd = _pendingTerminalCwd;
    _pendingTerminalCwd = null;
    return cwd;
  }

  void stageTerminalInDirectory(String dirPath) {
    _pendingTerminalCwd = dirPath;
    notifyListeners();
  }

  WebSocket? _ws;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _reconnectTimer;
  Timer? _celebrateResetTimer;
  Timer? _demoTimer;
  Timer? _batteryTimer;
  Timer? _vitalsTimer;
  Timer? _ringTimer;
  String _lastReportedName = '';
  final Set<String> _watchedTaskIds = <String>{};

  bool _isRinging = false;
  bool get isRinging => _isRinging;

  List<String> _desktopClipboardHistory = const [];
  List<String> get desktopClipboardHistory => List.unmodifiable(_desktopClipboardHistory);

  List<AgentUsageInfo> _agentUsage = const [];
  List<AgentUsageInfo> get agentUsage => List.unmodifiable(_agentUsage);

  String _detectedTailscaleIp = '';
  String get detectedTailscaleIp =>
      _detectedTailscaleIp.isNotEmpty ? _detectedTailscaleIp : _settings.tailscaleHost;

  void _configureTlsOverrides() {
    if (_settings.useTls && !_settings.demoMode && _settings.host.isNotEmpty) {
      HttpOverrides.global = WizardTlsOverrides(
        allowedHost: _settings.host,
        allowedAltHost: _settings.tailscaleHost,
        allowedPort: _settings.port,
        pinnedSha256: _settings.tlsFingerprint,
      );
    } else {
      HttpOverrides.global = null;
    }
  }

  PendingPairingRequest? _pendingPairing;
  PendingPairingRequest? get pendingPairing => _pendingPairing;

  PendingShareRequest? _pendingShare;
  PendingShareRequest? get pendingShare => _pendingShare;

  PendingPhoneHandoffRequest? _pendingPhoneHandoff;
  PendingPhoneHandoffRequest? get pendingPhoneHandoff => _pendingPhoneHandoff;

  PendingMirrorRequest? _pendingMirror;
  PendingMirrorRequest? get pendingMirror => _pendingMirror;
  final Set<String> _notifiedTaskIds = <String>{};
  bool _disposed = false;

  bool _notificationAccessEnabled = false;
  bool get notificationAccessEnabled => _notificationAccessEnabled;

  String _desktopClipboardPreview = '';
  String get desktopClipboardPreview => _desktopClipboardPreview;

  List<Map<String, dynamic>> _continuityApps = const [
    {'id': 'browser', 'label': 'Chrome / Browser', 'available': true},
    {'id': 'spotify', 'label': 'Spotify', 'available': true},
    {'id': 'terminal', 'label': 'Terminal', 'available': true},
    {'id': 'files', 'label': 'Files', 'available': true},
  ];
  List<Map<String, dynamic>> get continuityApps => List.unmodifiable(_continuityApps);

  final List<Map<String, dynamic>> _continuityActivity = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> get continuityActivity => List.unmodifiable(_continuityActivity);

  String? _continuityBanner;
  String? get continuityBanner => _continuityBanner;

  WizardPalette _desktopPalette = WizardPalette.tokyoNight;
  WizardPalette get desktopPalette => _desktopPalette;
  WizardPalette get activePalette => _settings.syncOmarchyTheme
      ? _desktopPalette
      : WizardPalette.byName(_settings.themeOverride);

  WizardAvatarStyle get avatarStyle => WizardAvatarStyle.fromId(_settings.avatarStyle);
  WizardAvatarStyle get launcherIcon => WizardAvatarStyle.fromId(_settings.launcherIcon);

  Future<void> setAvatarStyle(WizardAvatarStyle style) async {
    _settings = _settings.copyWith(avatarStyle: style.id);
    await _settingsStore.save(_settings);
    notifyListeners();
  }

  Future<bool> setLauncherIcon(WizardAvatarStyle style) async {
    final ok = await ContinuityService.instance.setLauncherIcon(style.id);
    if (ok) {
      _settings = _settings.copyWith(launcherIcon: style.id);
      await _settingsStore.save(_settings);
      notifyListeners();
    }
    return ok;
  }

  void _syncActiveColors() {
    WizardColors.apply(activePalette);
  }

  void _applyDesktopThemeJson(Map<String, dynamic> themeJson, {bool persist = true}) {
    final parsed = WizardPalette.fromOmarchyJson(themeJson);
    _desktopPalette = parsed;
    _syncActiveColors();
    if (persist && !_settings.demoMode) {
      final encoded = jsonEncode(parsed.toOmarchyJson());
      if (encoded != _settings.cachedThemeJson) {
        _settings = _settings.copyWith(cachedThemeJson: encoded);
        unawaited(_settingsStore.save(_settings));
      }
    }
    notifyListeners();
  }

  Future<void> updateThemePreferences({
    bool? syncOmarchyTheme,
    String? themeOverride,
  }) async {
    _settings = _settings.copyWith(
      syncOmarchyTheme: syncOmarchyTheme,
      themeOverride: themeOverride,
    );
    _syncActiveColors();
    await _settingsStore.save(_settings);
    notifyListeners();
    if (_settings.syncOmarchyTheme && !_settings.demoMode) {
      unawaited(refreshDesktopTheme());
    }
  }

  Future<void> refreshDesktopTheme() async {
    if (_settings.demoMode) return;
    try {
      final resp = await http
          .get(
            Uri.parse('${_settings.httpBaseUrl}/api/theme/current'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        _applyDesktopThemeJson(decoded);
      }
    } catch (_) {}
  }

  Future<void> init() async {
    _settings = await _settingsStore.load();
    _selectedMode = _settings.defaultMode;
    _selectedEffort = _settings.defaultEffort;
    if (_settings.cachedThemeJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(_settings.cachedThemeJson);
        if (decoded is Map<String, dynamic>) {
          _desktopPalette = WizardPalette.fromOmarchyJson(decoded);
        }
      } catch (_) {}
    }
    _syncActiveColors();
    _configureTlsOverrides();

    _notificationAccessEnabled =
        await ContinuityService.instance.isNotificationListenerEnabled();
    ContinuityService.instance.startListening(
      onShare: (share) {
        queueIncomingShare(
          text: share.text,
          subject: share.subject,
          packageName: share.packageName,
        );
      },
      onFileShare: (fileShare) {
        queueIncomingFileShare(fileShare.filename, fileShare.dataBase64);
      },
      onPairUri: (pairUri) {
        queuePairingUri(pairUri);
      },
      onRelayedNotification: (relayed) {
        _continuityActivity.insert(0, {
          ...relayed,
          'ts': DateTime.now().toIso8601String(),
        });
        if (_continuityActivity.length > 25) {
          _continuityActivity.removeLast();
        }
        notifyListeners();
      },
      onRingStopped: () {
        _ringTimer?.cancel();
        if (_isRinging) {
          _isRinging = false;
          notifyListeners();
        }
      },
      onPowerNetState: _handlePowerNetState,
    );
    _powerState = await ContinuityService.instance.getPowerNetState();

    if (_settings.demoMode) {
      _activateDemoMode();
    } else {
      await connect();
    }

    final initialPairUri = await ContinuityService.instance.consumePendingPairUri();
    if (initialPairUri != null) {
      queuePairingUri(initialPairUri);
    }

    final initialShareRaw = await ContinuityService.instance.consumePendingShareRaw();
    if (initialShareRaw != null) {
      final ev = initialShareRaw['event']?.toString() ?? 'share';
      if (ev == 'share_file') {
        final b64 = initialShareRaw['dataBase64']?.toString() ?? '';
        if (b64.isNotEmpty) {
          queueIncomingFileShare(
            initialShareRaw['filename']?.toString() ?? 'shared_file',
            b64,
          );
        }
      } else {
        final txt = initialShareRaw['text']?.toString() ?? '';
        if (txt.isNotEmpty) {
          queueIncomingShare(
            text: txt,
            subject: initialShareRaw['subject']?.toString() ?? '',
            packageName: initialShareRaw['packageName']?.toString() ?? '',
          );
        }
      }
    }
  }

  void setSelectedAgent(String agent) {
    _selectedAgent = agent;
    notifyListeners();
  }

  void setSelectedMode(String mode) {
    _selectedMode = mode;
    notifyListeners();
  }

  void setSelectedEffort(String effort) {
    _selectedEffort = effort;
    notifyListeners();
  }

  void setSelectedWorkspace(String workspace) {
    _selectedWorkspace = workspace;
    notifyListeners();
  }

  void selectTask(String taskId) {
    _selectedTaskId = taskId;
    notifyListeners();
    if (!_settings.demoMode) {
      unawaited(refreshTaskDetails(taskId));
    }
  }

  void setListeningMood(bool listening) {
    if (_hasRunningTask) return;
    _setMood(listening ? WizardMood.listening : WizardMood.idle);
  }

  void triggerWizardBoop() {
    const boops = [
      'Boop! +10 Arcane Mana ✨',
      'Arcane Agy loves tidy diffs!',
      'Ready to cast spells on Omarchy!',
      'May your builds stay forever green 🌟',
      'Hyprland windows aligned, Master Wizard!',
    ];
    final nextQuip = boops[DateTime.now().millisecond % boops.length];
    _wizardQuip = nextQuip;
    if (!_hasRunningTask) {
      _mood = WizardMood.celebrating;
      _celebrateResetTimer?.cancel();
      _celebrateResetTimer = Timer(const Duration(seconds: 2), () {
        if (!_hasRunningTask && !_disposed) {
          _setMood(WizardMood.idle);
        }
      });
    }
    notifyListeners();
  }

  bool get _hasRunningTask => _tasks.any((t) => t.status == TaskStatus.running);

  void _setMood(WizardMood next, {String? quip}) {
    _mood = next;
    _wizardQuip = quip ?? next.defaultQuip;
    notifyListeners();
  }

  Future<void> updateSettings(WizardSettings next) async {
    _settings = next;
    _syncActiveColors();
    _configureTlsOverrides();
    await _settingsStore.save(next);
    unawaited(ContinuityService.instance.saveSecureToken(next.token));
    _lastError = null;
    if (next.demoMode) {
      await _disconnectSocket();
      _activateDemoMode();
    } else {
      await connect();
    }
  }

  Future<void> updateRelayPreferences({
    bool? relayNotifications,
    bool? relayCalls,
    bool? allowRemoteCallAnswer,
  }) async {
    _settings = _settings.copyWith(
      relayNotifications: relayNotifications,
      relayCalls: relayCalls,
      allowRemoteCallAnswer: allowRemoteCallAnswer,
    );
    await _settingsStore.save(_settings);
    notifyListeners();
  }

  void _activateDemoMode() {
    _connectionState = BridgeConnectionState.demo;
    _hostStatus = HostStatus.demo();
    _systemState = SystemState.demo();
    _currentDirectory = DirectoryListing.demo();
    if (!_hostStatus.availableAgents.contains(_selectedAgent)) {
      _selectedAgent = _hostStatus.defaultAgent;
    }
    if (!_hostStatus.workspaces.contains(_selectedWorkspace)) {
      _selectedWorkspace = _hostStatus.workspaces.first;
    }
    _lastError = null;
    _sessions = AgentSession.demoList();
    unawaited(ContinuityService.instance.stopBackgroundService());
    unawaited(refreshAgentUsage());
    _setMood(_hasRunningTask ? WizardMood.casting : WizardMood.idle);
  }

  Future<void> setKeepAliveBackground(bool enabled) async {
    _settings = _settings.copyWith(keepAliveBackground: enabled);
    await _settingsStore.save(_settings);
    notifyListeners();
    if (enabled && !_settings.demoMode) {
      unawaited(
        ContinuityService.instance.startBackgroundService(
          subtitle: 'Connected to ${_settings.host}:${_settings.port}',
        ),
      );
    } else {
      unawaited(ContinuityService.instance.stopBackgroundService());
    }
  }

  bool _isAppForeground = true;
  bool get isAppForeground => _isAppForeground;
  PowerNetState _powerState = const PowerNetState();
  PowerNetState get powerState => _powerState;
  int _consecutiveConnectFailures = 0;
  String _hibernatedOnNetworkSig = '';
  DateTime? _lastVitalsRefreshAt;
  int _lastReportedBattery = -1;
  bool? _lastReportedCharging;
  String _lastReportedNetworkType = '';
  int _lastReportedSignalBars = -2;
  bool? _lastReportedHotspot;
  bool? _lastReportedProximity;
  bool _wasDisconnectedWhileProximityArmed = false;

  /// Human-readable summary of the KDE Connect-style event-driven power state.
  String get powerStatusSummary {
    if (_settings.demoMode) {
      return 'Demo Mode · Zero network or background activity';
    }
    if (!_powerState.hasLanOrVpn && _isPrivateLanOnlyTarget()) {
      return 'Hibernated (No Wi-Fi / VPN) · 0% idle drain until NetworkCallback wakes';
    }
    if (_hibernatedOnNetworkSig.isNotEmpty) {
      return 'Hibernated on unknown Wi-Fi · Waiting for home network change';
    }
    if (!_powerState.screenInteractive || _powerState.deviceIdle) {
      return 'Screen-Off Radio Sleep · Zero timers & zero client pings (DTIM push ready)';
    }
    if (_powerState.powerSave) {
      return 'Battery Saver Throttled · Event-driven pushes only';
    }
    return 'Event-Driven Link · NetworkCallback + Zero WakeLocks';
  }

  bool _isPrivateLanOnlyTarget() {
    if (_settings.tailscaleHost.trim().isNotEmpty) return false;
    final h = _settings.host.trim().toLowerCase();
    if (h.endsWith('.local') || h.startsWith('192.168.') || h.startsWith('10.')) {
      return true;
    }
    final parts = h.split('.');
    if (parts.length == 4 && parts[0] == '172') {
      final second = int.tryParse(parts[1]) ?? -1;
      if (second >= 16 && second <= 31) return true;
    }
    return false;
  }

  void _applyRadioFriendlyPingInterval() {
    try {
      // KDE/Apple Continuity trick: disable client-initiated WS pings whenever screen is off
      // or in Doze/Battery Saver so the Wi-Fi chip stays in low-power IEEE 802.11 DTIM sleep!
      if (!_powerState.screenInteractive ||
          _powerState.deviceIdle ||
          _powerState.powerSave ||
          !_isAppForeground) {
        _ws?.pingInterval = null;
      } else {
        _ws?.pingInterval = const Duration(seconds: 60);
      }
    } catch (_) {}
  }

  void _handlePowerNetState(PowerNetState next) {
    if (_disposed) return;
    final prev = _powerState;
    _powerState = next;

    // 1. Screen turned OFF or entered Doze / Battery Saver -> freeze all timers & screen streams!
    if (!next.screenInteractive || next.deviceIdle || next.powerSave) {
      _vitalsTimer?.cancel();
      _batteryTimer?.cancel();
      _applyRadioFriendlyPingInterval();
      if (!next.screenInteractive) {
        if (_phoneMirrorStreaming) {
          unawaited(stopPhoneMirrorStream());
        }
        unawaited(ContinuityService.instance.stopGyroPointer());
      }
    }

    // 2. Charging cable plugged/unplugged -> single event-driven battery push (zero polling!)
    if (next.reason == 'power_connected' || next.reason == 'power_disconnected') {
      if (!_settings.demoMode && _connectionState == BridgeConnectionState.connected) {
        unawaited(_reportDeviceBattery(force: true));
      }
    }

    // 3. Network signature changed or Wi-Fi/VPN came online -> wake from hibernation immediately!
    final netChanged = next.networkSig != prev.networkSig;
    final lanCameUp = !prev.hasLanOrVpn && next.hasLanOrVpn;
    if (netChanged || lanCameUp) {
      _hibernatedOnNetworkSig = '';
      _consecutiveConnectFailures = 0;
      if (!_settings.demoMode) {
        if (!next.hasLanOrVpn && _isPrivateLanOnlyTarget()) {
          // Walked out of Wi-Fi onto mobile data without Tailscale -> stop retrying immediately!
          _reconnectTimer?.cancel();
          if (_settings.proximityAutoLock) {
            _wasDisconnectedWhileProximityArmed = true;
          }
          unawaited(_disconnectSocket());
          _connectionState = BridgeConnectionState.disconnected;
          notifyListeners();
          return;
        }
        if (_connectionState != BridgeConnectionState.connected &&
            _connectionState != BridgeConnectionState.connecting) {
          unawaited(connect());
          return;
        } else if (netChanged && _connectionState == BridgeConnectionState.connected) {
          unawaited(_reportDeviceBattery(force: true));
        }
      }
    } else if (!next.hasLanOrVpn && _isPrivateLanOnlyTarget() && !_settings.demoMode) {
      _reconnectTimer?.cancel();
      if (_settings.proximityAutoLock) {
        _wasDisconnectedWhileProximityArmed = true;
      }
      if (_connectionState != BridgeConnectionState.disconnected) {
        unawaited(_disconnectSocket());
        _connectionState = BridgeConnectionState.disconnected;
      }
      notifyListeners();
      return;
    }

    // 4. Screen turned ON -> restore interactive timers and refresh shade once if stale (>60s)
    if (!prev.screenInteractive && next.screenInteractive && !_settings.demoMode) {
      _applyRadioFriendlyPingInterval();
      if (_isAppForeground) {
        _startBatteryHeartbeat();
        _startVitalsTicker();
      }
      final wsOpen = _ws != null && _ws!.readyState == WebSocket.open;
      if (!wsOpen && _connectionState != BridgeConnectionState.connecting) {
        _hibernatedOnNetworkSig = '';
        unawaited(connect());
      } else {
        final now = DateTime.now();
        if (_lastVitalsRefreshAt == null ||
            now.difference(_lastVitalsRefreshAt!).inSeconds >= 60) {
          unawaited(refreshVitalsShade());
        }
        unawaited(_reportDeviceBattery());
      }
    }
    notifyListeners();
  }

  void setAppLifecycle({required bool isForeground}) {
    if (_isAppForeground == isForeground) {
      if (isForeground) ensureConnectedOnResume();
      return;
    }
    _isAppForeground = isForeground;
    _applyRadioFriendlyPingInterval();
    if (!isForeground) {
      // Never poll timers in the background — rely strictly on push WebSocket + OS Broadcasts!
      _batteryTimer?.cancel();
      _vitalsTimer?.cancel();
      // Keep full-OS MediaProjection alive across apps; only stop fallback window-only capture!
      if (_phoneMirrorStreaming && !_fullScreenProjectionActive) {
        unawaited(stopPhoneMirrorStream());
      }
    } else if (!_settings.demoMode) {
      _hibernatedOnNetworkSig = '';
      _consecutiveConnectFailures = 0;
      _startBatteryHeartbeat();
      _startVitalsTicker();
      ensureConnectedOnResume();
    }
  }

  void ensureConnectedOnResume() {
    if (_disposed || _settings.demoMode) {
      unawaited(refreshVitalsShade());
      return;
    }
    if (_settings.keepAliveBackground) {
      unawaited(
        ContinuityService.instance.startBackgroundService(
          subtitle: 'Connected to ${_settings.host}:${_settings.port}',
        ),
      );
    }
    final wsOpen = _ws != null && _ws!.readyState == WebSocket.open;
    if (!wsOpen && _connectionState != BridgeConnectionState.connecting) {
      unawaited(connect());
    } else {
      unawaited(refreshVitalsShade());
      unawaited(refreshSessions());
    }
  }

  Future<void> connect() async {
    if (_settings.demoMode) {
      _activateDemoMode();
      return;
    }
    if (!_powerState.hasLanOrVpn && _isPrivateLanOnlyTarget()) {
      _reconnectTimer?.cancel();
      _connectionState = BridgeConnectionState.disconnected;
      _lastError = 'Waiting for Wi-Fi or Tailscale network (0% battery hibernation)';
      notifyListeners();
      return;
    }
    if (_settings.keepAliveBackground) {
      unawaited(
        ContinuityService.instance.startBackgroundService(
          subtitle: 'Linking to ${_settings.host}:${_settings.port}...',
        ),
      );
    }
    _reconnectTimer?.cancel();
    await _disconnectSocket();
    _configureTlsOverrides();
    _connectionState = BridgeConnectionState.connecting;
    _lastError = null;
    notifyListeners();

    try {
      Future<WebSocket> openWs(String wsUrl) {
        return WebSocket.connect(
          wsUrl,
          headers: {'Authorization': 'Bearer ${_settings.token}'},
        ).timeout(const Duration(seconds: 6));
      }

      try {
        _ws = await openWs(_settings.wsUrlFor(_settings.host, '/ws'));
        if (_settings.runtimeOverrideHost.isNotEmpty) {
          _settings = _settings.copyWith(runtimeOverrideHost: '');
        }
        _usingTailscaleFailover = false;
      } catch (lanErr) {
        final tsHost = _settings.tailscaleHost.trim();
        if (tsHost.isNotEmpty && tsHost != _settings.host.trim()) {
          final tsWsUrl = _settings.wsUrlFor(tsHost, '/ws');
          _ws = await openWs(tsWsUrl);
          _settings = _settings.copyWith(runtimeOverrideHost: tsHost);
          _usingTailscaleFailover = true;
        } else {
          rethrow;
        }
      }
      _consecutiveConnectFailures = 0;
      _hibernatedOnNetworkSig = '';
      _applyRadioFriendlyPingInterval();

      _connectionState = BridgeConnectionState.connected;
      _wsSub = _ws!.listen(
        _handleWsMessage,
        onError: (Object err) {
          _lastError = 'Stream error: $err';
          _scheduleReconnect();
        },
        onDone: () {
          if (!_settings.demoMode && !_disposed) {
            _scheduleReconnect();
          }
        },
        cancelOnError: true,
      );
      notifyListeners();
      if (_settings.proximityAutoLock &&
          _wasDisconnectedWhileProximityArmed &&
          _isAppForeground) {
        _wasDisconnectedWhileProximityArmed = false;
        unawaited(authenticateAndUnlockDesktop());
      } else {
        _wasDisconnectedWhileProximityArmed = false;
      }
      unawaited(_reportDeviceBattery(force: true));
      unawaited(refreshSystemState());
      unawaited(browseDirectory());
      unawaited(refreshSessions());
    } catch (err) {
      _connectionState = BridgeConnectionState.disconnected;
      _lastError = 'Could not reach Omarchy bridge (${_settings.host}:${_settings.port}): $err';
      notifyListeners();
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || _settings.demoMode) return;
    if (_settings.proximityAutoLock) {
      _wasDisconnectedWhileProximityArmed = true;
    }
    _connectionState = BridgeConnectionState.disconnected;
    _reconnectTimer?.cancel();

    // KDE Connect battery rule #1: if there is no Wi-Fi/VPN for a private LAN host,
    // schedule ZERO timers — ConnectivityManager.NetworkCallback will wake us instantly!
    if (!_powerState.hasLanOrVpn && _isPrivateLanOnlyTarget()) {
      notifyListeners();
      return;
    }

    _consecutiveConnectFailures++;
    // KDE Connect battery rule #2: on an unknown Wi-Fi network in background/screen-off,
    // stop retrying after 4 exponential attempts until NetworkCallback reports a network change!
    if ((!_isAppForeground || !_powerState.screenInteractive || _powerState.deviceIdle) &&
        _consecutiveConnectFailures >= 4 &&
        _powerState.networkSig.isNotEmpty) {
      _hibernatedOnNetworkSig = _powerState.networkSig;
      notifyListeners();
      return;
    }

    const backoffSecs = <int>[3, 8, 20, 45, 90];
    final idx = (_consecutiveConnectFailures - 1).clamp(0, backoffSecs.length - 1);
    final delaySec = backoffSecs[idx];
    notifyListeners();
    _reconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (!_disposed && !_settings.demoMode) {
        unawaited(connect());
      }
    });
  }

  Future<void> _disconnectSocket() async {
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.close();
    } catch (_) {}
    _ws = null;
  }

  void _handleWsMessage(dynamic raw) {
    if (raw is! String) return;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final type = decoded['type']?.toString() ?? '';
      final data = decoded['data'];
      if (data is! Map<String, dynamic>) return;

      switch (type) {
        case 'hello':
          if (data['status'] is Map<String, dynamic>) {
            final statusMap = data['status'] as Map<String, dynamic>;
            _applyHostStatus(HostStatus.fromJson(statusMap));
            if (statusMap['theme'] is Map<String, dynamic>) {
              _applyDesktopThemeJson(statusMap['theme'] as Map<String, dynamic>);
            }
            final tsIp = statusMap['tailscale_ip']?.toString() ?? '';
            if (tsIp.isNotEmpty) {
              _detectedTailscaleIp = tsIp;
            }
          }
          unawaited(_reportDeviceBattery());
          _startBatteryHeartbeat();
          _startVitalsTicker();
          unawaited(refreshVitalsShade());
          if (data['tasks'] is List) {
            _tasks
              ..clear()
              ..addAll(
                (data['tasks'] as List)
                    .whereType<Map<String, dynamic>>()
                    .map(AgentTask.fromJson),
              );
            for (final t in _tasks) {
              if (t.status == TaskStatus.running) {
                _watchedTaskIds.add(t.id);
              } else if (_watchedTaskIds.remove(t.id) &&
                  (t.status == TaskStatus.completed ||
                      t.status == TaskStatus.failed)) {
                _onTaskTerminal(
                  t,
                  success: t.status == TaskStatus.completed,
                );
              }
            }
          }
          _syncMoodFromTasks();
          break;
        case 'task.started':
          final task = AgentTask.fromJson(data);
          _watchedTaskIds.add(task.id);
          _upsertTask(task);
          _selectedTaskId = task.id;
          _setMood(WizardMood.casting, quip: 'Casting "${task.prompt}"...');
          break;
        case 'task.event':
          final taskId = data['task_id']?.toString();
          final evJson = data['event'];
          if (taskId != null && evJson is Map<String, dynamic>) {
            _appendTaskEvent(
              taskId,
              TaskEvent.fromJson(evJson),
              conversationId: data['conversation_id']?.toString(),
            );
          }
          break;
        case 'task.completed':
          final task = AgentTask.fromJson(data);
          _upsertTask(task);
          _onTaskTerminal(task, success: true);
          break;
        case 'task.failed':
          final task = AgentTask.fromJson(data);
          _upsertTask(task);
          _onTaskTerminal(task, success: false);
          break;
        case 'task.cancelled':
          final task = AgentTask.fromJson(data);
          _upsertTask(task);
          _syncMoodFromTasks();
          break;
        case 'agent.default_changed':
          final nextDefault = data['default_agent']?.toString();
          if (nextDefault != null) {
            _hostStatus = HostStatus(
              hostname: _hostStatus.hostname,
              osName: _hostStatus.osName,
              osVersion: _hostStatus.osVersion,
              defaultAgent: nextDefault,
              availableAgents: _hostStatus.availableAgents,
              workspaces: _hostStatus.workspaces,
              runningTasks: _hostStatus.runningTasks,
            );
            notifyListeners();
          }
          break;
        case 'theme.changed':
          _applyDesktopThemeJson(data);
          break;
        case 'continuity.clipboard_update':
          final txt = data['text']?.toString() ?? '';
          final rawHist = data['history'] as List<dynamic>?;
          if (rawHist != null) {
            _desktopClipboardHistory = rawHist.map((e) => e.toString()).toList();
          }
          if (txt.isNotEmpty) {
            _desktopClipboardPreview = txt;
            if (_settings.autoSyncClipboard) {
              unawaited(Clipboard.setData(ClipboardData(text: txt)));
              _continuityBanner = 'Auto-synced desktop clipboard to phone';
            }
          }
          notifyListeners();
          break;
        case 'phone.reply':
          final replyId = data['reply_id']?.toString() ?? '';
          final replyText = data['text']?.toString() ?? '';
          if (replyId.isNotEmpty && replyText.isNotEmpty) {
            unawaited(
              ContinuityService.instance.replyToNotification(replyId, replyText),
            );
            _recordContinuityActivity('message', 'Inline Reply Sent', replyText);
          }
          break;
        case 'phone.ring':
          final duration = (data['duration'] as num?)?.toInt() ?? 15;
          _ringTimer?.cancel();
          _isRinging = true;
          notifyListeners();
          unawaited(ContinuityService.instance.ringPhone(duration: duration));
          _ringTimer = Timer(Duration(seconds: duration), () {
            if (!_disposed && _isRinging) {
              _isRinging = false;
              notifyListeners();
            }
          });
          break;
        case 'security.challenge':
          final nonce = data['nonce']?.toString() ?? '';
          final title = data['title']?.toString() ?? 'Approve Omarchy Action';
          final subtitle = data['subtitle']?.toString() ?? 'Authenticate to confirm';
          if (nonce.isNotEmpty) {
            unawaited(_handleSecurityChallenge(nonce, title, subtitle));
          }
          break;
        case 'continuity.file_offer':
          final fPath = data['path']?.toString() ?? '';
          final fName = data['name']?.toString() ?? '';
          final fSize = (data['size'] as num?)?.toInt() ?? 0;
          if (fPath.isNotEmpty && fName.isNotEmpty) {
            _incomingFileOffer = {
              'path': fPath,
              'name': fName,
              'size': fSize,
            };
            _continuityBanner = 'Desktop sent file: $fName';
            _recordContinuityActivity('file', 'File Offered', fName);
            notifyListeners();
          }
          break;
        case 'continuity.handoff_to_phone':
          final targetUrl = data['url']?.toString().trim() ?? '';
          if (targetUrl.isNotEmpty) {
            _pendingPhoneHandoff = PendingPhoneHandoffRequest(url: targetUrl);
            _continuityBanner = 'Desktop sent link: $targetUrl';
            _recordContinuityActivity('handoff', 'Continue on Phone', targetUrl);
            notifyListeners();
          }
          break;
        case 'phone.call_action':
          final act = data['action']?.toString().trim().toLowerCase() ?? '';
          final numStr = data['number']?.toString().trim() ?? '';
          if (act == 'decline' && _settings.relayCalls) {
            unawaited(ContinuityService.instance.handleCallAction('decline'));
            _recordContinuityActivity('call', 'Desktop Call Control', 'DECLINED');
          } else if (act == 'accept' && _settings.relayCalls && _settings.allowRemoteCallAnswer) {
            unawaited(ContinuityService.instance.handleCallAction('accept'));
            _recordContinuityActivity('call', 'Desktop Call Control', 'ANSWERED');
          } else if (act == 'accept') {
            _continuityBanner = 'Enable "Allow Remote Call Answer" in Continuity to answer calls from PC';
            notifyListeners();
          } else if (act == 'dial' && _isAppForeground && numStr.isNotEmpty) {
            unawaited(ContinuityService.instance.handleCallAction('dial', number: numStr));
            _recordContinuityActivity('call', 'Desktop Dialer', numStr);
          }
          break;
        case 'phone.hotspot_request':
          _continuityBanner = 'Desktop requested Personal Hotspot';
          _recordContinuityActivity('handoff', 'Personal Hotspot', 'Requested from Omarchy');
          if (_isAppForeground && _powerState.screenInteractive) {
            unawaited(ContinuityService.instance.openHotspotSettings());
          } else {
            notifyListeners();
          }
          break;
        case 'phone.mirror_request':
          if (!_phoneMirrorStreaming) {
            _pendingMirror = PendingMirrorRequest(
              requestedAtMs: DateTime.now().millisecondsSinceEpoch,
            );
            _continuityBanner = 'Omarchy desktop requested Phone Screen Mirroring';
            notifyListeners();
          }
          break;
        case 'sessions.updated':
          final rawSessions = data['sessions'] as List<dynamic>?;
          if (rawSessions != null) {
            _sessions = rawSessions
                .whereType<Map<dynamic, dynamic>>()
                .map((m) => AgentSession.fromJson(Map<String, dynamic>.from(m)))
                .toList();
            notifyListeners();
          }
          break;
        case 'session.needs_response':
          final rawSess = data['session'];
          if (rawSess is Map<dynamic, dynamic>) {
            final session = AgentSession.fromJson(Map<String, dynamic>.from(rawSess));
            _upsertSession(session);
            _setMood(
              WizardMood.awaitingApproval,
              quip: '${session.title} needs your response!',
            );
            if (_settings.notifyOnComplete) {
              unawaited(
                _notifications.notifySessionAlert(
                  sessionId: session.id,
                  sessionTitle: session.title,
                  body: session.pendingQuestions.isNotEmpty
                      ? session.pendingQuestions.first.question
                      : session.lastActivity,
                  needsResponse: true,
                ),
              );
            }
          }
          break;
        case 'session.completed':
          final rawSess = data['session'];
          if (rawSess is Map<dynamic, dynamic>) {
            final session = AgentSession.fromJson(Map<String, dynamic>.from(rawSess));
            _upsertSession(session);
            if (_settings.notifyOnComplete) {
              unawaited(
                _notifications.notifySessionAlert(
                  sessionId: session.id,
                  sessionTitle: session.title,
                  body: session.lastActivity,
                  needsResponse: false,
                ),
              );
            }
          }
          break;
      }
    } catch (e) {
      debugPrint('WS parse error: $e');
    }
  }

  void _applyHostStatus(HostStatus status) {
    _hostStatus = status;
    if (!status.availableAgents.contains(_selectedAgent)) {
      _selectedAgent = status.defaultAgent;
    }
    if (status.workspaces.isNotEmpty &&
        !status.workspaces.contains(_selectedWorkspace)) {
      _selectedWorkspace = status.workspaces.first;
    }
    notifyListeners();
  }

  void _upsertTask(AgentTask task) {
    final idx = _tasks.indexWhere((t) => t.id == task.id);
    if (idx == -1) {
      _tasks.insert(0, task);
    } else {
      final existingEvents = _tasks[idx].events;
      _tasks[idx] = task.events.isEmpty
          ? task.copyWith(events: existingEvents)
          : task;
    }
    notifyListeners();
  }

  void _appendTaskEvent(
    String taskId,
    TaskEvent event, {
    String? conversationId,
  }) {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx == -1) return;
    final current = _tasks[idx];
    final updatedEvents = List<TaskEvent>.from(current.events)..add(event);
    _tasks[idx] = current.copyWith(
      events: updatedEvents,
      conversationId: conversationId ?? current.conversationId,
      summary: event.text.isNotEmpty ? event.text : current.summary,
    );
    if (event.kind.contains('plan') || _selectedMode == 'plan') {
      _mood = WizardMood.awaitingApproval;
    }
    notifyListeners();
  }

  void _onTaskTerminal(AgentTask task, {required bool success}) {
    _watchedTaskIds.remove(task.id);
    final isFirstAlert = _notifiedTaskIds.add(task.id);
    if (_settings.notifyOnComplete && isFirstAlert) {
      unawaited(_notifications.notifyTaskFinished(task));
    }
    _celebrateResetTimer?.cancel();
    _setMood(
      success ? WizardMood.celebrating : WizardMood.error,
      quip: success
          ? 'Spell complete! ${task.summary}'
          : 'Spell fizzled: ${task.summary}',
    );
    _celebrateResetTimer = Timer(const Duration(seconds: 4), () {
      if (!_disposed && !_hasRunningTask) {
        _setMood(WizardMood.idle);
      }
    });
  }

  void _syncMoodFromTasks() {
    if (_hasRunningTask) {
      _setMood(WizardMood.casting);
    } else {
      _setMood(WizardMood.idle);
    }
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ${_settings.token}',
      };

  Future<void> castSpell(
    String prompt, {
    String? conversationId,
    bool worktree = false,
  }) async {
    final cleanPrompt = prompt.trim();
    if (cleanPrompt.isEmpty) return;

    if (_settings.demoMode) {
      _runDemoSpell(cleanPrompt, conversationId: conversationId);
      return;
    }

    _lastError = null;
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/tasks'),
            headers: _headers,
            body: jsonEncode({
              'prompt': cleanPrompt,
              'agent': _selectedAgent,
              if (worktree) 'worktree': true,
              'mode': _selectedMode,
              'effort': _selectedEffort,
              'cwd': _selectedWorkspace,
              if (conversationId != null) 'conversation_id': conversationId,
            }),
          )
          .timeout(const Duration(seconds: 10));

      if (resp.statusCode >= 400) {
        _lastError = 'Bridge rejected spell (${resp.statusCode}): ${resp.body}';
        _setMood(WizardMood.error, quip: _lastError);
        return;
      }

      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      if (body['task'] is Map<String, dynamic>) {
        final task = AgentTask.fromJson(body['task'] as Map<String, dynamic>);
        _watchedTaskIds.add(task.id);
        _upsertTask(task);
        _selectedTaskId = task.id;
        _setMood(WizardMood.casting, quip: 'Casting via $_selectedAgent...');
      }
    } catch (err) {
      _lastError = 'Failed to reach Omarchy bridge: $err';
      _setMood(WizardMood.error, quip: _lastError);
    }
  }

  Future<void> cancelActiveSpell(String taskId) async {
    if (_settings.demoMode) {
      _demoTimer?.cancel();
      final idx = _tasks.indexWhere((t) => t.id == taskId);
      if (idx != -1) {
        _tasks[idx] = _tasks[idx].copyWith(
          status: TaskStatus.cancelled,
          finishedAt: DateTime.now(),
          summary: 'Spell cancelled by Archmage.',
        );
      }
      _setMood(WizardMood.idle, quip: 'Spell dispelled cleanly.');
      return;
    }

    try {
      await http.post(
        Uri.parse('${_settings.httpBaseUrl}/api/tasks/$taskId/cancel'),
        headers: _headers,
      );
    } catch (err) {
      _lastError = 'Failed to cancel spell: $err';
      notifyListeners();
    }
  }

  Future<void> refreshTaskDetails(String taskId) async {
    if (_settings.demoMode) return;
    try {
      final resp = await http.get(
        Uri.parse('${_settings.httpBaseUrl}/api/tasks/$taskId'),
        headers: _headers,
      );
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        if (decoded['task'] is Map<String, dynamic>) {
          _upsertTask(AgentTask.fromJson(decoded['task'] as Map<String, dynamic>));
        }
      }
    } catch (_) {}
  }

  Future<void> setDefaultOmarchyAgent(String agent) async {
    _selectedAgent = agent;
    if (_settings.demoMode) {
      _hostStatus = HostStatus(
        hostname: _hostStatus.hostname,
        osName: _hostStatus.osName,
        osVersion: _hostStatus.osVersion,
        defaultAgent: agent,
        availableAgents: _hostStatus.availableAgents,
        workspaces: _hostStatus.workspaces,
        runningTasks: _hostStatus.runningTasks,
      );
      notifyListeners();
      return;
    }

    try {
      await http.post(
        Uri.parse('${_settings.httpBaseUrl}/api/agent/default'),
        headers: _headers,
        body: jsonEncode({'agent': agent}),
      );
    } catch (err) {
      _lastError = 'Could not update default agent: $err';
      notifyListeners();
    }
  }

  Future<void> refreshSystemState() async {
    if (_settings.demoMode) {
      _systemState = SystemState.demo();
      notifyListeners();
      return;
    }
    _systemLoading = true;
    notifyListeners();
    try {
      final resp = await http
          .get(
            Uri.parse('${_settings.httpBaseUrl}/api/system/state'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        _systemState = SystemState.fromJson(decoded);
        if (_systemState.theme.palette != null) {
          _applyDesktopThemeJson(_systemState.theme.palette!);
        }
        _systemMessage = null;
      } else {
        _systemMessage = 'Telemetry error (${resp.statusCode})';
      }
    } catch (err) {
      _systemMessage = 'Failed to fetch OS state: $err';
    } finally {
      _systemLoading = false;
      notifyListeners();
    }
  }

  Future<bool> sendControlAction(
    String action, {
    Map<String, dynamic>? params,
  }) async {
    if (_settings.demoMode) {
      return _applyDemoControlAction(action, params ?? const {});
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/system/action'),
            headers: _headers,
            body: jsonEncode({
              'action': action,
              if (params != null && params.isNotEmpty) 'params': params,
            }),
          )
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      _systemMessage = decoded['message']?.toString();
      if (decoded['state'] is Map<String, dynamic>) {
        _systemState = SystemState.fromJson(
          decoded['state'] as Map<String, dynamic>,
        );
        if (_systemState.theme.palette != null) {
          _applyDesktopThemeJson(_systemState.theme.palette!);
        }
      }
      if (decoded['ok'] == true) {
        _wizardQuip = _systemMessage ?? _wizardQuip;
      }
      notifyListeners();
      return decoded['ok'] == true;
    } catch (err) {
      _systemMessage = 'Control action failed: $err';
      notifyListeners();
      return false;
    }
  }

  bool _applyDemoControlAction(String action, Map<String, dynamic> params) {
    final s = _systemState;
    switch (action) {
      case 'audio.set_volume':
        final pct = ((params['percent'] as num?)?.toInt() ?? 50).clamp(0, 100);
        _systemState = s.copyWith(
          audio: s.audio.copyWith(volume: pct, muted: false),
        );
        _systemMessage = 'Demo volume set to $pct%';
        break;
      case 'audio.toggle_mute':
        _systemState = s.copyWith(
          audio: s.audio.copyWith(muted: !s.audio.muted),
        );
        _systemMessage = _systemState.audio.muted ? 'Audio muted (demo)' : 'Audio unmuted (demo)';
        break;
      case 'audio.toggle_mic_mute':
        _systemState = s.copyWith(
          audio: s.audio.copyWith(micMuted: !s.audio.micMuted),
        );
        _systemMessage = 'Microphone mute toggled (demo)';
        break;
      case 'audio.set_sink':
        final targetName = params['name']?.toString() ?? '';
        _systemState = s.copyWith(
          audio: s.audio.copyWith(
            defaultSink: targetName,
            sinks: s.audio.sinks
                .map((sink) => sink.copyWith(active: sink.name == targetName))
                .toList(),
          ),
        );
        _systemMessage = 'Switched audio output (demo)';
        break;
      case 'media.select_player':
        final bus = params['bus_name']?.toString() ?? '';
        for (final p in s.audio.players) {
          if (p.busName == bus) {
            _systemState = s.copyWith(audio: s.audio.copyWith(player: p));
            _systemMessage = 'Selected ${p.identity} (demo)';
            break;
          }
        }
        break;
      case 'media.play_pause':
        final nextStatus = s.audio.player.status == 'Playing' ? 'Paused' : 'Playing';
        _systemState = s.copyWith(
          audio: s.audio.copyWith(player: s.audio.player.copyWith(status: nextStatus)),
        );
        _systemMessage = '$nextStatus (demo)';
        break;
      case 'media.toggle_shuffle':
        final nextShuffle = !(s.audio.player.shuffle ?? false);
        _systemState = s.copyWith(
          audio: s.audio.copyWith(player: s.audio.player.copyWith(shuffle: nextShuffle)),
        );
        _systemMessage = 'Shuffle ${nextShuffle ? 'on' : 'off'} (demo)';
        break;
      case 'media.cycle_loop':
        const order = ['None', 'Playlist', 'Track'];
        final cur = s.audio.player.loopStatus ?? 'None';
        final nxt = order[(order.indexOf(cur) + 1) % order.length];
        _systemState = s.copyWith(
          audio: s.audio.copyWith(player: s.audio.player.copyWith(loopStatus: nxt)),
        );
        _systemMessage = 'Loop mode: $nxt (demo)';
        break;
      case 'toggle.nightlight':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(nightlight: !s.toggles.nightlight),
        );
        _systemMessage = 'Toggled Nightlight (demo)';
        break;
      case 'toggle.idle':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(stayAwake: !s.toggles.stayAwake),
        );
        _systemMessage = 'Toggled Stay Awake (demo)';
        break;
      case 'toggle.bar':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(barHidden: !s.toggles.barHidden),
        );
        _systemMessage = 'Toggled Top Bar (demo)';
        break;
      case 'toggle.animations':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(animationsOff: !s.toggles.animationsOff),
        );
        _systemMessage = 'Toggled Animations (demo)';
        break;
      case 'toggle.screensaver':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(screensaverOff: !s.toggles.screensaverOff),
        );
        _systemMessage = 'Toggled Screensaver (demo)';
        break;
      case 'toggle.dnd':
        _systemState = s.copyWith(
          toggles: s.toggles.copyWith(dnd: !s.toggles.dnd),
        );
        _systemMessage = 'Toggled Do Not Disturb (demo)';
        break;
      case 'capture.screenrecord_toggle':
        _systemState = s.copyWith(
          capture: CaptureState(recording: !s.capture.recording),
        );
        _systemMessage = _systemState.capture.recording
            ? 'Started screen recording (demo)'
            : 'Stopped screen recording (demo)';
        break;
      case 'reminder.add':
        final mins = (params['minutes'] as num?)?.toInt() ?? 10;
        final msg = params['message']?.toString() ?? 'Reminder';
        final nextList = List<Map<String, dynamic>>.from(s.reminders.reminders)
          ..add({'message': msg, 'remaining': '${mins}m'});
        _systemState = s.copyWith(
          reminders: RemindersState(
            count: nextList.length,
            active: true,
            reminders: nextList,
          ),
        );
        _systemMessage = 'Set reminder for ${mins}m (demo)';
        break;
      case 'reminder.clear':
        _systemState = s.copyWith(reminders: const RemindersState());
        _systemMessage = 'Cleared reminders (demo)';
        break;
      case 'bluetooth.connect':
      case 'bluetooth.disconnect':
        final addr = params['address']?.toString() ?? '';
        final conn = action == 'bluetooth.connect';
        _systemState = s.copyWith(
          security: s.security.copyWith(
            bluetoothDevices: s.security.bluetoothDevices
                .map((d) => d.address == addr ? d.copyWith(connected: conn) : d)
                .toList(),
          ),
        );
        _systemMessage = '${conn ? 'Connected' : 'Disconnected'} Bluetooth device (demo)';
        break;
      case 'theme.set':
        final name = params['name']?.toString() ?? s.theme.current;
        _systemState = s.copyWith(theme: s.theme.copyWith(current: name));
        _desktopPalette = WizardPalette.byName(name);
        _syncActiveColors();
        _systemMessage = 'Demo theme set to $name';
        break;
      case 'hyprland.workspace':
        final wsId = (params['id'] as num?)?.toInt() ?? 1;
        _systemState = s.copyWith(
          hyprland: s.hyprland.copyWith(
            workspaces: s.hyprland.workspaces
                .map((w) => w.copyWith(active: w.id == wsId))
                .toList(),
          ),
        );
        _systemMessage = 'Switched to workspace $wsId (demo)';
        break;
      case 'security.sudo_disable':
        _systemState = s.copyWith(
          security: s.security.copyWith(passwordlessSudo: false),
        );
        _systemMessage = 'Passwordless sudo disabled (demo)';
        break;
      case 'security.sudo_prompt':
        _systemState = s.copyWith(
          security: s.security.copyWith(passwordlessSudo: true),
        );
        _systemMessage = 'Passwordless sudo enabled in demo mode';
        break;
      default:
        _systemMessage = 'Triggered $action (demo)';
    }
    notifyListeners();
    return true;
  }

  Future<void> browseDirectory([String? path, bool? showHidden]) async {
    if (showHidden != null) {
      _showHiddenFiles = showHidden;
    }
    if (_settings.demoMode) {
      _currentDirectory = DirectoryListing.demo(path);
      _filesError = null;
      notifyListeners();
      return;
    }
    _filesLoading = true;
    _filesError = null;
    notifyListeners();
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/files/list').replace(
        queryParameters: {
          if (path != null && path.isNotEmpty) 'path': path,
          if (_showHiddenFiles) 'hidden': '1',
        },
      );
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 6));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode == 200) {
        _currentDirectory = DirectoryListing.fromJson(decoded);
      } else {
        _filesError = decoded['error']?.toString() ?? 'Failed to open folder';
      }
    } catch (err) {
      _filesError = 'Failed to list files: $err';
    } finally {
      _filesLoading = false;
      notifyListeners();
    }
  }

  Future<FilePreview?> readFilePreview(String path) async {
    if (_settings.demoMode) {
      return FilePreview(
        path: path,
        name: path.split('/').last,
        size: 128,
        isBinary: false,
        truncated: false,
        content: '# Demo Scroll\n\nPreviewing $path in Demo Familiar Mode ✨\n',
      );
    }
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/files/read').replace(
        queryParameters: {'path': path},
      );
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        return FilePreview.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
      }
      _filesError = 'Cannot read file (${resp.statusCode})';
      notifyListeners();
      return null;
    } catch (err) {
      _filesError = 'Failed to read file: $err';
      notifyListeners();
      return null;
    }
  }

  Future<bool> createFolder(String parentPath, String name) async {
    if (_settings.demoMode) {
      _currentDirectory = DirectoryListing.demo(parentPath);
      notifyListeners();
      return true;
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/mkdir'),
            headers: _headers,
            body: jsonEncode({'parent': parentPath, 'name': name}),
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode < 400) {
        await browseDirectory(parentPath);
        return true;
      }
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      _filesError = decoded['error']?.toString() ?? 'Failed to create folder';
      notifyListeners();
      return false;
    } catch (err) {
      _filesError = 'Failed to create folder: $err';
      notifyListeners();
      return false;
    }
  }

  Future<bool> renameEntry(String targetPath, String newName) async {
    if (_settings.demoMode) return true;
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/rename'),
            headers: _headers,
            body: jsonEncode({'path': targetPath, 'new_name': newName}),
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode < 400) {
        await browseDirectory(_currentDirectory?.path);
        return true;
      }
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      _filesError = decoded['error']?.toString() ?? 'Rename failed';
      notifyListeners();
      return false;
    } catch (err) {
      _filesError = 'Rename failed: $err';
      notifyListeners();
      return false;
    }
  }

  Future<bool> openFileOnDesktop(String targetPath) async {
    if (_settings.demoMode) return true;
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/open'),
            headers: _headers,
            body: jsonEncode({'path': targetPath}),
          )
          .timeout(const Duration(seconds: 6));
      return resp.statusCode < 400;
    } catch (_) {
      return false;
    }
  }

  Future<bool> trashEntry(String targetPath) async {
    if (_settings.demoMode) return true;
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/trash'),
            headers: _headers,
            body: jsonEncode({'path': targetPath}),
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode < 400) {
        await browseDirectory(_currentDirectory?.path);
        return true;
      }
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      _filesError = decoded['error']?.toString() ?? 'Failed to trash item';
      notifyListeners();
      return false;
    } catch (err) {
      _filesError = 'Failed to trash item: $err';
      notifyListeners();
      return false;
    }
  }

  Future<void> refreshNotificationAccessStatus() async {
    _notificationAccessEnabled =
        await ContinuityService.instance.isNotificationListenerEnabled();
    notifyListeners();
  }

  Future<void> openNotificationAccessSettings() async {
    await ContinuityService.instance.openNotificationListenerSettings();
  }

  Future<void> refreshContinuityState() async {
    _notificationAccessEnabled =
        await ContinuityService.instance.isNotificationListenerEnabled();
    if (_settings.demoMode) {
      if (_desktopClipboardPreview.isEmpty) {
        _desktopClipboardPreview = 'https://wiki.archlinux.org/title/Hyprland';
      }
      if (_desktopClipboardHistory.isEmpty) {
        _desktopClipboardHistory = const [
          'https://wiki.archlinux.org/title/Hyprland',
          'systemctl --user status omalink-bridge',
          'omarchy-theme-set nord',
        ];
      }
      notifyListeners();
      return;
    }
    try {
      final resp = await http
          .get(Uri.parse('${_settings.httpBaseUrl}/api/continuity/state'), headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final clip = data['clipboard'] as Map<String, dynamic>?;
        if (clip != null) {
          _desktopClipboardPreview = clip['text']?.toString() ?? '';
        }
        final rawHist = data['clipboard_history'] as List<dynamic>?;
        if (rawHist != null) {
          _desktopClipboardHistory = rawHist.map((e) => e.toString()).toList();
        }
        final apps = data['apps'] as List<dynamic>?;
        if (apps != null && apps.isNotEmpty) {
          _continuityApps = apps.cast<Map<String, dynamic>>();
        }
        final notifs = data['recent_notifications'] as List<dynamic>?;
        if (notifs != null && notifs.isNotEmpty && _continuityActivity.isEmpty) {
          _continuityActivity.addAll(notifs.cast<Map<String, dynamic>>());
        }
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> stopRinging() async {
    _ringTimer?.cancel();
    _isRinging = false;
    notifyListeners();
    await ContinuityService.instance.stopRinging();
  }

  void _startBatteryHeartbeat() {
    _batteryTimer?.cancel();
    // Never run periodic battery polling in background or when screen is off —
    // OS power broadcasts + interactive foreground checks handle everything!
    if (_settings.demoMode ||
        !_isAppForeground ||
        !_powerState.screenInteractive ||
        _powerState.deviceIdle ||
        _powerState.powerSave) {
      return;
    }
    _batteryTimer = Timer.periodic(const Duration(minutes: 3), (_) {
      if (!_disposed &&
          !_settings.demoMode &&
          _isAppForeground &&
          _powerState.screenInteractive) {
        unawaited(_reportDeviceBattery());
      }
    });
  }

  Future<void> _reportDeviceBattery({bool force = false}) async {
    final status = await ContinuityService.instance.getDeviceStatus();
    if (status == null || status.battery < 0) return;
    final prox = _settings.proximityAutoLock;
    if (!force &&
        status.name == _lastReportedName &&
        status.battery == _lastReportedBattery &&
        status.charging == _lastReportedCharging &&
        status.networkType == _lastReportedNetworkType &&
        status.signalBars == _lastReportedSignalBars &&
        status.hotspotActive == _lastReportedHotspot &&
        prox == _lastReportedProximity) {
      return;
    }
    final ws = _ws;
    if (ws != null && _connectionState == BridgeConnectionState.connected) {
      try {
        ws.add(jsonEncode({
          'type': 'device.status',
          'name': status.name,
          'battery': status.battery,
          'charging': status.charging,
          'network_type': status.networkType,
          'signal_bars': status.signalBars,
          'hotspot_active': status.hotspotActive,
          'proximity_auto_lock': prox,
        }));
        _lastReportedName = status.name;
        _lastReportedBattery = status.battery;
        _lastReportedCharging = status.charging;
        _lastReportedNetworkType = status.networkType;
        _lastReportedSignalBars = status.signalBars;
        _lastReportedHotspot = status.hotspotActive;
        _lastReportedProximity = prox;
      } catch (_) {}
    }
  }

  /// Parse and stage an incoming pairing URI for explicit user confirmation.
  /// Never silently replaces the configured bridge destination or redirects notifications.
  bool queuePairingUri(String rawUri) {
    final parsed = Uri.tryParse(rawUri.trim());
    if (parsed == null || (parsed.scheme != 'omalink' && parsed.scheme != 'omarchy-wizard')) {
      return false;
    }
    final host = parsed.queryParameters['host']?.trim() ?? '';
    final port = int.tryParse(parsed.queryParameters['port'] ?? '') ?? 7842;
    final token = parsed.queryParameters['token']?.trim() ?? '';
    final tls = parsed.queryParameters['tls'] != '0';
    final fp = parsed.queryParameters['fp']?.trim().toLowerCase() ?? '';
    final ts = parsed.queryParameters['ts']?.trim() ?? '';
    if (host.isEmpty || port < 1 || port > 65535 || token.isEmpty) return false;

    _pendingPairing = PendingPairingRequest(
      host: host,
      port: port,
      token: token,
      useTls: tls,
      tlsFingerprint: fp,
      tailscaleHost: ts,
    );
    notifyListeners();
    return true;
  }

  void dismissPendingPairing([PendingPairingRequest? expected]) {
    if (_pendingPairing == null) return;
    _pendingPairing = null;
    notifyListeners();
  }

  Future<bool> confirmPendingPairing(PendingPairingRequest expected) async {
    final current = _pendingPairing;
    if (current == null) return false;
    if (!identical(current, expected) || !current.matches(expected)) {
      _pendingPairing = null;
      notifyListeners();
      return false;
    }
    _pendingPairing = null;
    final next = _settings.copyWith(
      host: expected.host,
      port: expected.port,
      token: expected.token,
      demoMode: false,
      useTls: expected.useTls,
      tlsFingerprint: expected.tlsFingerprint,
      tailscaleHost: expected.tailscaleHost.isNotEmpty
          ? expected.tailscaleHost
          : _settings.tailscaleHost,
    );
    _continuityBanner =
        '✨ Paired with ${expected.host}:${expected.port}${expected.useTls ? ' (TLS)' : ''}';
    await updateSettings(next);
    return true;
  }

  void queueIncomingShare({
    required String text,
    String subject = '',
    String packageName = '',
  }) {
    if (text.trim().isEmpty) return;
    _pendingShare = PendingShareRequest.text(
      text: text.trim(),
      subject: subject.trim(),
      packageName: packageName.trim(),
    );
    notifyListeners();
  }

  void queueIncomingFileShare(String filename, String dataBase64) {
    if (dataBase64.isEmpty) return;
    _pendingShare = PendingShareRequest.file(
      filename: filename.trim().isEmpty ? 'shared_file' : filename.trim(),
      dataBase64: dataBase64,
    );
    notifyListeners();
  }

  void dismissPendingShare([PendingShareRequest? expected]) {
    if (_pendingShare == null) return;
    _pendingShare = null;
    notifyListeners();
  }

  Future<bool> confirmPendingShare(PendingShareRequest expected) async {
    final current = _pendingShare;
    if (current == null) return false;
    if (!identical(current, expected) || !current.matches(expected)) {
      _pendingShare = null;
      notifyListeners();
      return false;
    }
    _pendingShare = null;
    notifyListeners();
    if (expected.isFile) {
      return uploadSharedFile(expected.filename, expected.dataBase64);
    }
    return handoffToOmarchy(
      text: expected.text,
      subject: expected.subject,
      packageName: expected.packageName,
    );
  }

  Future<List<DiscoveredBridge>> discoverLanBridges() async {
    return ContinuityService.instance.discoverBridges();
  }

  Future<bool> uploadSharedFile(String filename, String dataBase64, {String? destDir}) async {
    if (_settings.demoMode) {
      _continuityBanner = 'Uploaded $filename to ~/Downloads (demo)';
      _recordContinuityActivity('handoff', 'File Sent', filename);
      return true;
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/upload'),
            headers: _headers,
            body: jsonEncode({
              'filename': filename,
              'data_base64': dataBase64,
              if (destDir != null && destDir.isNotEmpty) 'dir': destDir,
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode < 400) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final saved = decoded['name']?.toString() ?? filename;
        _continuityBanner = '📥 Sent $saved to Omarchy!';
        _recordContinuityActivity('handoff', 'File Sent to PC', saved);
        return true;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to upload $filename.';
    notifyListeners();
    return false;
  }

  Future<String?> downloadFileToPhone(String remotePath, String filename) async {
    if (_settings.demoMode) {
      return 'Downloads/$filename (demo)';
    }
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/files/download')
          .replace(queryParameters: {'path': remotePath});
      final resp = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode == 200) {
        final saved = await ContinuityService.instance.saveToDownloads(
          filename,
          resp.bodyBytes,
        );
        return saved;
      }
    } catch (_) {}
    return null;
  }

  Future<Map<String, dynamic>?> captureScreenshot() async {
    if (_settings.demoMode) {
      _systemMessage = 'Captured demo screenshot';
      notifyListeners();
      return {'ok': true, 'name': 'demo-screenshot.png', 'path': '~/Pictures/Screenshots/demo-screenshot.png'};
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/system/action'),
            headers: _headers,
            body: jsonEncode({'action': 'capture.screenshot'}),
          )
          .timeout(const Duration(seconds: 10));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      _systemMessage = decoded['message']?.toString();
      if (decoded['state'] is Map<String, dynamic>) {
        _systemState = SystemState.fromJson(decoded['state'] as Map<String, dynamic>);
      }
      notifyListeners();
      return decoded;
    } catch (err) {
      _systemMessage = 'Screenshot failed: $err';
      notifyListeners();
      return null;
    }
  }

  Future<void> refreshAgentUsage({bool force = false}) async {
    if (_settings.demoMode) {
      _agentUsage = const [
        AgentUsageInfo(
          id: 'agy',
          name: 'Antigravity',
          tierLabel: 'Pro',
          todayPrompts: 14,
          todayTokens: 1240000,
          limits: [
            AgentQuotaLimit(title: 'Session', percent: 18.0),
            AgentQuotaLimit(title: 'Weekly', percent: 32.0),
          ],
        ),
        AgentUsageInfo(
          id: 'claude',
          name: 'Claude',
          tierLabel: 'Max',
          todayPrompts: 6,
          todayTokens: 480000,
          limits: [AgentQuotaLimit(title: 'Session', percent: 12.0)],
        ),
      ];
      notifyListeners();
      return;
    }
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/agents/usage')
          .replace(queryParameters: force ? {'force': '1'} : null);
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final raw = decoded['agents'] as List<dynamic>? ?? const [];
        _agentUsage = raw
            .whereType<Map<String, dynamic>>()
            .map(AgentUsageInfo.fromJson)
            .toList();
        notifyListeners();
        unawaited(_pushVitalsShadeIfEnabled());
      }
    } catch (_) {}
  }

  void _startVitalsTicker() {
    _vitalsTimer?.cancel();
    // Zero background HTTP polling: nobody can view the shade while screen is off,
    // and ACTION_SCREEN_ON / app resume refreshes it immediately on wake!
    if (_settings.demoMode ||
        !_isAppForeground ||
        !_powerState.screenInteractive ||
        _powerState.deviceIdle ||
        _powerState.powerSave) {
      return;
    }
    _vitalsTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (!_disposed &&
          !_settings.demoMode &&
          _settings.vitalsNotification &&
          _isAppForeground &&
          _powerState.screenInteractive) {
        unawaited(refreshVitalsShade());
      }
    });
  }

  Future<void> _pushVitalsShadeIfEnabled() async {
    if (!_settings.vitalsNotification) return;
    final runningCount = _tasks.where((t) => t.status == TaskStatus.running).length;
    await _notifications.showVitalsNotification(
      _systemState,
      _agentUsage,
      runningTasks: runningCount,
    );
  }

  Future<void> refreshVitalsShade({bool forceUsage = false}) async {
    if (!_settings.vitalsNotification) {
      await _notifications.cancelVitalsNotification();
      return;
    }
    _lastVitalsRefreshAt = DateTime.now();
    if (_settings.demoMode) {
      await refreshAgentUsage();
      await _pushVitalsShadeIfEnabled();
      return;
    }
    try {
      final resp = await http
          .get(Uri.parse('${_settings.httpBaseUrl}/api/system/state'), headers: _headers)
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        _systemState = SystemState.fromJson(decoded);
        if (_systemState.theme.palette != null) {
          _applyDesktopThemeJson(_systemState.theme.palette!);
        }
        final playing = _systemState.audio.player.title;
        final summary = playing.isNotEmpty
            ? '${_systemState.hostname} · ♪ $playing'
            : '${_systemState.hostname} · CPU ${_systemState.cpuPercent.round()}% · RAM ${_systemState.memory.percent.round()}%';
        unawaited(ContinuityService.instance.updateWidgetSummary(summary));
      }
    } catch (_) {}
    await refreshAgentUsage(force: forceUsage);
    await _pushVitalsShadeIfEnabled();
  }

  Future<void> updateVitalsNotification(bool enabled) async {
    _settings = _settings.copyWith(vitalsNotification: enabled);
    await _settingsStore.save(_settings);
    notifyListeners();
    if (enabled) {
      _startVitalsTicker();
      await refreshVitalsShade(forceUsage: true);
    } else {
      _vitalsTimer?.cancel();
      await _notifications.cancelVitalsNotification();
    }
  }

  Future<void> updateAutoSyncClipboard(bool enabled) async {
    _settings = _settings.copyWith(autoSyncClipboard: enabled);
    await _settingsStore.save(_settings);
    notifyListeners();
  }

  Future<bool> sendClipboardToOmarchy({String? explicitText, bool notify = true}) async {
    var text = explicitText ?? '';
    if (text.isEmpty) {
      try {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        text = data?.text ?? '';
      } catch (_) {}
    }
    if (text.trim().isEmpty) {
      _continuityBanner = 'Phone clipboard is empty.';
      notifyListeners();
      return false;
    }

    if (_settings.demoMode) {
      _desktopClipboardPreview = text;
      _continuityBanner = 'Synced clipboard to Omarchy (demo)';
      _recordContinuityActivity('clipboard', 'Clipboard Sent', text);
      return true;
    }

    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/continuity/clipboard'),
            headers: _headers,
            body: jsonEncode({'text': text, 'notify': notify}),
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode < 400) {
        _desktopClipboardPreview = text;
        _continuityBanner = 'Clipboard synced to Omarchy!';
        _recordContinuityActivity('clipboard', 'Clipboard Sent', text);
        return true;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to sync clipboard to Omarchy.';
    notifyListeners();
    return false;
  }

  Future<String?> pullClipboardFromOmarchy() async {
    if (_settings.demoMode) {
      final sample = _desktopClipboardPreview.isNotEmpty
          ? _desktopClipboardPreview
          : 'https://wiki.archlinux.org/title/Hyprland';
      try {
        await Clipboard.setData(ClipboardData(text: sample));
      } catch (_) {}
      _continuityBanner = 'Copied Omarchy clipboard to phone (demo)';
      _recordContinuityActivity('clipboard', 'Clipboard Pulled', sample);
      return sample;
    }

    try {
      final resp = await http
          .get(Uri.parse('${_settings.httpBaseUrl}/api/continuity/clipboard'), headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final data = jsonDecode(resp.body) as Map<String, dynamic>;
        final text = data['text']?.toString() ?? '';
        _desktopClipboardPreview = text;
        if (text.isNotEmpty) {
          await Clipboard.setData(ClipboardData(text: text));
          _continuityBanner = 'Pulled Omarchy clipboard to phone!';
          _recordContinuityActivity('clipboard', 'Clipboard Pulled', text);
        } else {
          _continuityBanner = 'Omarchy clipboard is empty.';
          notifyListeners();
        }
        return text;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to pull desktop clipboard.';
    notifyListeners();
    return null;
  }

  Future<bool> handoffToOmarchy({
    String url = '',
    String text = '',
    String subject = '',
    String app = '',
    String packageName = '',
  }) async {
    if (_settings.demoMode) {
      final target = url.isNotEmpty ? url : (app.isNotEmpty ? app : text);
      _continuityBanner = '✨ Continued on Omarchy (demo): $target';
      _recordContinuityActivity('handoff', 'Continue on Omarchy', target);
      return true;
    }

    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/continuity/handoff'),
            headers: _headers,
            body: jsonEncode({
              'url': url,
              'text': text,
              'subject': subject,
              'app': app,
              'package_name': packageName,
            }),
          )
          .timeout(const Duration(seconds: 6));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode < 400 && decoded['ok'] == true) {
        _continuityBanner = decoded['message']?.toString() ?? 'Continued on Omarchy!';
        _recordContinuityActivity(
          'handoff',
          'Continue on Omarchy',
          _continuityBanner!,
        );
        return true;
      }
      _continuityBanner = decoded['error']?.toString() ?? decoded['message']?.toString() ?? 'Handoff failed.';
      notifyListeners();
      return false;
    } catch (err) {
      _continuityBanner = 'Handoff error: $err';
      notifyListeners();
      return false;
    }
  }

  Future<bool> relayNotificationToOmarchy({
    required String title,
    String body = '',
    String appName = 'Phone',
    String category = 'notification',
    String caller = '',
  }) async {
    if (_settings.demoMode) {
      _continuityBanner = 'Sent $category alert to Omarchy (demo)';
      _recordContinuityActivity(category, title, body);
      return true;
    }

    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/continuity/notify'),
            headers: _headers,
            body: jsonEncode({
              'title': title,
              'body': body,
              'app_name': appName,
              'category': category,
              'caller': caller,
            }),
          )
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode < 400) {
        _continuityBanner = 'Delivered $category alert to Omarchy!';
        _recordContinuityActivity(category, title, body);
        return true;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to deliver alert to Omarchy.';
    notifyListeners();
    return false;
  }

  void _recordContinuityActivity(String category, String title, String body) {
    _continuityActivity.insert(0, {
      'category': category,
      'title': title,
      'body': body,
      'ts': DateTime.now().toIso8601String(),
    });
    if (_continuityActivity.length > 25) {
      _continuityActivity.removeLast();
    }
    notifyListeners();
  }

  void _runDemoSpell(String prompt, {String? conversationId}) {
    _demoTimer?.cancel();
    final id = 'demo-${DateTime.now().millisecondsSinceEpoch}';
    final start = DateTime.now();
    final task = AgentTask(
      id: id,
      prompt: prompt,
      agent: _selectedAgent,
      mode: _selectedMode,
      effort: _selectedEffort,
      cwd: _selectedWorkspace,
      status: TaskStatus.running,
      createdAt: start,
      conversationId: conversationId ?? 'conv-$id',
      events: [
        TaskEvent(
          ts: start,
          stream: 'system',
          kind: 'system',
          text: 'Demo spell started with $_selectedAgent ($_selectedMode/$_selectedEffort)',
        ),
      ],
    );
    _upsertTask(task);
    _selectedTaskId = id;
    _setMood(WizardMood.casting, quip: 'Weaving "$prompt"...');

    final steps = [
      (
        const Duration(milliseconds: 650),
        TaskEvent(
          ts: DateTime.now(),
          stream: 'stdout',
          kind: 'tool',
          text: 'Inspecting workspace $_selectedWorkspace...',
        ),
      ),
      (
        const Duration(milliseconds: 1400),
        TaskEvent(
          ts: DateTime.now(),
          stream: 'stdout',
          kind: 'assistant',
          text: 'Analyzing Omarchy agent state and running checks...',
        ),
      ),
      (
        const Duration(milliseconds: 2300),
        TaskEvent(
          ts: DateTime.now(),
          stream: 'stdout',
          kind: 'result',
          text: '✨ Spell complete! "$prompt" finished with 0 warnings.',
        ),
      ),
    ];

    var stepIndex = 0;
    void scheduleNext() {
      if (_disposed || stepIndex >= steps.length) return;
      final (delay, ev) = steps[stepIndex];
      _demoTimer = Timer(
        stepIndex == 0 ? delay : const Duration(milliseconds: 850),
        () {
          if (_disposed) return;
          final currentIdx = _tasks.indexWhere((t) => t.id == id);
          if (currentIdx == -1 ||
              _tasks[currentIdx].status == TaskStatus.cancelled) {
            return;
          }
          _appendTaskEvent(id, ev);
          stepIndex++;
          if (stepIndex >= steps.length) {
            final finishedAt = DateTime.now();
            final elapsed =
                finishedAt.difference(start).inMilliseconds / 1000.0;
            final completed = _tasks[currentIdx].copyWith(
              status: TaskStatus.completed,
              finishedAt: finishedAt,
              durationSeconds: double.parse(elapsed.toStringAsFixed(2)),
              exitCode: 0,
              summary: ev.text,
            );
            _upsertTask(completed);
            _onTaskTerminal(completed, success: true);
          } else {
            scheduleNext();
          }
        },
      );
    }

    scheduleNext();
  }

  void _upsertSession(AgentSession session) {
    final idx = _sessions.indexWhere((s) => s.id == session.id);
    if (idx >= 0) {
      _sessions = List<AgentSession>.from(_sessions)..[idx] = session;
    } else {
      _sessions = [session, ..._sessions];
    }
    notifyListeners();
  }

  Future<void> refreshSessions({int limit = 20}) async {
    if (_settings.demoMode) {
      if (_sessions.isEmpty) {
        _sessions = AgentSession.demoList();
        notifyListeners();
      }
      return;
    }
    _sessionsLoading = true;
    notifyListeners();
    try {
      final resp = await http
          .get(
            Uri.parse('${_settings.httpBaseUrl}/api/sessions?limit=$limit'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final raw = decoded['sessions'] as List<dynamic>? ?? const [];
        _sessions = raw
            .whereType<Map<dynamic, dynamic>>()
            .map((m) => AgentSession.fromJson(Map<String, dynamic>.from(m)))
            .toList();
      }
    } catch (_) {
      // Keep cached sessions on transient error
    } finally {
      _sessionsLoading = false;
      notifyListeners();
    }
  }

  Future<List<SessionTranscriptMessage>> fetchSessionTranscript(
    AgentSession session, {
    int limit = 45,
  }) async {
    if (_settings.demoMode) {
      return List<SessionTranscriptMessage>.from(
        _demoTranscripts[session.id] ??
            SessionTranscriptMessage.demoTranscript(session.id),
      );
    }
    try {
      final resp = await http
          .get(
            Uri.parse(
              '${_settings.httpBaseUrl}/api/sessions/${Uri.encodeComponent(session.agent)}/${Uri.encodeComponent(session.id)}/transcript?limit=$limit',
            ),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final raw = decoded['messages'] as List<dynamic>? ?? const [];
        return raw
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (m) => SessionTranscriptMessage.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<String?> sendSessionReply({
    required AgentSession session,
    required String message,
    bool viaLiveTerminal = false,
  }) async {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return 'Enter a reply first.';

    if (_settings.demoMode) {
      final list = List<SessionTranscriptMessage>.from(
        _demoTranscripts[session.id] ??
            SessionTranscriptMessage.demoTranscript(session.id),
      );
      list.add(
        SessionTranscriptMessage(
          step: list.length + 1,
          role: 'user',
          text: trimmed,
        ),
      );
      list.add(
        SessionTranscriptMessage(
          step: list.length + 2,
          role: 'assistant',
          text: viaLiveTerminal
              ? 'Received in live terminal! Continuing "${session.title}" now...'
              : 'Resumed session via ${session.agent} CLI! Working on: "$trimmed"',
        ),
      );
      _demoTranscripts[session.id] = list;
      _upsertSession(
        session.copyWith(
          state: 'running',
          lastActivity: 'Continuing: $trimmed',
          pendingQuestions: const [],
          stepCount: session.stepCount + 2,
        ),
      );
      return null;
    }

    try {
      final resp = await http
          .post(
            Uri.parse(
              '${_settings.httpBaseUrl}/api/sessions/${Uri.encodeComponent(session.agent)}/${Uri.encodeComponent(session.id)}/send',
            ),
            headers: _headers,
            body: jsonEncode({
              'message': trimmed,
              'mode': viaLiveTerminal ? 'terminal' : 'resume',
              'window_address': session.windowAddress,
              'workspace': session.workspace,
              'agent_mode': _selectedMode,
              'effort': _selectedEffort,
            }),
          )
          .timeout(const Duration(seconds: 10));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        if (decoded['task'] is Map<String, dynamic>) {
          final task = AgentTask.fromJson(decoded['task'] as Map<String, dynamic>);
          _watchedTaskIds.add(task.id);
          _upsertTask(task);
          _selectedTaskId = task.id;
        }
        unawaited(refreshSessions());
        return null;
      }
      return decoded['error']?.toString() ?? 'Failed to send reply (${resp.statusCode})';
    } catch (e) {
      return 'Failed to reach bridge: $e';
    }
  }

  Future<String?> closeSession(AgentSession session) async {
    if (_settings.demoMode) {
      _sessions = _sessions.where((s) => s.id != session.id).toList();
      _demoTranscripts.remove(session.id);
      notifyListeners();
      return null;
    }

    try {
      final resp = await http
          .post(
            Uri.parse(
              '${_settings.httpBaseUrl}/api/sessions/${Uri.encodeComponent(session.agent)}/${Uri.encodeComponent(session.id)}/close',
            ),
            headers: _headers,
            body: jsonEncode({'step_count': session.stepCount}),
          )
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode >= 200 && resp.statusCode < 300 && decoded['ok'] == true) {
        _sessions = _sessions.where((s) => s.id != session.id).toList();
        notifyListeners();
        unawaited(refreshSessions());
        return null;
      }
      return decoded['error']?.toString() ?? 'Failed to close session (${resp.statusCode})';
    } catch (e) {
      return 'Failed to reach bridge: $e';
    }
  }

  bool _usingTailscaleFailover = false;
  bool get usingTailscaleFailover => _usingTailscaleFailover;

  Map<String, dynamic>? _incomingFileOffer;
  Map<String, dynamic>? get incomingFileOffer => _incomingFileOffer;

  WebSocket? _audioWs;
  StreamSubscription<dynamic>? _audioWsSub;
  bool _audioStreaming = false;
  bool get audioStreaming => _audioStreaming;

  void dismissIncomingFileOffer() {
    _incomingFileOffer = null;
    notifyListeners();
  }

  Future<String?> acceptIncomingFileOffer([Map<String, dynamic>? expected]) async {
    final offer = _incomingFileOffer;
    if (offer == null) return null;
    if (expected != null &&
        (!identical(offer, expected) ||
            offer['path'] != expected['path'] ||
            offer['name'] != expected['name'] ||
            offer['size'] != expected['size'])) {
      _incomingFileOffer = null;
      notifyListeners();
      return null;
    }
    final path = offer['path']?.toString() ?? '';
    final name = offer['name']?.toString() ?? 'file.bin';
    _incomingFileOffer = null;
    notifyListeners();
    if (path.isEmpty) return null;
    return downloadFileToPhone(path, name);
  }

  Future<bool> toggleDesktopAudioStream() async {
    if (_audioStreaming) {
      await stopDesktopAudioStream();
      return false;
    }
    if (_settings.demoMode) {
      _audioStreaming = true;
      notifyListeners();
      return true;
    }
    try {
      final started = await ContinuityService.instance.startDesktopAudio(
        sampleRate: 48000,
        channels: 2,
      );
      if (!started) return false;
      final ws = await WebSocket.connect(
        _settings.audioWsUrl,
        headers: {'Authorization': 'Bearer ${_settings.token}'},
      ).timeout(const Duration(seconds: 6));
      _audioWs = ws;
      _audioStreaming = true;
      notifyListeners();
      _audioWsSub = ws.listen(
        (dynamic frame) {
          if (frame is List<int>) {
            unawaited(
              ContinuityService.instance.writeDesktopAudio(Uint8List.fromList(frame)),
            );
          }
        },
        onDone: () => unawaited(stopDesktopAudioStream()),
        onError: (_) => unawaited(stopDesktopAudioStream()),
        cancelOnError: true,
      );
      return true;
    } catch (_) {
      await stopDesktopAudioStream();
      return false;
    }
  }

  Future<void> stopDesktopAudioStream() async {
    await _audioWsSub?.cancel();
    _audioWsSub = null;
    try {
      _audioWs?.add(jsonEncode({'type': 'stop'}));
      await _audioWs?.close();
    } catch (_) {}
    _audioWs = null;
    await ContinuityService.instance.stopDesktopAudio();
    if (_audioStreaming) {
      _audioStreaming = false;
      notifyListeners();
    }
  }

  Future<void> _handleSecurityChallenge(String nonce, String title, String subtitle) async {
    final approved = await ContinuityService.instance.authenticateBiometric(
      title: title,
      subtitle: subtitle,
    );
    try {
      await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/security/challenge/${Uri.encodeComponent(nonce)}/respond'),
            headers: _headers,
            body: jsonEncode({'approved': approved}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<String?> pullClipboardImageFromOmarchy() async {
    if (_settings.demoMode) {
      _continuityBanner = 'Pulled PNG clipboard image (demo)';
      notifyListeners();
      return 'Downloads/omalink-clip-demo.png';
    }
    try {
      final resp = await http
          .get(
            Uri.parse('${_settings.httpBaseUrl}/api/continuity/clipboard/image'),
            headers: _headers,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final b64 = decoded['data_base64']?.toString() ?? '';
        if (b64.isEmpty) {
          _continuityBanner = 'No PNG image currently on Omarchy clipboard.';
          notifyListeners();
          return null;
        }
        final bytes = base64Decode(b64);
        final ts = DateTime.now().millisecondsSinceEpoch;
        final saved = await ContinuityService.instance.saveToDownloads(
          'omalink-clip-$ts.png',
          bytes,
        );
        _continuityBanner = saved != null
            ? 'Saved desktop clipboard image to $saved'
            : 'Failed to save clipboard image';
        notifyListeners();
        return saved;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to pull image clipboard from Omarchy.';
    notifyListeners();
    return null;
  }

  Future<String?> snapPhotoToWorkspace() async {
    final b64 = await ContinuityService.instance.capturePhotoBase64();
    if (b64 == null || b64.isEmpty) return null;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final filename = 'omalink-snap-$ts.jpg';
    final targetDir = _selectedWorkspace.isNotEmpty
        ? _selectedWorkspace
        : (_hostStatus.workspaces.isNotEmpty ? _hostStatus.workspaces.first : '~/Downloads');
    if (_settings.demoMode) {
      return '$targetDir/$filename';
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/files/upload'),
            headers: _headers,
            body: jsonEncode({
              'dir': targetDir,
              'filename': filename,
              'data_base64': b64,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final entry = decoded['entry'] as Map<String, dynamic>?;
        return entry?['path']?.toString() ?? '$targetDir/$filename';
      }
    } catch (_) {}
    return null;
  }

  Future<bool> authenticateAndUnlockDesktop() async {
    if (_settings.demoMode) {
      final authed = await ContinuityService.instance.authenticateBiometric(
        title: 'Unlock Omarchy Desktop',
        subtitle: 'Authenticate to unlock ${_systemState.hostname}',
      );
      if (!authed) return false;
      return sendControlAction('system.unlock');
    }
    try {
      final chalResp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/security/challenge'),
            headers: _headers,
            body: jsonEncode({
              'title': 'Unlock Omarchy Desktop',
              'subtitle': 'Authenticate to unlock ${_systemState.hostname}',
              'ttl': 30,
            }),
          )
          .timeout(const Duration(seconds: 5));
      if (chalResp.statusCode < 200 || chalResp.statusCode >= 300) {
        return false;
      }
      final chalJson = jsonDecode(chalResp.body) as Map<String, dynamic>;
      final nonce = chalJson['nonce']?.toString() ?? '';
      if (nonce.isEmpty) return false;

      final authed = await ContinuityService.instance.authenticateBiometric(
        title: 'Unlock Omarchy Desktop',
        subtitle: 'Authenticate to unlock ${_systemState.hostname}',
      );
      await http
          .post(
            Uri.parse(
              '${_settings.httpBaseUrl}/api/security/challenge/${Uri.encodeComponent(nonce)}/respond',
            ),
            headers: _headers,
            body: jsonEncode({'approved': authed}),
          )
          .timeout(const Duration(seconds: 5));
      if (!authed) return false;
      return await sendControlAction(
        'system.unlock',
        params: {'challenge_nonce': nonce},
      );
    } catch (_) {
      return false;
    }
  }

  Future<WorkspaceDiff?> fetchWorkspaceDiff(String workspace) async {
    if (workspace.trim().isEmpty) return null;
    if (_settings.demoMode) {
      return const WorkspaceDiff(
        workspace: '~/Projects/omalink',
        branch: 'feat/arcane-deck',
        files: [
          GitDiffFile(path: 'bridge/omarchy_audio.py', status: 'A', added: 68, removed: 0),
          GitDiffFile(path: 'omarchy-plugin/Panel.qml', status: 'M', added: 24, removed: 4),
        ],
        diff: '@@ -1,4 +1,6 @@\n+Stream desktop PipeWire audio to phone headphones\n+Auto-pause media on incoming call\n',
      );
    }
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/sessions/diff')
          .replace(queryParameters: {'workspace': workspace});
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 6));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        if (decoded['ok'] == true) {
          return WorkspaceDiff.fromJson(decoded);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<String?> runGitAction(
    String workspace,
    String action, {
    String relPath = '',
    String message = '',
  }) async {
    if (_settings.demoMode) return null;
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/sessions/git-action'),
            headers: _headers,
            body: jsonEncode({
              'workspace': workspace,
              'action': action,
              if (relPath.isNotEmpty) 'path': relPath,
              if (message.isNotEmpty) 'message': message,
            }),
          )
          .timeout(const Duration(seconds: 10));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode >= 200 && resp.statusCode < 300 && decoded['ok'] == true) {
        return null;
      }
      return decoded['error']?.toString() ?? decoded['message']?.toString() ?? 'Git action failed';
    } catch (e) {
      return 'Failed to reach bridge: $e';
    }
  }

  Future<List<DevPortInfo>> fetchDevPorts() async {
    if (_settings.demoMode) {
      return const [
        DevPortInfo(port: 5173, address: '0.0.0.0', process: 'vite', lanExposed: true),
        DevPortInfo(port: 3000, address: '127.0.0.1', process: 'node', lanExposed: false),
      ];
    }
    try {
      final resp = await http
          .get(Uri.parse('${_settings.httpBaseUrl}/api/system/ports'), headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final raw = decoded['ports'] as List<dynamic>? ?? const [];
        return raw
            .whereType<Map<String, dynamic>>()
            .map(DevPortInfo.fromJson)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<List<Map<String, dynamic>>> searchWorkspaceFiles(String query, {String? root}) async {
    if (_settings.demoMode) {
      return const [
        {'name': 'Panel.qml', 'rel_path': 'omarchy-plugin/Panel.qml'},
        {'name': 'status.py', 'rel_path': 'omarchy-plugin/status.py'},
      ];
    }
    try {
      final uri = Uri.parse('${_settings.httpBaseUrl}/api/files/search').replace(
        queryParameters: {
          'q': query,
          if (root != null && root.isNotEmpty) 'root': root,
          'limit': '15',
        },
      );
      final resp = await http.get(uri, headers: _headers).timeout(const Duration(seconds: 4));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final raw = decoded['matches'] as List<dynamic>? ?? const [];
        return raw.whereType<Map<String, dynamic>>().toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<void> saveCurrentHostProfile(String label) async {
    final cleanName = label.trim().isNotEmpty ? label.trim() : _systemState.hostname;
    final profile = HostProfile(
      name: cleanName,
      host: _settings.host,
      port: _settings.port,
      token: _settings.token,
      useTls: _settings.useTls,
      tlsFingerprint: _settings.tlsFingerprint,
      tailscaleHost: _settings.tailscaleHost,
    );
    final updated = List<HostProfile>.from(_settings.savedHosts)
      ..removeWhere((h) => h.host == profile.host && h.port == profile.port)
      ..insert(0, profile);
    _settings = _settings.copyWith(savedHosts: updated.take(8).toList());
    await _settingsStore.save(_settings);
    notifyListeners();
  }

  Future<void> switchToHostProfile(HostProfile profile) async {
    final next = _settings.copyWith(
      host: profile.host,
      port: profile.port,
      token: profile.token,
      useTls: profile.useTls,
      tlsFingerprint: profile.tlsFingerprint,
      tailscaleHost: profile.tailscaleHost,
      demoMode: false,
    );
    await updateSettings(next);
  }

  Future<void> removeHostProfile(HostProfile profile) async {
    final updated = _settings.savedHosts
        .where((h) => !(h.host == profile.host && h.port == profile.port))
        .toList();
    _settings = _settings.copyWith(savedHosts: updated);
    await _settingsStore.save(_settings);
    notifyListeners();
  }

  void dismissPendingPhoneHandoff([PendingPhoneHandoffRequest? expected]) {
    if (_pendingPhoneHandoff == null) return;
    _pendingPhoneHandoff = null;
    notifyListeners();
  }

  Future<bool> confirmPendingPhoneHandoff(PendingPhoneHandoffRequest expected) async {
    final current = _pendingPhoneHandoff;
    if (current == null) return false;
    if (!identical(current, expected) || !current.matches(expected)) {
      _pendingPhoneHandoff = null;
      notifyListeners();
      return false;
    }
    _pendingPhoneHandoff = null;
    notifyListeners();
    final opened = await ContinuityService.instance.openExternalUri(expected.url);
    if (opened) {
      _continuityBanner = 'Opened link from Omarchy desktop';
      notifyListeners();
    }
    return opened;
  }

  void dismissPendingMirror([PendingMirrorRequest? expected]) {
    if (_pendingMirror == null) return;
    _pendingMirror = null;
    notifyListeners();
  }

  Future<bool> confirmPendingMirror(PendingMirrorRequest expected) async {
    final current = _pendingMirror;
    if (current == null) return false;
    if (!identical(current, expected) || !current.matches(expected)) {
      _pendingMirror = null;
      notifyListeners();
      return false;
    }
    _pendingMirror = null;
    notifyListeners();
    final ok = await startPhoneMirrorStream();
    if (ok) {
      _continuityBanner = 'Streaming Phone Mirror to Omarchy desktop';
      _recordContinuityActivity('handoff', 'Phone Mirroring', 'Approved screen mirror stream');
    }
    return ok;
  }

  Future<void> updateProximityAutoLock(bool enabled) async {
    _settings = _settings.copyWith(proximityAutoLock: enabled);
    if (!enabled) {
      _wasDisconnectedWhileProximityArmed = false;
    }
    await _settingsStore.save(_settings);
    notifyListeners();
    unawaited(_reportDeviceBattery(force: true));
  }

  bool _sidecarEnabled = false;
  bool get sidecarEnabled => _sidecarEnabled;

  Future<bool> toggleSidecarDisplay({int width = 1280, int height = 800}) async {
    final targetEnable = !_sidecarEnabled;
    if (_settings.demoMode) {
      _sidecarEnabled = targetEnable;
      _systemMessage = targetEnable
          ? 'Enabled Sidecar virtual monitor OMALINK-SIDECAR (demo)'
          : 'Disabled Sidecar virtual monitor (demo)';
      notifyListeners();
      return _sidecarEnabled;
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/desktop/sidecar'),
            headers: _headers,
            body: jsonEncode({
              'enabled': targetEnable,
              'width': width,
              'height': height,
            }),
          )
          .timeout(const Duration(seconds: 8));
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      if (resp.statusCode < 400 && decoded['ok'] == true) {
        _sidecarEnabled = decoded['enabled'] == true;
        _systemMessage = decoded['message']?.toString();
        notifyListeners();
        return _sidecarEnabled;
      }
      _systemMessage = decoded['error']?.toString() ?? 'Sidecar toggle failed';
      notifyListeners();
    } catch (e) {
      _systemMessage = 'Sidecar error: $e';
      notifyListeners();
    }
    return _sidecarEnabled;
  }

  WebSocket? _airplayWs;
  bool _airplayStreaming = false;
  bool get airplayStreaming => _airplayStreaming;

  Future<bool> toggleAirPlayToDesktop() async {
    if (_airplayStreaming) {
      await stopAirPlayToDesktop();
      return false;
    }
    if (_settings.demoMode) {
      _airplayStreaming = true;
      _continuityBanner = 'Casting phone audio to Omarchy PipeWire speakers (demo)';
      notifyListeners();
      return true;
    }
    try {
      final ws = await WebSocket.connect(
        _settings.audioInWsUrl,
        headers: {'Authorization': 'Bearer ${_settings.token}'},
      ).timeout(const Duration(seconds: 6));
      final started = await ContinuityService.instance.startMicAudioCapture((pcm) {
        if (_airplayWs != null && _airplayWs!.readyState == WebSocket.open) {
          try {
            _airplayWs!.add(pcm);
          } catch (_) {}
        }
      });
      if (!started) {
        await ws.close();
        _continuityBanner = 'Grant Microphone permission to cast audio to PC';
        notifyListeners();
        return false;
      }
      _airplayWs = ws;
      _airplayStreaming = true;
      _continuityBanner = 'Casting 48 kHz audio to Omarchy PipeWire speakers';
      ws.done.then((_) => unawaited(stopAirPlayToDesktop()));
      notifyListeners();
      return true;
    } catch (_) {
      await stopAirPlayToDesktop();
      _continuityBanner = 'Could not connect AirPlay audio stream';
      notifyListeners();
      return false;
    }
  }

  Future<void> stopAirPlayToDesktop() async {
    await ContinuityService.instance.stopMicAudioCapture();
    try {
      _airplayWs?.add(jsonEncode({'type': 'stop'}));
      await _airplayWs?.close();
    } catch (_) {}
    _airplayWs = null;
    if (_airplayStreaming) {
      _airplayStreaming = false;
      notifyListeners();
    }
  }

  WebSocket? _cameraWs;
  bool _cameraStreaming = false;
  bool get cameraStreaming => _cameraStreaming;
  String _cameraLens = 'back';
  String get cameraLens => _cameraLens;

  Future<bool> toggleContinuityCamera({String? lens}) async {
    if (lens != null && lens.isNotEmpty) {
      _cameraLens = lens;
    }
    if (_cameraStreaming) {
      await stopContinuityCameraStream();
      return false;
    }
    if (_settings.demoMode) {
      _cameraStreaming = true;
      _continuityBanner = 'Streaming Continuity Camera (${_cameraLens.toUpperCase()}) to Omarchy (demo)';
      notifyListeners();
      return true;
    }
    try {
      final ws = await WebSocket.connect(
        _settings.cameraWsUrl,
        headers: {'Authorization': 'Bearer ${_settings.token}'},
      ).timeout(const Duration(seconds: 6));
      final started = await ContinuityService.instance.startContinuityCamera(
        (jpeg) {
          if (_cameraWs != null && _cameraWs!.readyState == WebSocket.open) {
            try {
              _cameraWs!.add(jpeg);
            } catch (_) {}
          }
        },
        lens: _cameraLens,
      );
      if (!started) {
        await ws.close();
        _continuityBanner = 'Grant Camera permission to start Continuity Camera';
        notifyListeners();
        return false;
      }
      _cameraWs = ws;
      _cameraStreaming = true;
      _continuityBanner = 'Continuity Camera (${_cameraLens.toUpperCase()}) live on Omarchy!';
      ws.done.then((_) => unawaited(stopContinuityCameraStream()));
      notifyListeners();
      return true;
    } catch (_) {
      await stopContinuityCameraStream();
      _continuityBanner = 'Could not start Continuity Camera stream';
      notifyListeners();
      return false;
    }
  }

  Future<void> stopContinuityCameraStream() async {
    await ContinuityService.instance.stopContinuityCamera();
    try {
      await _cameraWs?.close();
    } catch (_) {}
    _cameraWs = null;
    if (_cameraStreaming) {
      _cameraStreaming = false;
      notifyListeners();
    }
  }

  WebSocket? _phoneMirrorWs;
  Timer? _phoneMirrorTimer;
  bool _phoneMirrorStreaming = false;
  bool get phoneMirrorStreaming => _phoneMirrorStreaming;
  bool _fullScreenProjectionActive = false;
  bool _mirrorCaptureInFlight = false;

  Future<bool> togglePhoneMirrorStream() async {
    if (_phoneMirrorStreaming) {
      await stopPhoneMirrorStream();
      return false;
    }
    return startPhoneMirrorStream();
  }

  Future<bool> startPhoneMirrorStream() async {
    if (_phoneMirrorStreaming) return true;
    if (_settings.demoMode) {
      _phoneMirrorStreaming = true;
      _continuityBanner = 'Mirroring phone screen to Omarchy desktop (demo)';
      notifyListeners();
      return true;
    }
    try {
      final ws = await WebSocket.connect(
        _settings.phoneMirrorWsUrl,
        headers: {'Authorization': 'Bearer ${_settings.token}'},
      ).timeout(const Duration(seconds: 6));
      _phoneMirrorWs = ws;
      _phoneMirrorStreaming = true;
      ws.done.then((_) => unawaited(stopPhoneMirrorStream()));
      notifyListeners();

      // Prefer true full-OS Android MediaProjection so Home screen & all apps mirror cleanly!
      final projected = await ContinuityService.instance.startScreenProjection(
        (jpeg) {
          if (_phoneMirrorWs != null && _phoneMirrorWs!.readyState == WebSocket.open) {
            try {
              _phoneMirrorWs!.add(jpeg);
            } catch (_) {}
          }
        },
        onStopped: () => unawaited(stopPhoneMirrorStream()),
      );
      if (projected) {
        _fullScreenProjectionActive = true;
        _continuityBanner = 'Full-screen Phone Mirror live on Omarchy!';
        notifyListeners();
        return true;
      }

      // Fallback: mirror OmaLink's FlutterSurfaceView directly if MediaProjection was declined
      _fullScreenProjectionActive = false;
      _phoneMirrorTimer?.cancel();
      _phoneMirrorTimer = Timer.periodic(const Duration(milliseconds: 240), (_) async {
        if (_mirrorCaptureInFlight ||
            !_phoneMirrorStreaming ||
            _phoneMirrorWs == null ||
            _phoneMirrorWs!.readyState != WebSocket.open) {
          return;
        }
        _mirrorCaptureInFlight = true;
        try {
          final jpeg = await ContinuityService.instance.captureWindowJpeg();
          if (jpeg != null &&
              jpeg.isNotEmpty &&
              _phoneMirrorWs != null &&
              _phoneMirrorWs!.readyState == WebSocket.open) {
            _phoneMirrorWs!.add(jpeg);
          }
        } catch (_) {
        } finally {
          _mirrorCaptureInFlight = false;
        }
      });
      notifyListeners();
      return true;
    } catch (_) {
      await stopPhoneMirrorStream();
      return false;
    }
  }

  Future<void> stopPhoneMirrorStream() async {
    _phoneMirrorTimer?.cancel();
    _phoneMirrorTimer = null;
    _fullScreenProjectionActive = false;
    await ContinuityService.instance.stopScreenProjection();
    try {
      await _phoneMirrorWs?.close();
    } catch (_) {}
    _phoneMirrorWs = null;
    if (_phoneMirrorStreaming) {
      _phoneMirrorStreaming = false;
      notifyListeners();
    }
  }

  Future<bool> pushPngBytesToOmarchyClipboard(
    Uint8List pngBytes, {
    String label = 'Sketch',
  }) async {
    if (pngBytes.isEmpty) return false;
    if (_settings.demoMode) {
      _continuityBanner = 'Copied $label PNG (${(pngBytes.length / 1024).ceil()} KB) to Omarchy clipboard (demo)';
      _recordContinuityActivity('clipboard', '$label Sent to PC', 'Ready to Ctrl+V on Omarchy');
      return true;
    }
    try {
      final resp = await http
          .post(
            Uri.parse('${_settings.httpBaseUrl}/api/continuity/clipboard/image'),
            headers: _headers,
            body: jsonEncode({
              'data_base64': base64Encode(pngBytes),
              'notify': true,
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        _continuityBanner = 'Copied $label PNG to Omarchy clipboard (press Ctrl+V on PC)!';
        _recordContinuityActivity('clipboard', '$label Sent to PC', 'Copied PNG image to Wayland clipboard');
        return true;
      }
    } catch (_) {}
    _continuityBanner = 'Failed to copy $label PNG to Omarchy clipboard.';
    notifyListeners();
    return false;
  }

  Future<bool> scanDocumentToOmarchyClipboard() async {
    if (_settings.demoMode) {
      _continuityBanner = 'Scanned document PNG to Omarchy clipboard (demo)';
      _recordContinuityActivity('clipboard', 'Document Scanned', 'Copied PNG scan to Omarchy');
      return true;
    }
    final b64 = await ContinuityService.instance.captureDocumentPngBase64();
    if (b64 == null || b64.isEmpty) return false;
    try {
      final bytes = base64Decode(b64);
      return await pushPngBytesToOmarchyClipboard(bytes, label: 'Document Scan');
    } catch (_) {
      return false;
    }
  }

  Future<bool> dialNumberOnPhone(String number) async {
    final clean = number.trim();
    if (clean.isEmpty) return false;
    if (_settings.demoMode) {
      _continuityBanner = 'Opened phone dialer for $clean (demo)';
      notifyListeners();
      return true;
    }
    return ContinuityService.instance.handleCallAction('dial', number: clean);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _reconnectTimer?.cancel();
    _celebrateResetTimer?.cancel();
    _demoTimer?.cancel();
    _batteryTimer?.cancel();
    _vitalsTimer?.cancel();
    unawaited(stopDesktopAudioStream());
    unawaited(stopAirPlayToDesktop());
    unawaited(stopContinuityCameraStream());
    unawaited(stopPhoneMirrorStream());
    unawaited(_disconnectSocket());
    super.dispose();
  }
}
