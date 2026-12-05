package io.github.m30w_m1x.omalink

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.Image
import android.media.ImageReader
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.RingtoneManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.speech.RecognizerIntent
import android.system.Os
import android.telecom.TelecomManager
import android.util.Base64
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import com.google.zxing.integration.android.IntentIntegrator
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.NetworkInterface
import java.util.Collections
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "io.github.m30w_m1x.omalink/continuity"
        private const val EVENT_CHANNEL = "io.github.m30w_m1x.omalink/continuity_events"
        private const val MAX_SHARE_BYTES = 25 * 1024 * 1024
        private const val ACTION_STOP_RINGING = "io.github.m30w_m1x.omalink.STOP_RINGING"
        private const val FIND_MY_PHONE_CHANNEL = "omalink_find_my_phone"
        private const val FIND_MY_PHONE_NOTIF_ID = 4249
        private const val REQ_SPEECH_RECOGNIZE = 4401
        private const val REQ_CAPTURE_PHOTO = 4402
        private const val REQ_CAPTURE_DOC = 4403
        private const val REQ_PERM_AUDIO = 4404
        private const val REQ_PERM_CAMERA = 4405
        private const val REQ_PERM_CALL = 4406
        private const val REQ_SCREEN_PROJECTION = 4407
        private val ALLOWED_EXTERNAL_SCHEMES = setOf("https", "http", "spotify", "mailto", "tel")
        private val LAUNCHER_ALIASES = linkedMapOf(
            "classic" to "io.github.m30w_m1x.omalink.LauncherDefault",
            "anime_girl" to "io.github.m30w_m1x.omalink.LauncherAnimeGirl",
            "arcane_cat" to "io.github.m30w_m1x.omalink.LauncherArcaneCat",
            "cyber_mage" to "io.github.m30w_m1x.omalink.LauncherCyberMage",
            "astral_spirit" to "io.github.m30w_m1x.omalink.LauncherAstralSpirit",
        )
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var eventSink: EventChannel.EventSink? = null
    private var pendingShare: Map<String, Any>? = null
    private var pendingPairUri: String? = null
    private var mediaPlayer: MediaPlayer? = null
    private var stopRingRunnable: Runnable? = null
    private var audioTrack: AudioTrack? = null
    private var sensorManager: SensorManager? = null
    private var gyroListener: SensorEventListener? = null
    private var pendingSpeechResult: MethodChannel.Result? = null
    private var pendingCameraResult: MethodChannel.Result? = null
    private var pendingDocResult: MethodChannel.Result? = null
    private var pendingQrResult: MethodChannel.Result? = null
    private var pendingProjectionResult: MethodChannel.Result? = null
    private var mediaProjection: MediaProjection? = null
    private var projectionDisplay: VirtualDisplay? = null
    private var projectionReader: ImageReader? = null
    private var projectionThread: HandlerThread? = null
    private var lastProjectionFrameMs: Long = 0L
    @Volatile
    private var micCaptureRunning = false
    private var micThread: Thread? = null
    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var cameraSession: CameraCaptureSession? = null
    private var cameraReader: ImageReader? = null
    private var lastCameraFrameMs: Long = 0L
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var powerReceiver: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent, emitLive = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent, emitLive = true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isNotificationListenerEnabled" -> {
                        result.success(isNotificationServiceEnabled())
                    }
                    "openNotificationListenerSettings" -> {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }
                    "consumePendingShare" -> {
                        val payload = pendingShare
                        pendingShare = null
                        result.success(payload)
                    }
                    "consumePendingPairUri" -> {
                        val uri = pendingPairUri
                        pendingPairUri = null
                        result.success(uri)
                    }
                    "replyToNotification" -> {
                        val replyId = call.argument<String>("replyId") ?: ""
                        val text = call.argument<String>("text") ?: ""
                        val ok = WizardNotificationListenerService.sendInlineReply(
                            applicationContext,
                            replyId,
                            text,
                        )
                        result.success(ok)
                    }
                    "getDeviceStatus" -> {
                        result.success(readBatteryStatus())
                    }
                    "ringPhone" -> {
                        val duration = call.argument<Int>("duration") ?: 12
                        startRinging(duration)
                        result.success(true)
                    }
                    "stopRinging" -> {
                        stopRinging()
                        result.success(true)
                    }
                    "discoverBridges" -> {
                        discoverMdnsBridges { found ->
                            mainHandler.post { result.success(found) }
                        }
                    }
                    "saveToDownloads" -> {
                        val filename = call.argument<String>("filename") ?: "download.bin"
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null) {
                            result.success(null)
                        } else {
                            ioExecutor.execute {
                                val savedPath = saveBytesToDownloads(filename, bytes)
                                mainHandler.post { result.success(savedPath) }
                            }
                        }
                    }
                    "setLauncherIcon" -> {
                        val iconId = call.argument<String>("iconId") ?: "classic"
                        result.success(applyLauncherIcon(iconId))
                    }
                    "getLauncherIcon" -> {
                        result.success(currentLauncherIcon())
                    }
                    "startBackgroundService" -> {
                        val subtitle = call.argument<String>("subtitle")
                        try {
                            OmaLinkBackgroundService.start(applicationContext, subtitle)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "stopBackgroundService" -> {
                        OmaLinkBackgroundService.stop(applicationContext)
                        result.success(true)
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                        val ignoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && pm != null) {
                            pm.isIgnoringBatteryOptimizations(packageName)
                        } else {
                            true
                        }
                        result.success(ignoring)
                    }
                    "openBatteryOptimizationSettings" -> {
                        try {
                            val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "authenticateBiometric" -> {
                        val title = call.argument<String>("title") ?: "Confirm OmaLink Action"
                        val subtitle = call.argument<String>("subtitle") ?: "Authenticate to continue"
                        runBiometricPrompt(title, subtitle) { ok ->
                            mainHandler.post { result.success(ok) }
                        }
                    }
                    "startDesktopAudio" -> {
                        val sampleRate = call.argument<Int>("sampleRate") ?: 48000
                        val channels = call.argument<Int>("channels") ?: 2
                        result.success(startDesktopAudioTrack(sampleRate, channels))
                    }
                    "writeDesktopAudio" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes != null) {
                            writeDesktopAudioBytes(bytes)
                        }
                        result.success(true)
                    }
                    "stopDesktopAudio" -> {
                        stopDesktopAudioTrack()
                        result.success(true)
                    }
                    "startGyroPointer" -> {
                        result.success(startGyroPointer())
                    }
                    "stopGyroPointer" -> {
                        stopGyroPointer()
                        result.success(true)
                    }
                    "recognizeSpeech" -> {
                        val prompt = call.argument<String>("prompt") ?: "Speak your Omarchy spell..."
                        pendingSpeechResult?.success(null)
                        pendingSpeechResult = result
                        try {
                            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                                putExtra(
                                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                                )
                                putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
                            }
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_SPEECH_RECOGNIZE)
                        } catch (_: Exception) {
                            pendingSpeechResult = null
                            result.success(null)
                        }
                    }
                    "capturePhotoBase64" -> {
                        pendingCameraResult?.success(null)
                        pendingCameraResult = result
                        try {
                            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_CAPTURE_PHOTO)
                        } catch (_: Exception) {
                            pendingCameraResult = null
                            result.success(null)
                        }
                    }
                    "scanPairQrCode" -> {
                        pendingQrResult?.success(null)
                        pendingQrResult = result
                        try {
                            IntentIntegrator(this)
                                .setDesiredBarcodeFormats(IntentIntegrator.QR_CODE)
                                .setPrompt("Scan OmaLink Top-Bar Pairing QR Code")
                                .setBeepEnabled(false)
                                .setOrientationLocked(false)
                                .initiateScan()
                        } catch (_: Exception) {
                            pendingQrResult = null
                            result.success(null)
                        }
                    }
                    "saveSecureToken" -> {
                        val tok = call.argument<String>("token") ?: ""
                        result.success(SecureTokenStore.saveToken(applicationContext, tok))
                    }
                    "readSecureToken" -> {
                        result.success(SecureTokenStore.readToken(applicationContext))
                    }
                    "saveSecureHostsJson" -> {
                        val raw = call.argument<String>("json") ?: ""
                        result.success(SecureTokenStore.saveHostsJson(applicationContext, raw))
                    }
                    "readSecureHostsJson" -> {
                        result.success(SecureTokenStore.readHostsJson(applicationContext))
                    }
                    "setQuickTileAction" -> {
                        val action = call.argument<String>("action") ?: "system.lock"
                        val label = call.argument<String>("label") ?: "Lock Omarchy"
                        WizardQuickTileService.saveTileConfig(applicationContext, action, label)
                        result.success(true)
                    }
                    "updateWidgetSummary" -> {
                        val subtitle = call.argument<String>("subtitle") ?: ""
                        WizardAppWidgetProvider.updateLiveSummary(applicationContext, subtitle)
                        result.success(true)
                    }
                    "openExternalUri" -> {
                        val rawUrl = call.argument<String>("url")?.trim() ?: ""
                        result.success(openExternalAllowedUri(rawUrl))
                    }
                    "handleCallAction" -> {
                        val action = call.argument<String>("action")?.trim()?.lowercase() ?: ""
                        val number = call.argument<String>("number")?.trim() ?: ""
                        result.success(performCallAction(action, number))
                    }
                    "openHotspotSettings" -> {
                        result.success(openHotspotPanel())
                    }
                    "captureDocumentPngBase64" -> {
                        pendingDocResult?.success(null)
                        pendingDocResult = result
                        try {
                            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_CAPTURE_DOC)
                        } catch (_: Exception) {
                            pendingDocResult = null
                            result.success(null)
                        }
                    }
                    "startMicAudioCapture" -> {
                        result.success(startMicCapture())
                    }
                    "stopMicAudioCapture" -> {
                        stopMicCapture()
                        result.success(true)
                    }
                    "startContinuityCamera" -> {
                        val lens = call.argument<String>("lens") ?: "back"
                        result.success(startContinuityCameraStream(lens == "front"))
                    }
                    "stopContinuityCamera" -> {
                        stopContinuityCameraStream()
                        result.success(true)
                    }
                    "captureWindowJpeg" -> {
                        captureWindowJpegBytes { bytes ->
                            mainHandler.post { result.success(bytes) }
                        }
                    }
                    "startScreenProjection" -> {
                        requestScreenProjection(result)
                    }
                    "stopScreenProjection" -> {
                        stopScreenProjectionCapture(notifyStopped = false)
                        result.success(true)
                    }
                    "getPowerNetState" -> {
                        result.success(readPowerNetState("poll"))
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        eventSink = events
                        startPowerAndNetworkMonitor()
                        mainHandler.post {
                            eventSink?.success(readPowerNetState("initial"))
                        }
                        WizardNotificationListenerService.onNotificationRelayed = { payload ->
                            mainHandler.post {
                                eventSink?.success(payload)
                            }
                        }
                    }

                    override fun onCancel(arguments: Any?) {
                        stopPowerAndNetworkMonitor()
                        eventSink = null
                        WizardNotificationListenerService.onNotificationRelayed = null
                    }
                },
            )
    }

    private fun isNotificationServiceEnabled(): Boolean {
        val cn = ComponentName(this, WizardNotificationListenerService::class.java)
        val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
            ?: return false
        return flat.split(':').any { entry ->
            entry == cn.flattenToString() || entry == cn.flattenToShortString()
        }
    }

    private fun resolveDeviceName(): String {
        val candidates = listOfNotNull(
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
                runCatching { Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) }.getOrNull()
            } else null,
            runCatching { Settings.Secure.getString(contentResolver, "bluetooth_name") }.getOrNull(),
            runCatching { Settings.System.getString(contentResolver, "device_name") }.getOrNull(),
        )
        for (raw in candidates) {
            val clean = raw.trim()
            if (clean.isNotEmpty() && !clean.equals("android", ignoreCase = true)) {
                return clean
            }
        }
        val manufacturer = (Build.MANUFACTURER ?: "").trim()
        val model = (Build.MODEL ?: "").trim()
        if (model.isEmpty()) return "Phone"
        return if (manufacturer.isNotEmpty() && !model.startsWith(manufacturer, ignoreCase = true)) {
            "${manufacturer.replaceFirstChar { it.uppercase() }} $model"
        } else {
            model
        }
    }

    private fun readBatteryStatus(): Map<String, Any> {
        val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val pct = if (level >= 0 && scale > 0) (level * 100) / scale else -1
        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val plugged = intent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
        // Only true when the phone is actively charging (never when unplugged or merely full)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING && plugged != 0
        val netInfo = readNetworkTelemetry()
        return mapOf(
            "name" to resolveDeviceName(),
            "battery" to pct,
            "charging" to charging,
            "network_type" to (netInfo["network_type"] ?: ""),
            "signal_bars" to (netInfo["signal_bars"] ?: -1),
            "hotspot_active" to (netInfo["hotspot_active"] ?: false),
        )
    }

    private fun readNetworkTelemetry(): Map<String, Any> {
        var networkType = ""
        var signalBars = -1
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            val active = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) cm?.activeNetwork else null
            val caps = if (active != null) cm?.getNetworkCapabilities(active) else null
            if (caps != null) {
                when {
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> {
                        networkType = "Wi-Fi"
                        signalBars = mapDbmToBars(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) caps.signalStrength else -58,
                        )
                    }
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> {
                        val downKbps = caps.linkDownstreamBandwidthKbps
                        networkType = when {
                            downKbps >= 50_000 -> "5G"
                            downKbps >= 5_000 -> "LTE"
                            else -> "Cellular"
                        }
                        signalBars = mapDbmToBars(
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) caps.signalStrength else -75,
                        )
                    }
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> {
                        networkType = "Ethernet"
                        signalBars = 4
                    }
                }
            }
        } catch (_: Exception) {}

        var hotspotActive = false
        try {
            val ifaces = Collections.list(NetworkInterface.getNetworkInterfaces())
            for (nif in ifaces) {
                if (!nif.isUp || nif.isLoopback) continue
                val n = nif.name.lowercase()
                if (n.startsWith("ap") || n.startsWith("wlan1") || n.startsWith("swlan") || n.startsWith("rndis")) {
                    if (nif.inetAddresses.hasMoreElements()) {
                        hotspotActive = true
                        break
                    }
                }
            }
        } catch (_: Exception) {}

        return mapOf(
            "network_type" to networkType,
            "signal_bars" to signalBars,
            "hotspot_active" to hotspotActive,
        )
    }

    private fun mapDbmToBars(dbm: Int): Int {
        if (dbm == Int.MIN_VALUE || dbm >= 0) return 3
        return when {
            dbm >= -60 -> 4
            dbm >= -72 -> 3
            dbm >= -85 -> 2
            dbm >= -98 -> 1
            else -> 0
        }
    }

    private fun openExternalAllowedUri(rawUrl: String): Boolean {
        if (rawUrl.isEmpty() || rawUrl.length > 2048) return false
        return try {
            val uri = Uri.parse(rawUrl)
            val scheme = uri.scheme?.lowercase() ?: return false
            if (!ALLOWED_EXTERNAL_SCHEMES.contains(scheme)) return false
            val viewIntent = Intent(Intent.ACTION_VIEW, uri).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(viewIntent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun readPowerNetState(reason: String): Map<String, Any> {
        var hasLanOrVpn = false
        var hasAnyNetwork = false
        val sigParts = mutableListOf<String>()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val active = cm.activeNetwork
                val caps = if (active != null) cm.getNetworkCapabilities(active) else null
                val linkProps = if (active != null) cm.getLinkProperties(active) else null
                if (caps != null) {
                    hasAnyNetwork = true
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                        hasLanOrVpn = true
                        sigParts.add("wifi")
                    }
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                        hasLanOrVpn = true
                        sigParts.add("eth")
                    }
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                        hasLanOrVpn = true
                        sigParts.add("vpn")
                    }
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                        sigParts.add("cell")
                    }
                }
                if (active != null) {
                    sigParts.add(active.toString())
                }
                if (linkProps != null) {
                    sigParts.add(linkProps.interfaceName ?: "")
                    val addrs = linkProps.linkAddresses.mapNotNull { it.address?.hostAddress }.sorted()
                    sigParts.add(addrs.joinToString(","))
                }
            } else {
                hasLanOrVpn = true
                hasAnyNetwork = true
            }
            // Also detect active Tailscale / WireGuard tun interfaces even when split-tunnel VPN isn't default
            if (!hasLanOrVpn) {
                val ifaces = Collections.list(NetworkInterface.getNetworkInterfaces())
                for (nif in ifaces) {
                    if (!nif.isUp || nif.isLoopback) continue
                    val n = nif.name.lowercase()
                    if (n.startsWith("tun") || n.startsWith("tailscale") || n.startsWith("wg")) {
                        if (nif.inetAddresses.hasMoreElements()) {
                            hasLanOrVpn = true
                            sigParts.add("tun:$n")
                            break
                        }
                    }
                }
            }
        } catch (_: Exception) {}

        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val screenInteractive = pm?.isInteractive ?: true
        val deviceIdle = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && pm != null) {
            pm.isDeviceIdleMode
        } else {
            false
        }
        val powerSave = pm?.isPowerSaveMode ?: false

        return mapOf(
            "event" to "power_net_state",
            "reason" to reason,
            "has_lan_or_vpn" to hasLanOrVpn,
            "has_any_network" to hasAnyNetwork,
            "network_sig" to sigParts.joinToString("|"),
            "screen_interactive" to screenInteractive,
            "device_idle" to deviceIdle,
            "power_save" to powerSave,
        )
    }

    private fun emitPowerNetState(reason: String) {
        mainHandler.post {
            val sink = eventSink ?: return@post
            sink.success(readPowerNetState(reason))
        }
    }

    private fun startPowerAndNetworkMonitor() {
        stopPowerAndNetworkMonitor()
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val cb = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        emitPowerNetState("net_available")
                    }

                    override fun onLost(network: Network) {
                        emitPowerNetState("net_lost")
                    }

                    override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                        emitPowerNetState("net_caps")
                    }

                    override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                        emitPowerNetState("net_link")
                    }
                }
                cm.registerDefaultNetworkCallback(cb)
                netCallback = cb
            }
        } catch (_: Exception) {}

        try {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_POWER_CONNECTED)
                addAction(Intent.ACTION_POWER_DISCONNECTED)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
                }
                addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            }
            val rcv = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    val act = intent?.action ?: return
                    val reason = when (act) {
                        Intent.ACTION_SCREEN_ON -> "screen_on"
                        Intent.ACTION_SCREEN_OFF -> "screen_off"
                        Intent.ACTION_POWER_CONNECTED -> "power_connected"
                        Intent.ACTION_POWER_DISCONNECTED -> "power_disconnected"
                        PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED -> "doze_changed"
                        PowerManager.ACTION_POWER_SAVE_MODE_CHANGED -> "powersave_changed"
                        else -> "broadcast"
                    }
                    emitPowerNetState(reason)
                }
            }
            registerReceiver(rcv, filter)
            powerReceiver = rcv
        } catch (_: Exception) {}
    }

    private fun stopPowerAndNetworkMonitor() {
        val cb = netCallback
        if (cb != null) {
            try {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                cm?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {}
        }
        netCallback = null
        val rcv = powerReceiver
        if (rcv != null) {
            try {
                unregisterReceiver(rcv)
            } catch (_: Exception) {}
        }
        powerReceiver = null
    }

    @Suppress("DEPRECATION")
    private fun performCallAction(action: String, number: String): Boolean {
        return try {
            when (action) {
                "dial" -> {
                    // Disallow '*' and '#' so remote prefill can never stage USSD/MMI service codes
                    val clean = number.replace(Regex("[^0-9+-]"), "")
                    if (clean.isEmpty()) return false
                    val dialIntent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$clean")).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(dialIntent)
                    true
                }
                "accept" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
                    if (checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(Manifest.permission.ANSWER_PHONE_CALLS), REQ_PERM_CALL)
                        return false
                    }
                    val tm = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager ?: return false
                    tm.acceptRingingCall()
                    true
                }
                "decline" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
                    if (checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) != PackageManager.PERMISSION_GRANTED) {
                        requestPermissions(arrayOf(Manifest.permission.ANSWER_PHONE_CALLS), REQ_PERM_CALL)
                        return false
                    }
                    val tm = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager ?: return false
                    tm.endCall()
                }
                else -> false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun openHotspotPanel(): Boolean {
        val actions = listOf(
            "android.settings.TETHER_SETTINGS",
            Settings.ACTION_WIRELESS_SETTINGS,
            Settings.ACTION_SETTINGS,
        )
        for (act in actions) {
            try {
                val intent = Intent(act).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                return true
            } catch (_: Exception) {}
        }
        return false
    }

    private fun startMicCapture(): Boolean {
        stopMicCapture()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERM_AUDIO)
            return false
        }
        return try {
            val sampleRate = 48000
            val minMono = AudioRecord.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            ).coerceAtLeast(3840)
            val recorder = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minMono * 2,
            )
            if (recorder.state != AudioRecord.STATE_INITIALIZED) {
                recorder.release()
                return false
            }
            micCaptureRunning = true
            recorder.startRecording()
            val worker = Thread({
                val monoShorts = ShortArray(1920) // 40 ms @ 48 kHz mono
                try {
                    while (micCaptureRunning) {
                        val readCount = recorder.read(monoShorts, 0, monoShorts.size)
                        if (readCount > 0) {
                            // Duplicate mono s16le to interleaved stereo s16le (7680 bytes)
                            val stereoBytes = ByteArray(readCount * 4)
                            var bi = 0
                            for (i in 0 until readCount) {
                                val s = monoShorts[i].toInt()
                                val lo = (s and 0xFF).toByte()
                                val hi = ((s ushr 8) and 0xFF).toByte()
                                stereoBytes[bi++] = lo
                                stereoBytes[bi++] = hi
                                stereoBytes[bi++] = lo
                                stereoBytes[bi++] = hi
                            }
                            mainHandler.post {
                                eventSink?.success(
                                    mapOf(
                                        "event" to "mic_pcm",
                                        "bytes" to stereoBytes,
                                    ),
                                )
                            }
                        }
                    }
                } catch (_: Exception) {
                } finally {
                    try {
                        recorder.stop()
                    } catch (_: Exception) {}
                    try {
                        recorder.release()
                    } catch (_: Exception) {}
                }
            }, "omalink-airplay-mic")
            micThread = worker
            worker.start()
            true
        } catch (_: Exception) {
            micCaptureRunning = false
            false
        }
    }

    private fun stopMicCapture() {
        micCaptureRunning = false
        try {
            micThread?.join(250)
        } catch (_: Exception) {}
        micThread = null
    }

    private fun startContinuityCameraStream(preferFront: Boolean): Boolean {
        stopContinuityCameraStream()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQ_PERM_CAMERA)
            return false
        }
        return try {
            val cm = getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return false
            val desiredFacing = if (preferFront) {
                CameraCharacteristics.LENS_FACING_FRONT
            } else {
                CameraCharacteristics.LENS_FACING_BACK
            }
            var chosenId: String? = null
            for (cid in cm.cameraIdList) {
                val chars = cm.getCameraCharacteristics(cid)
                if (chars.get(CameraCharacteristics.LENS_FACING) == desiredFacing) {
                    chosenId = cid
                    break
                }
            }
            val targetCameraId = chosenId ?: cm.cameraIdList.firstOrNull() ?: return false
            val ht = HandlerThread("omalink-continuity-cam").apply { start() }
            val ch = Handler(ht.looper)
            cameraThread = ht
            cameraHandler = ch

            val reader = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
            cameraReader = reader
            reader.setOnImageAvailableListener({ ir ->
                val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    if (now - lastCameraFrameMs < 120L) return@setOnImageAvailableListener
                    lastCameraFrameMs = now
                    val jpeg = yuv420ToJpeg(img, 74)
                    if (jpeg != null) {
                        mainHandler.post {
                            eventSink?.success(
                                mapOf(
                                    "event" to "camera_jpeg",
                                    "bytes" to jpeg,
                                ),
                            )
                        }
                    }
                } catch (_: Exception) {
                } finally {
                    img.close()
                }
            }, ch)

            cm.openCamera(
                targetCameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(camera: CameraDevice) {
                        cameraDevice = camera
                        try {
                            val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                                addTarget(reader.surface)
                            }
                            @Suppress("DEPRECATION")
                            camera.createCaptureSession(
                                listOf(reader.surface),
                                object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: CameraCaptureSession) {
                                        cameraSession = session
                                        try {
                                            session.setRepeatingRequest(req.build(), null, ch)
                                        } catch (_: Exception) {}
                                    }

                                    override fun onConfigureFailed(session: CameraCaptureSession) {}
                                },
                                ch,
                            )
                        } catch (_: Exception) {}
                    }

                    override fun onDisconnected(camera: CameraDevice) {
                        camera.close()
                        cameraDevice = null
                    }

                    override fun onError(camera: CameraDevice, error: Int) {
                        camera.close()
                        cameraDevice = null
                    }
                },
                ch,
            )
            true
        } catch (_: Exception) {
            stopContinuityCameraStream()
            false
        }
    }

    private fun yuv420ToJpeg(image: Image, quality: Int): ByteArray? {
        val width = image.width
        val height = image.height
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]
        val yBuffer = yPlane.buffer
        val uBuffer = uPlane.buffer
        val vBuffer = vPlane.buffer

        val nv21 = ByteArray(width * height + (width * height / 2))
        var pos = 0
        val yRowStride = yPlane.rowStride
        if (yRowStride == width) {
            yBuffer.get(nv21, 0, width * height)
            pos = width * height
        } else {
            val row = ByteArray(width)
            for (r in 0 until height) {
                yBuffer.position(r * yRowStride)
                yBuffer.get(row, 0, width)
                System.arraycopy(row, 0, nv21, pos, width)
                pos += width
            }
        }

        val chromaHeight = height / 2
        val chromaWidth = width / 2
        val vRowStride = vPlane.rowStride
        val vPixelStride = vPlane.pixelStride
        val uRowStride = uPlane.rowStride
        val uPixelStride = uPlane.pixelStride
        for (r in 0 until chromaHeight) {
            for (c in 0 until chromaWidth) {
                val vIdx = r * vRowStride + c * vPixelStride
                val uIdx = r * uRowStride + c * uPixelStride
                nv21[pos++] = vBuffer.get(vIdx)
                nv21[pos++] = uBuffer.get(uIdx)
            }
        }
        val yuv = YuvImage(nv21, ImageFormat.NV21, width, height, null)
        val out = ByteArrayOutputStream()
        yuv.compressToJpeg(Rect(0, 0, width, height), quality, out)
        return out.toByteArray()
    }

    private fun stopContinuityCameraStream() {
        try {
            cameraSession?.close()
        } catch (_: Exception) {}
        cameraSession = null
        try {
            cameraDevice?.close()
        } catch (_: Exception) {}
        cameraDevice = null
        try {
            cameraReader?.close()
        } catch (_: Exception) {}
        cameraReader = null
        try {
            cameraThread?.quitSafely()
        } catch (_: Exception) {}
        cameraThread = null
        cameraHandler = null
    }

    private fun findFirstSurfaceView(root: View?): SurfaceView? {
        if (root == null) return null
        if (root is SurfaceView && root.width > 0 && root.height > 0 && root.holder.surface.isValid) {
            return root
        }
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                val found = findFirstSurfaceView(root.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
    }

    private fun captureWindowJpegBytes(onComplete: (ByteArray?) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            onComplete(null)
            return
        }
        try {
            val win = window ?: run {
                onComplete(null)
                return
            }
            val decor = win.decorView
            val flutterSurface = findFirstSurfaceView(decor)
            val srcW = flutterSurface?.width ?: decor.width
            val srcH = flutterSurface?.height ?: decor.height
            if (srcW <= 0 || srcH <= 0) {
                onComplete(null)
                return
            }
            val scale = (540.0 / srcW.coerceAtLeast(1)).coerceAtMost(1.0)
            val dstW = (srcW * scale).toInt().coerceAtLeast(160)
            val dstH = (srcH * scale).toInt().coerceAtLeast(160)
            val bmp = Bitmap.createBitmap(dstW, dstH, Bitmap.Config.ARGB_8888)
            val copyCallback = PixelCopy.OnPixelCopyFinishedListener { copyResult ->
                if (copyResult == PixelCopy.SUCCESS) {
                    ioExecutor.execute {
                        val out = ByteArrayOutputStream()
                        bmp.compress(Bitmap.CompressFormat.JPEG, 74, out)
                        bmp.recycle()
                        onComplete(out.toByteArray())
                    }
                } else {
                    bmp.recycle()
                    onComplete(null)
                }
            }
            // Prefer FlutterSurfaceView so Impeller/Vulkan surface content is captured instead of empty DecorView
            if (flutterSurface != null) {
                PixelCopy.request(flutterSurface, bmp, copyCallback, mainHandler)
            } else {
                PixelCopy.request(win, bmp, copyCallback, mainHandler)
            }
        } catch (_: Exception) {
            onComplete(null)
        }
    }

    private fun requestScreenProjection(result: MethodChannel.Result) {
        stopScreenProjectionCapture(notifyStopped = false)
        val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (mpm == null) {
            result.success(false)
            return
        }
        pendingProjectionResult?.success(false)
        pendingProjectionResult = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(mpm.createScreenCaptureIntent(), REQ_SCREEN_PROJECTION)
        } catch (_: Exception) {
            pendingProjectionResult = null
            result.success(false)
        }
    }

    private fun startMediaProjectionPipeline(resultCode: Int, data: Intent): Boolean {
        return try {
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
                ?: return false
            val mp = mpm.getMediaProjection(resultCode, data) ?: return false
            mediaProjection = mp

            val ht = HandlerThread("omalink-screen-proj").apply { start() }
            val ph = Handler(ht.looper)
            projectionThread = ht

            // Mandatory on Android 14+ (API 34+) BEFORE createVirtualDisplay!
            mp.registerCallback(
                object : MediaProjection.Callback() {
                    override fun onStop() {
                        mainHandler.post {
                            stopScreenProjectionCapture(notifyStopped = true)
                        }
                    }
                },
                ph,
            )

            val dm = resources.displayMetrics
            val rawW = dm.widthPixels.coerceAtLeast(360)
            val rawH = dm.heightPixels.coerceAtLeast(640)
            val scale = (540.0 / rawW).coerceAtMost(1.0)
            val dstW = ((rawW * scale).toInt() and 0xFFFE).coerceAtLeast(240)
            val dstH = ((rawH * scale).toInt() and 0xFFFE).coerceAtLeast(360)
            val density = dm.densityDpi.coerceAtLeast(160)

            val reader = ImageReader.newInstance(dstW, dstH, PixelFormat.RGBA_8888, 2)
            projectionReader = reader
            reader.setOnImageAvailableListener({ ir ->
                val img = ir.acquireLatestImage() ?: return@setOnImageAvailableListener
                try {
                    val now = System.currentTimeMillis()
                    if (now - lastProjectionFrameMs < 185L) return@setOnImageAvailableListener
                    lastProjectionFrameMs = now
                    val plane = img.planes.firstOrNull() ?: return@setOnImageAvailableListener
                    val buf = plane.buffer
                    val pixelStride = plane.pixelStride
                    val rowStride = plane.rowStride
                    val rowPadding = rowStride - pixelStride * dstW
                    val paddedWidth = dstW + (if (pixelStride > 0) rowPadding / pixelStride else 0)
                    val fullBmp = Bitmap.createBitmap(paddedWidth.coerceAtLeast(dstW), dstH, Bitmap.Config.ARGB_8888)
                    buf.rewind()
                    fullBmp.copyPixelsFromBuffer(buf)
                    val cropped = if (paddedWidth > dstW) {
                        Bitmap.createBitmap(fullBmp, 0, 0, dstW, dstH).also { fullBmp.recycle() }
                    } else {
                        fullBmp
                    }
                    val out = ByteArrayOutputStream()
                    cropped.compress(Bitmap.CompressFormat.JPEG, 74, out)
                    cropped.recycle()
                    val jpeg = out.toByteArray()
                    if (jpeg.isNotEmpty()) {
                        mainHandler.post {
                            eventSink?.success(
                                mapOf(
                                    "event" to "mirror_jpeg",
                                    "bytes" to jpeg,
                                ),
                            )
                        }
                    }
                } catch (_: Exception) {
                } finally {
                    img.close()
                }
            }, ph)

            projectionDisplay = mp.createVirtualDisplay(
                "OmaLinkPhoneMirror",
                dstW,
                dstH,
                density,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface,
                null,
                ph,
            )
            true
        } catch (_: Exception) {
            stopScreenProjectionCapture(notifyStopped = false)
            false
        }
    }

    private fun stopScreenProjectionCapture(notifyStopped: Boolean) {
        OmaLinkBackgroundService.onMediaProjectionServiceReady = null
        try {
            projectionDisplay?.release()
        } catch (_: Exception) {}
        projectionDisplay = null
        try {
            projectionReader?.close()
        } catch (_: Exception) {}
        projectionReader = null
        try {
            mediaProjection?.stop()
        } catch (_: Exception) {}
        mediaProjection = null
        try {
            projectionThread?.quitSafely()
        } catch (_: Exception) {}
        projectionThread = null
        if (notifyStopped) {
            mainHandler.post {
                eventSink?.success(mapOf("event" to "mirror_stopped"))
            }
        }
    }

    private fun showFindMyPhoneNotification() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val chan = NotificationChannel(
                    FIND_MY_PHONE_CHANNEL,
                    "Find My Phone Alerts",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "High-priority alert allowing you to stop Find My Phone ringing"
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                nm.createNotificationChannel(chan)
            }
            val stopIntent = Intent(this, MainActivity::class.java).apply {
                action = ACTION_STOP_RINGING
                putExtra("stop_ringing", true)
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val stopPending = PendingIntent.getActivity(this, 4249, stopIntent, pendingFlags)

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(this, FIND_MY_PHONE_CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            @Suppress("DEPRECATION")
            val stopAction = Notification.Action.Builder(
                android.R.drawable.ic_lock_silent_mode,
                "Stop Ringing",
                stopPending,
            ).build()

            builder
                .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
                .setContentTitle("Find My Phone Alert")
                .setContentText("Playing sound from your Omarchy desktop. Tap to stop ringing.")
                .setCategory(Notification.CATEGORY_ALARM)
                .setContentIntent(stopPending)
                .setDeleteIntent(stopPending)
                .setAutoCancel(true)
                .addAction(stopAction)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                builder.setVisibility(Notification.VISIBILITY_PUBLIC)
            }
            nm.notify(FIND_MY_PHONE_NOTIF_ID, builder.build())
        } catch (_: Exception) {}
    }

    private fun cancelFindMyPhoneNotification() {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.cancel(FIND_MY_PHONE_NOTIF_ID)
        } catch (_: Exception) {}
    }

    private fun startRinging(durationSec: Int) {
        stopRinging(notifyFlutter = false)
        try {
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val player = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build(),
                )
                setDataSource(applicationContext, uri)
                isLooping = true
                prepare()
                start()
            }
            mediaPlayer = player
            showFindMyPhoneNotification()
            val r = Runnable { stopRinging(notifyFlutter = true) }
            stopRingRunnable = r
            mainHandler.postDelayed(r, durationSec.coerceIn(3, 30) * 1000L)
        } catch (_: Exception) {
            stopRinging(notifyFlutter = true)
        }
    }

    private fun stopRinging(notifyFlutter: Boolean = true) {
        stopRingRunnable?.let { mainHandler.removeCallbacks(it) }
        stopRingRunnable = null
        try {
            mediaPlayer?.stop()
            mediaPlayer?.release()
        } catch (_: Exception) {}
        mediaPlayer = null
        cancelFindMyPhoneNotification()
        if (notifyFlutter) {
            mainHandler.post {
                eventSink?.success(mapOf("event" to "ring_stopped"))
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun discoverMdnsBridges(onComplete: (List<Map<String, Any>>) -> Unit) {
        val nsd = getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (nsd == null) {
            onComplete(emptyList())
            return
        }
        val discovered = mutableListOf<Map<String, Any>>()
        val seen = mutableSetOf<String>()
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                nsd.resolveService(
                    service,
                    object : NsdManager.ResolveListener {
                        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                        override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                            val hostAddr = serviceInfo.host?.hostAddress ?: return
                            val port = serviceInfo.port
                            val key = "$hostAddr:$port"
                            synchronized(discovered) {
                                if (seen.add(key)) {
                                    val attrs = serviceInfo.attributes
                                    val tls = attrs["tls"]?.let { String(it) } == "1"
                                    val fp = attrs["fp"]?.let { String(it) } ?: ""
                                    val ts = attrs["ts"]?.let { String(it) } ?: ""
                                    discovered.add(
                                        mapOf(
                                            "name" to serviceInfo.serviceName,
                                            "host" to hostAddr,
                                            "port" to port,
                                            "tls" to tls,
                                            "fp" to fp,
                                            "ts" to ts,
                                        ),
                                    )
                                }
                            }
                        }
                    },
                )
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }

        try {
            nsd.discoverServices("_omalink._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
            mainHandler.postDelayed({
                try {
                    nsd.stopServiceDiscovery(listener)
                } catch (_: Exception) {}
                val snapshot = synchronized(discovered) { discovered.toList() }
                onComplete(snapshot)
            }, 2200L)
        } catch (_: Exception) {
            onComplete(emptyList())
        }
    }

    private fun saveBytesToDownloads(filename: String, bytes: ByteArray): String? {
        return try {
            val safeName = filename
                .replace(Regex("[^A-Za-z0-9._ -]"), "_")
                .trimStart('.', ' ')
                .ifBlank { "omarchy_file" }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                    put(MediaStore.Downloads.MIME_TYPE, "application/octet-stream")
                    put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                }
                val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                    ?: return null
                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                "Downloads/$safeName"
            } else {
                @Suppress("DEPRECATION")
                val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                dir.mkdirs()
                val file = File(dir, safeName)
                FileOutputStream(file).use { it.write(bytes) }
                file.absolutePath
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String {
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = c.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        } catch (_: Exception) {}
        return uri.lastPathSegment?.substringAfterLast('/') ?: "shared_file"
    }

    private fun handleIncomingIntent(intent: Intent?, emitLive: Boolean) {
        if (intent == null) return

        if (intent.action == ACTION_STOP_RINGING || intent.getBooleanExtra("stop_ringing", false)) {
            stopRinging(notifyFlutter = true)
            return
        }

        // 1. Pairing QR Deep Link: omalink://pair?host=...&port=...&token=...
        if (intent.action == Intent.ACTION_VIEW) {
            val data = intent.data
            if (data != null && (data.scheme == "omalink" || data.scheme == "omarchy-wizard")) {
                val uriStr = data.toString()
                if (emitLive && eventSink != null) {
                    mainHandler.post {
                        eventSink?.success(mapOf("event" to "pair_uri", "uri" to uriStr))
                    }
                } else {
                    pendingPairUri = uriStr
                }
                return
            }
        }

        if (intent.action != Intent.ACTION_SEND) return
        val mime = intent.type ?: ""
        val callerPkg = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
            referrer?.host ?: ""
        } else {
            ""
        }

        // 2. Shared File / Photo (ACTION_SEND with EXTRA_STREAM) — strictly block file:// & own-UID confused-deputy reads
        @Suppress("DEPRECATION")
        val streamUri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        if (streamUri != null) {
            if (streamUri.scheme?.lowercase() != "content") return
            val authority = streamUri.authority?.lowercase() ?: ""
            if (authority.startsWith(packageName.lowercase())) return
            ioExecutor.execute {
                try {
                    val afd = contentResolver.openAssetFileDescriptor(streamUri, "r") ?: return@execute
                    afd.use { descriptor ->
                        val pfd = descriptor.parcelFileDescriptor
                        val stat = Os.fstat(pfd.fileDescriptor)
                        if (stat.st_uid == Process.myUid()) {
                            return@execute
                        }
                        val resolvedTarget = runCatching { Os.readlink("/proc/self/fd/${pfd.fd}") }.getOrNull() ?: ""
                        val privateDir = applicationInfo.dataDir
                        if (privateDir.isNotEmpty() && resolvedTarget.startsWith(privateDir)) {
                            return@execute
                        }
                        val fname = queryDisplayName(streamUri)
                        val baos = ByteArrayOutputStream()
                        descriptor.createInputStream().use { input ->
                            val buf = ByteArray(16384)
                            var total = 0
                            while (true) {
                                val read = input.read(buf)
                                if (read <= 0) break
                                total += read
                                if (total > MAX_SHARE_BYTES) return@execute
                                baos.write(buf, 0, read)
                            }
                        }
                        val b64 = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
                        val payload = mapOf(
                            "event" to "share_file",
                            "filename" to fname,
                            "dataBase64" to b64,
                            "mimeType" to mime,
                            "packageName" to callerPkg,
                        )
                        if (emitLive && eventSink != null) {
                            mainHandler.post { eventSink?.success(payload) }
                        } else {
                            pendingShare = payload
                        }
                    }
                } catch (_: Exception) {}
            }
            return
        }

        // 3. Shared Text / URL (Chrome, YouTube, Spotify, etc.)
        if (!mime.startsWith("text/")) return
        val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim() ?: ""
        val sharedSubject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim() ?: ""
        if (sharedText.isEmpty()) return

        val payload = mapOf(
            "event" to "share",
            "text" to sharedText,
            "subject" to sharedSubject,
            "packageName" to callerPkg,
        )

        if (emitLive && eventSink != null) {
            mainHandler.post { eventSink?.success(payload) }
        } else {
            pendingShare = payload
        }
    }

    private fun currentLauncherIcon(): String {
        val pm = applicationContext.packageManager
        for ((id, className) in LAUNCHER_ALIASES) {
            val state = pm.getComponentEnabledSetting(ComponentName(packageName, className))
            if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                return id
            }
        }
        return "classic"
    }

    private fun applyLauncherIcon(iconId: String): Boolean {
        val targetKey = if (LAUNCHER_ALIASES.containsKey(iconId)) iconId else "classic"
        val targetClass = LAUNCHER_ALIASES[targetKey] ?: return false
        return try {
            val pm = applicationContext.packageManager
            // Enable the target alias FIRST so the app always retains an active LAUNCHER entry
            pm.setComponentEnabledSetting(
                ComponentName(packageName, targetClass),
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                PackageManager.DONT_KILL_APP,
            )
            for ((id, className) in LAUNCHER_ALIASES) {
                if (id != targetKey) {
                    pm.setComponentEnabledSetting(
                        ComponentName(packageName, className),
                        PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                        PackageManager.DONT_KILL_APP,
                    )
                }
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun runBiometricPrompt(
        title: String,
        subtitle: String,
        onComplete: (Boolean) -> Unit,
    ) {
        val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (km == null || !km.isDeviceSecure) {
            onComplete(false)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            onComplete(false)
            return
        }
        try {
            val builder = BiometricPrompt.Builder(this)
                .setTitle(title)
                .setSubtitle(subtitle)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setAllowedAuthenticators(
                    BiometricManager.Authenticators.BIOMETRIC_STRONG or
                        BiometricManager.Authenticators.BIOMETRIC_WEAK or
                        BiometricManager.Authenticators.DEVICE_CREDENTIAL,
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                @Suppress("DEPRECATION")
                builder.setDeviceCredentialAllowed(true)
            } else {
                builder.setNegativeButton("Cancel", mainExecutor) { _, _ -> onComplete(false) }
            }
            val prompt = builder.build()
            prompt.authenticate(
                CancellationSignal(),
                mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(res: BiometricPrompt.AuthenticationResult?) {
                        onComplete(true)
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        onComplete(false)
                    }
                },
            )
        } catch (_: Exception) {
            onComplete(false)
        }
    }

    private fun startDesktopAudioTrack(sampleRate: Int, channels: Int): Boolean {
        stopDesktopAudioTrack()
        return try {
            val channelMask = if (channels == 1) {
                AudioFormat.CHANNEL_OUT_MONO
            } else {
                AudioFormat.CHANNEL_OUT_STEREO
            }
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                channelMask,
                AudioFormat.ENCODING_PCM_16BIT,
            ).coerceAtLeast(7680)
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build(),
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(channelMask)
                        .build(),
                )
                .setBufferSizeInBytes(minBuf * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.play()
            audioTrack = track
            true
        } catch (_: Exception) {
            stopDesktopAudioTrack()
            false
        }
    }

    private fun writeDesktopAudioBytes(bytes: ByteArray) {
        try {
            audioTrack?.write(bytes, 0, bytes.size, AudioTrack.WRITE_NON_BLOCKING)
        } catch (_: Exception) {
        }
    }

    private fun stopDesktopAudioTrack() {
        try {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.stop()
            audioTrack?.release()
        } catch (_: Exception) {
        }
        audioTrack = null
    }

    private fun startGyroPointer(): Boolean {
        stopGyroPointer()
        val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return false
        val gyro = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE) ?: return false
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val dx = (-event.values[2] * 18.0).toDouble()
                val dy = (-event.values[0] * 18.0).toDouble()
                if (kotlin.math.abs(dx) < 0.35 && kotlin.math.abs(dy) < 0.35) return
                mainHandler.post {
                    eventSink?.success(
                        mapOf(
                            "event" to "gyro_delta",
                            "dx" to dx,
                            "dy" to dy,
                        ),
                    )
                }
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        sensorManager = sm
        gyroListener = listener
        return sm.registerListener(listener, gyro, SensorManager.SENSOR_DELAY_GAME)
    }

    private fun stopGyroPointer() {
        val listener = gyroListener
        if (listener != null) {
            sensorManager?.unregisterListener(listener)
        }
        gyroListener = null
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        val qrScan = IntentIntegrator.parseActivityResult(requestCode, resultCode, data)
        if (qrScan != null) {
            val cb = pendingQrResult
            pendingQrResult = null
            cb?.success(qrScan.contents?.trim())
            return
        }
        if (requestCode == REQ_SPEECH_RECOGNIZE) {
            val cb = pendingSpeechResult
            pendingSpeechResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                cb?.success(matches?.firstOrNull()?.trim())
            } else {
                cb?.success(null)
            }
            return
        }
        if (requestCode == REQ_CAPTURE_PHOTO) {
            val cb = pendingCameraResult
            pendingCameraResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val bmp = data.extras?.get("data") as? Bitmap
                if (bmp != null) {
                    val out = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.JPEG, 88, out)
                    cb?.success(Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP))
                    return
                }
            }
            cb?.success(null)
            return
        }
        if (requestCode == REQ_CAPTURE_DOC) {
            val cb = pendingDocResult
            pendingDocResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val bmp = data.extras?.get("data") as? Bitmap
                if (bmp != null) {
                    val out = ByteArrayOutputStream()
                    bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
                    cb?.success(Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP))
                    return
                }
            }
            cb?.success(null)
            return
        }
        if (requestCode == REQ_SCREEN_PROJECTION) {
            val cb = pendingProjectionResult
            pendingProjectionResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                OmaLinkBackgroundService.onMediaProjectionServiceReady = {
                    mainHandler.post {
                        val ok = startMediaProjectionPipeline(resultCode, data)
                        cb?.success(ok)
                    }
                }
                OmaLinkBackgroundService.start(
                    applicationContext,
                    subtitle = "Mirroring phone screen to Omarchy desktop",
                    mediaProjection = true,
                )
            } else {
                cb?.success(false)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        stopPowerAndNetworkMonitor()
        stopScreenProjectionCapture(notifyStopped = false)
        stopRinging()
        stopDesktopAudioTrack()
        stopMicCapture()
        stopContinuityCameraStream()
        stopGyroPointer()
        ioExecutor.shutdownNow()
        super.onDestroy()
    }
}
