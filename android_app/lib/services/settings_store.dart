import 'dart:convert';
import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

import 'continuity_service.dart';

class HostProfile {
  const HostProfile({
    required this.name,
    required this.host,
    this.port = 7842,
    this.token = '',
    this.useTls = true,
    this.tlsFingerprint = '',
    this.tailscaleHost = '',
  });

  final String name;
  final String host;
  final int port;
  final String token;
  final bool useTls;
  final String tlsFingerprint;
  final String tailscaleHost;

  Map<String, dynamic> toJson() => {
        'name': name,
        'host': host,
        'port': port,
        'token': token,
        'use_tls': useTls,
        'tls_fingerprint': tlsFingerprint,
        'tailscale_host': tailscaleHost,
      };

  factory HostProfile.fromJson(Map<String, dynamic> json) {
    return HostProfile(
      name: json['name']?.toString() ?? 'Omarchy',
      host: json['host']?.toString() ?? '',
      port: (json['port'] as num?)?.toInt() ?? 7842,
      token: json['token']?.toString() ?? '',
      useTls: json['use_tls'] != false,
      tlsFingerprint: json['tls_fingerprint']?.toString() ?? '',
      tailscaleHost: json['tailscale_host']?.toString() ?? '',
    );
  }
}

class WizardSettings {
  const WizardSettings({
    this.host = '192.168.1.100',
    this.port = 7842,
    this.token = '',
    this.demoMode = true,
    this.notifyOnComplete = true,
    this.defaultMode = 'auto',
    this.defaultEffort = 'high',
    this.relayNotifications = true,
    this.relayCalls = true,
    this.syncOmarchyTheme = true,
    this.themeOverride = 'tokyo-night',
    this.cachedThemeJson = '',
    this.autoSyncClipboard = false,
    this.useTls = true,
    this.tlsFingerprint = '',
    this.tailscaleHost = '',
    this.vitalsNotification = true,
    this.avatarStyle = 'classic',
    this.launcherIcon = 'classic',
    this.keepAliveBackground = true,
    this.proximityAutoLock = false,
    this.allowRemoteCallAnswer = false,
    this.runtimeOverrideHost = '',
    this.savedHosts = const [],
  });

  final String host;
  final int port;
  final String token;
  final bool demoMode;
  final bool notifyOnComplete;
  final String defaultMode;
  final String defaultEffort;
  final bool relayNotifications;
  final bool relayCalls;
  final bool syncOmarchyTheme;
  final String themeOverride;
  final String cachedThemeJson;
  final bool autoSyncClipboard;
  final bool useTls;
  final String tlsFingerprint;
  final String tailscaleHost;
  final bool vitalsNotification;
  final String avatarStyle;
  final String launcherIcon;
  final bool keepAliveBackground;
  final bool proximityAutoLock;
  final bool allowRemoteCallAnswer;
  /// Ephemeral failover host (e.g. Tailscale IP) used in memory without overwriting [host] on disk.
  final String runtimeOverrideHost;
  final List<HostProfile> savedHosts;

  String get effectiveHost =>
      runtimeOverrideHost.trim().isNotEmpty ? runtimeOverrideHost.trim() : host;

  String get httpScheme => useTls ? 'https' : 'http';
  String get wsScheme => useTls ? 'wss' : 'ws';

  String httpBaseUrlFor(String targetHost) => '$httpScheme://$targetHost:$port';
  String wsUrlFor(String targetHost, [String path = '/ws']) => '$wsScheme://$targetHost:$port$path';

  String get httpBaseUrl => httpBaseUrlFor(effectiveHost);
  String get wsUrl => wsUrlFor(effectiveHost, '/ws');
  String get terminalWsUrl => wsUrlFor(effectiveHost, '/ws/terminal');
  String get desktopWsUrl => wsUrlFor(effectiveHost, '/ws/desktop');
  String get audioWsUrl => wsUrlFor(effectiveHost, '/ws/audio');
  String get audioInWsUrl => wsUrlFor(effectiveHost, '/ws/audio-in');
  String get cameraWsUrl => wsUrlFor(effectiveHost, '/ws/camera');
  String get phoneMirrorWsUrl => wsUrlFor(effectiveHost, '/ws/phone-mirror');

  WizardSettings copyWith({
    String? host,
    int? port,
    String? token,
    bool? demoMode,
    bool? notifyOnComplete,
    String? defaultMode,
    String? defaultEffort,
    bool? relayNotifications,
    bool? relayCalls,
    bool? syncOmarchyTheme,
    String? themeOverride,
    String? cachedThemeJson,
    bool? autoSyncClipboard,
    bool? useTls,
    String? tlsFingerprint,
    String? tailscaleHost,
    bool? vitalsNotification,
    String? avatarStyle,
    String? launcherIcon,
    bool? keepAliveBackground,
    bool? proximityAutoLock,
    bool? allowRemoteCallAnswer,
    String? runtimeOverrideHost,
    List<HostProfile>? savedHosts,
  }) {
    return WizardSettings(
      host: host ?? this.host,
      port: port ?? this.port,
      token: token ?? this.token,
      demoMode: demoMode ?? this.demoMode,
      notifyOnComplete: notifyOnComplete ?? this.notifyOnComplete,
      defaultMode: defaultMode ?? this.defaultMode,
      defaultEffort: defaultEffort ?? this.defaultEffort,
      relayNotifications: relayNotifications ?? this.relayNotifications,
      relayCalls: relayCalls ?? this.relayCalls,
      syncOmarchyTheme: syncOmarchyTheme ?? this.syncOmarchyTheme,
      themeOverride: themeOverride ?? this.themeOverride,
      cachedThemeJson: cachedThemeJson ?? this.cachedThemeJson,
      autoSyncClipboard: autoSyncClipboard ?? this.autoSyncClipboard,
      useTls: useTls ?? this.useTls,
      tlsFingerprint: tlsFingerprint ?? this.tlsFingerprint,
      tailscaleHost: tailscaleHost ?? this.tailscaleHost,
      vitalsNotification: vitalsNotification ?? this.vitalsNotification,
      avatarStyle: avatarStyle ?? this.avatarStyle,
      launcherIcon: launcherIcon ?? this.launcherIcon,
      keepAliveBackground: keepAliveBackground ?? this.keepAliveBackground,
      proximityAutoLock: proximityAutoLock ?? this.proximityAutoLock,
      allowRemoteCallAnswer: allowRemoteCallAnswer ?? this.allowRemoteCallAnswer,
      runtimeOverrideHost: runtimeOverrideHost ?? this.runtimeOverrideHost,
      savedHosts: savedHosts ?? this.savedHosts,
    );
  }
}

class SettingsStore {
  static const _keyHost = 'wizard_host';
  static const _keyPort = 'wizard_port';
  static const _keyToken = 'wizard_token';
  static const _keyDemo = 'wizard_demo';
  static const _keyNotify = 'wizard_notify';
  static const _keyMode = 'wizard_mode';
  static const _keyEffort = 'wizard_effort';
  static const _keyRelayNotif = 'wizard_relay_notifications';
  static const _keyRelayCalls = 'wizard_relay_calls';
  static const _keySyncTheme = 'wizard_sync_omarchy_theme';
  static const _keyThemeOverride = 'wizard_theme_override';
  static const _keyCachedTheme = 'wizard_cached_theme_json';
  static const _keyAutoClip = 'wizard_auto_sync_clipboard';
  static const _keyUseTls = 'wizard_use_tls';
  static const _keyTlsFp = 'wizard_tls_fingerprint';
  static const _keyTailscaleHost = 'wizard_tailscale_host';
  static const _keyVitalsNotif = 'wizard_vitals_notification';
  static const _keyAvatarStyle = 'wizard_avatar_style';
  static const _keyLauncherIcon = 'wizard_launcher_icon';
  static const _keyKeepAlive = 'wizard_keep_alive_bg';
  static const _keyProximityLock = 'wizard_proximity_auto_lock';
  static const _keyAllowCallAnswer = 'wizard_allow_remote_call_answer';
  static const _keySavedHosts = 'wizard_saved_hosts_json';

  Future<WizardSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    var token = '';
    var rawHosts = '';
    if (Platform.isAndroid) {
      token = await ContinuityService.instance.readSecureToken();
      rawHosts = await ContinuityService.instance.readSecureHostsJson();
    } else {
      token = prefs.getString(_keyToken) ?? '';
      rawHosts = prefs.getString(_keySavedHosts) ?? '';
    }
    var savedHosts = const <HostProfile>[];
    if (rawHosts.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHosts);
        if (decoded is List) {
          savedHosts = decoded
              .whereType<Map<String, dynamic>>()
              .map(HostProfile.fromJson)
              .toList();
        }
      } catch (_) {}
    }
    return WizardSettings(
      host: prefs.getString(_keyHost) ?? '192.168.1.100',
      port: prefs.getInt(_keyPort) ?? 7842,
      token: token,
      demoMode: prefs.getBool(_keyDemo) ?? true,
      notifyOnComplete: prefs.getBool(_keyNotify) ?? true,
      defaultMode: prefs.getString(_keyMode) ?? 'auto',
      defaultEffort: prefs.getString(_keyEffort) ?? 'high',
      relayNotifications: prefs.getBool(_keyRelayNotif) ?? true,
      relayCalls: prefs.getBool(_keyRelayCalls) ?? true,
      syncOmarchyTheme: prefs.getBool(_keySyncTheme) ?? true,
      themeOverride: prefs.getString(_keyThemeOverride) ?? 'tokyo-night',
      cachedThemeJson: prefs.getString(_keyCachedTheme) ?? '',
      autoSyncClipboard: prefs.getBool(_keyAutoClip) ?? false,
      useTls: prefs.getBool(_keyUseTls) ?? true,
      tlsFingerprint: prefs.getString(_keyTlsFp) ?? '',
      tailscaleHost: prefs.getString(_keyTailscaleHost) ?? '',
      vitalsNotification: prefs.getBool(_keyVitalsNotif) ?? true,
      avatarStyle: prefs.getString(_keyAvatarStyle) ?? 'classic',
      launcherIcon: prefs.getString(_keyLauncherIcon) ?? 'classic',
      keepAliveBackground: prefs.getBool(_keyKeepAlive) ?? true,
      proximityAutoLock: prefs.getBool(_keyProximityLock) ?? false,
      allowRemoteCallAnswer: prefs.getBool(_keyAllowCallAnswer) ?? false,
      savedHosts: savedHosts,
    );
  }

  Future<void> save(WizardSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    final hostsJson = jsonEncode(settings.savedHosts.map((h) => h.toJson()).toList());
    await prefs.setString(_keyHost, settings.host);
    await prefs.setInt(_keyPort, settings.port);
    if (Platform.isAndroid) {
      final tokSaved = await ContinuityService.instance.saveSecureToken(settings.token);
      final hostsSaved = await ContinuityService.instance.saveSecureHostsJson(hostsJson);
      if (tokSaved) await prefs.remove(_keyToken);
      if (hostsSaved) await prefs.remove(_keySavedHosts);
    } else {
      await prefs.setString(_keyToken, settings.token);
      await prefs.setString(_keySavedHosts, hostsJson);
    }
    await prefs.setBool(_keyDemo, settings.demoMode);
    await prefs.setBool(_keyNotify, settings.notifyOnComplete);
    await prefs.setString(_keyMode, settings.defaultMode);
    await prefs.setString(_keyEffort, settings.defaultEffort);
    await prefs.setBool(_keyRelayNotif, settings.relayNotifications);
    await prefs.setBool(_keyRelayCalls, settings.relayCalls);
    await prefs.setBool(_keySyncTheme, settings.syncOmarchyTheme);
    await prefs.setString(_keyThemeOverride, settings.themeOverride);
    await prefs.setString(_keyCachedTheme, settings.cachedThemeJson);
    await prefs.setBool(_keyAutoClip, settings.autoSyncClipboard);
    await prefs.setBool(_keyUseTls, settings.useTls);
    await prefs.setString(_keyTlsFp, settings.tlsFingerprint);
    await prefs.setString(_keyTailscaleHost, settings.tailscaleHost);
    await prefs.setBool(_keyVitalsNotif, settings.vitalsNotification);
    await prefs.setString(_keyAvatarStyle, settings.avatarStyle);
    await prefs.setString(_keyLauncherIcon, settings.launcherIcon);
    await prefs.setBool(_keyKeepAlive, settings.keepAliveBackground);
    await prefs.setBool(_keyProximityLock, settings.proximityAutoLock);
    await prefs.setBool(_keyAllowCallAnswer, settings.allowRemoteCallAnswer);
  }
}
