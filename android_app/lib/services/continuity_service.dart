import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

class ContinuitySharePayload {
  const ContinuitySharePayload({
    required this.text,
    this.subject = '',
    this.packageName = '',
  });

  final String text;
  final String subject;
  final String packageName;
}

class ContinuityFileSharePayload {
  const ContinuityFileSharePayload({
    required this.filename,
    required this.dataBase64,
    this.mimeType = '',
    this.packageName = '',
  });

  final String filename;
  final String dataBase64;
  final String mimeType;
  final String packageName;
}

class DiscoveredBridge {
  const DiscoveredBridge({
    required this.name,
    required this.host,
    required this.port,
    this.tls = false,
    this.fingerprint = '',
    this.tailscaleIp = '',
  });

  final String name;
  final String host;
  final int port;
  final bool tls;
  final String fingerprint;
  final String tailscaleIp;
}

class PhoneDeviceStatus {
  const PhoneDeviceStatus({
    required this.name,
    required this.battery,
    required this.charging,
    this.networkType = '',
    this.signalBars = -1,
    this.hotspotActive = false,
  });

  final String name;
  final int battery;
  final bool charging;
  final String networkType;
  final int signalBars;
  final bool hotspotActive;
}

class PowerNetState {
  const PowerNetState({
    this.reason = 'init',
    this.hasLanOrVpn = true,
    this.hasAnyNetwork = true,
    this.networkSig = 'default',
    this.screenInteractive = true,
    this.deviceIdle = false,
    this.powerSave = false,
  });

  final String reason;
  final bool hasLanOrVpn;
  final bool hasAnyNetwork;
  final String networkSig;
  final bool screenInteractive;
  final bool deviceIdle;
  final bool powerSave;

  factory PowerNetState.fromMap(Map<String, dynamic> map) {
    return PowerNetState(
      reason: map['reason']?.toString() ?? 'event',
      hasLanOrVpn: map['has_lan_or_vpn'] != false,
      hasAnyNetwork: map['has_any_network'] != false,
      networkSig: map['network_sig']?.toString() ?? '',
      screenInteractive: map['screen_interactive'] != false,
      deviceIdle: map['device_idle'] == true,
      powerSave: map['power_save'] == true,
    );
  }
}

class ContinuityService {
  ContinuityService._();
  static final ContinuityService instance = ContinuityService._();

  static const MethodChannel _method =
      MethodChannel('io.github.m30w_m1x.omalink/continuity');
  static const EventChannel _events =
      EventChannel('io.github.m30w_m1x.omalink/continuity_events');

  StreamSubscription<dynamic>? _sub;

  Future<bool> isNotificationListenerEnabled() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _method.invokeMethod<bool>('isNotificationListenerEnabled');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openNotificationListenerSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('openNotificationListenerSettings');
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> consumePendingShareRaw() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _method.invokeMapMethod<dynamic, dynamic>('consumePendingShare');
      if (raw == null) return null;
      return Map<String, dynamic>.from(raw);
    } catch (_) {
      return null;
    }
  }

  Future<String?> consumePendingPairUri() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _method.invokeMethod<String>('consumePendingPairUri');
      return (raw != null && raw.isNotEmpty) ? raw : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> replyToNotification(String replyId, String text) async {
    if (!Platform.isAndroid || replyId.isEmpty || text.isEmpty) return false;
    try {
      final ok = await _method.invokeMethod<bool>('replyToNotification', {
        'replyId': replyId,
        'text': text,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<PhoneDeviceStatus?> getDeviceStatus() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _method.invokeMapMethod<dynamic, dynamic>('getDeviceStatus');
      if (raw == null) return null;
      return PhoneDeviceStatus(
        name: raw['name']?.toString() ?? 'Phone',
        battery: (raw['battery'] as num?)?.toInt() ?? -1,
        charging: raw['charging'] == true,
        networkType: raw['network_type']?.toString() ?? '',
        signalBars: (raw['signal_bars'] as num?)?.toInt() ?? -1,
        hotspotActive: raw['hotspot_active'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> ringPhone({int duration = 12}) async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('ringPhone', {'duration': duration});
    } catch (_) {}
  }

  Future<void> stopRinging() async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopRinging');
    } catch (_) {}
  }

  Future<List<DiscoveredBridge>> discoverBridges() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _method.invokeListMethod<dynamic>('discoverBridges');
      if (raw == null) return const [];
      return raw
          .whereType<Map<dynamic, dynamic>>()
          .map(
            (m) => DiscoveredBridge(
              name: m['name']?.toString() ?? 'OmaLink',
              host: m['host']?.toString() ?? '',
              port: (m['port'] as num?)?.toInt() ?? 7842,
              tls: m['tls'] == true,
              fingerprint: m['fp']?.toString() ?? '',
              tailscaleIp: m['ts']?.toString() ?? '',
            ),
          )
          .where((b) => b.host.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<String?> saveToDownloads(String filename, Uint8List bytes) async {
    if (!Platform.isAndroid) return 'Downloads/$filename';
    try {
      return await _method.invokeMethod<String>('saveToDownloads', {
        'filename': filename,
        'bytes': bytes,
      });
    } catch (_) {
      return null;
    }
  }

  Future<bool> setLauncherIcon(String iconId) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('setLauncherIcon', {
        'iconId': iconId,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> getLauncherIcon() async {
    if (!Platform.isAndroid) return 'classic';
    try {
      final id = await _method.invokeMethod<String>('getLauncherIcon');
      return (id != null && id.isNotEmpty) ? id : 'classic';
    } catch (_) {
      return 'classic';
    }
  }

  Future<bool> startBackgroundService({String? subtitle}) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('startBackgroundService', {
        if (subtitle != null && subtitle.isNotEmpty) 'subtitle': subtitle,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopBackgroundService() async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopBackgroundService');
    } catch (_) {}
  }

  Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openBatteryOptimizationSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('openBatteryOptimizationSettings');
    } catch (_) {}
  }

  Future<bool> authenticateBiometric({
    String title = 'Confirm OmaLink Action',
    String subtitle = 'Authenticate with fingerprint or device PIN',
  }) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('authenticateBiometric', {
        'title': title,
        'subtitle': subtitle,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> startDesktopAudio({int sampleRate = 48000, int channels = 2}) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('startDesktopAudio', {
        'sampleRate': sampleRate,
        'channels': channels,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> writeDesktopAudio(Uint8List bytes) async {
    if (!Platform.isAndroid || bytes.isEmpty) return;
    try {
      await _method.invokeMethod<void>('writeDesktopAudio', {'bytes': bytes});
    } catch (_) {}
  }

  Future<void> stopDesktopAudio() async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopDesktopAudio');
    } catch (_) {}
  }

  void Function(double dx, double dy)? _gyroHandler;
  void Function(Uint8List pcmBytes)? _micPcmHandler;
  void Function(Uint8List jpegBytes)? _cameraJpegHandler;
  void Function(Uint8List jpegBytes)? _mirrorJpegHandler;
  void Function()? _mirrorStoppedHandler;

  Future<bool> openExternalUri(String url) async {
    if (!Platform.isAndroid || url.trim().isEmpty) return false;
    try {
      final ok = await _method.invokeMethod<bool>('openExternalUri', {
        'url': url.trim(),
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> handleCallAction(String action, {String number = ''}) async {
    if (!Platform.isAndroid || action.trim().isEmpty) return false;
    try {
      final ok = await _method.invokeMethod<bool>('handleCallAction', {
        'action': action.trim(),
        if (number.trim().isNotEmpty) 'number': number.trim(),
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openHotspotSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('openHotspotSettings');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> captureDocumentPngBase64() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _method.invokeMethod<String>('captureDocumentPngBase64');
      return (res != null && res.isNotEmpty) ? res : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> startMicAudioCapture(void Function(Uint8List pcmBytes) onPcmChunk) async {
    _micPcmHandler = onPcmChunk;
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('startMicAudioCapture');
      if (ok != true) _micPcmHandler = null;
      return ok ?? false;
    } catch (_) {
      _micPcmHandler = null;
      return false;
    }
  }

  Future<void> stopMicAudioCapture() async {
    _micPcmHandler = null;
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopMicAudioCapture');
    } catch (_) {}
  }

  Future<bool> startContinuityCamera(
    void Function(Uint8List jpegBytes) onJpegFrame, {
    String lens = 'back',
  }) async {
    _cameraJpegHandler = onJpegFrame;
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('startContinuityCamera', {
        'lens': lens,
      });
      if (ok != true) _cameraJpegHandler = null;
      return ok ?? false;
    } catch (_) {
      _cameraJpegHandler = null;
      return false;
    }
  }

  Future<void> stopContinuityCamera() async {
    _cameraJpegHandler = null;
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopContinuityCamera');
    } catch (_) {}
  }

  Future<Uint8List?> captureWindowJpeg() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _method.invokeMethod<Uint8List>('captureWindowJpeg');
    } catch (_) {
      return null;
    }
  }

  Future<bool> startScreenProjection(
    void Function(Uint8List jpegBytes) onJpegFrame, {
    void Function()? onStopped,
  }) async {
    _mirrorJpegHandler = onJpegFrame;
    _mirrorStoppedHandler = onStopped;
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('startScreenProjection');
      if (ok != true) {
        _mirrorJpegHandler = null;
        _mirrorStoppedHandler = null;
      }
      return ok ?? false;
    } catch (_) {
      _mirrorJpegHandler = null;
      _mirrorStoppedHandler = null;
      return false;
    }
  }

  Future<void> stopScreenProjection() async {
    _mirrorJpegHandler = null;
    _mirrorStoppedHandler = null;
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopScreenProjection');
    } catch (_) {}
  }

  Future<PowerNetState> getPowerNetState() async {
    if (!Platform.isAndroid) return const PowerNetState();
    try {
      final raw = await _method.invokeMapMethod<dynamic, dynamic>('getPowerNetState');
      if (raw == null) return const PowerNetState();
      return PowerNetState.fromMap(Map<String, dynamic>.from(raw));
    } catch (_) {
      return const PowerNetState();
    }
  }

  Future<bool> startGyroPointer(void Function(double dx, double dy) onDelta) async {
    _gyroHandler = onDelta;
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _method.invokeMethod<bool>('startGyroPointer');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopGyroPointer() async {
    _gyroHandler = null;
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<void>('stopGyroPointer');
    } catch (_) {}
  }

  Future<String?> recognizeSpeech({String prompt = 'Speak your Omarchy spell...'}) async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _method.invokeMethod<String>('recognizeSpeech', {'prompt': prompt});
      return (res != null && res.trim().isNotEmpty) ? res.trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> capturePhotoBase64() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _method.invokeMethod<String>('capturePhotoBase64');
      return (res != null && res.isNotEmpty) ? res : null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> scanPairQrCode() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _method.invokeMethod<String>('scanPairQrCode');
      return (res != null && res.trim().isNotEmpty) ? res.trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> saveSecureToken(String token) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('saveSecureToken', {'token': token});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> readSecureToken() async {
    if (!Platform.isAndroid) return '';
    try {
      final res = await _method.invokeMethod<String>('readSecureToken');
      return res?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<bool> saveSecureHostsJson(String jsonStr) async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _method.invokeMethod<bool>('saveSecureHostsJson', {'json': jsonStr});
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String> readSecureHostsJson() async {
    if (!Platform.isAndroid) return '';
    try {
      final res = await _method.invokeMethod<String>('readSecureHostsJson');
      return res?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setQuickTileAction(String action, String label) async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<bool>('setQuickTileAction', {
        'action': action,
        'label': label,
      });
    } catch (_) {}
  }

  Future<void> updateWidgetSummary(String subtitle) async {
    if (!Platform.isAndroid) return;
    try {
      await _method.invokeMethod<bool>('updateWidgetSummary', {'subtitle': subtitle});
    } catch (_) {}
  }

  void startListening({
    required void Function(ContinuitySharePayload share) onShare,
    required void Function(ContinuityFileSharePayload fileShare) onFileShare,
    required void Function(String pairUri) onPairUri,
    required void Function(Map<String, dynamic> relayed) onRelayedNotification,
    void Function()? onRingStopped,
    void Function(PowerNetState state)? onPowerNetState,
  }) {
    if (!Platform.isAndroid || _sub != null) return;
    try {
      _sub = _events.receiveBroadcastStream().listen(
        (dynamic item) {
          if (item is! Map) return;
          final map = Map<String, dynamic>.from(item);
          final ev = map['event']?.toString();
          if (ev == 'share') {
            final text = map['text']?.toString() ?? '';
            if (text.isNotEmpty) {
              onShare(
                ContinuitySharePayload(
                  text: text,
                  subject: map['subject']?.toString() ?? '',
                  packageName: map['packageName']?.toString() ?? '',
                ),
              );
            }
          } else if (ev == 'share_file') {
            final b64 = map['dataBase64']?.toString() ?? '';
            if (b64.isNotEmpty) {
              onFileShare(
                ContinuityFileSharePayload(
                  filename: map['filename']?.toString() ?? 'shared_file',
                  dataBase64: b64,
                  mimeType: map['mimeType']?.toString() ?? '',
                  packageName: map['packageName']?.toString() ?? '',
                ),
              );
            }
          } else if (ev == 'pair_uri') {
            final uri = map['uri']?.toString() ?? '';
            if (uri.isNotEmpty) onPairUri(uri);
          } else if (ev == 'relayed_notification') {
            onRelayedNotification(map);
          } else if (ev == 'ring_stopped') {
            onRingStopped?.call();
          } else if (ev == 'gyro_delta') {
            final dx = (map['dx'] as num?)?.toDouble() ?? 0.0;
            final dy = (map['dy'] as num?)?.toDouble() ?? 0.0;
            _gyroHandler?.call(dx, dy);
          } else if (ev == 'mic_pcm') {
            final rawBytes = map['bytes'];
            if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
              _micPcmHandler?.call(rawBytes);
            }
          } else if (ev == 'camera_jpeg') {
            final rawBytes = map['bytes'];
            if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
              _cameraJpegHandler?.call(rawBytes);
            }
          } else if (ev == 'mirror_jpeg') {
            final rawBytes = map['bytes'];
            if (rawBytes is Uint8List && rawBytes.isNotEmpty) {
              _mirrorJpegHandler?.call(rawBytes);
            }
          } else if (ev == 'mirror_stopped') {
            _mirrorStoppedHandler?.call();
          } else if (ev == 'power_net_state') {
            onPowerNetState?.call(PowerNetState.fromMap(map));
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }
}
