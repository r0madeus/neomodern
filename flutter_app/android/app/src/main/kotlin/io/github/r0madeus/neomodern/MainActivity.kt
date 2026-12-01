package io.github.r0madeus.neomodern

import android.Manifest
import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.r0madeus.neomodern.audio.AudioBridge
import io.github.r0madeus.neomodern.audio.PlaybackService
import java.io.File

class MainActivity : FlutterActivity() {
    private var audioBridge: AudioBridge? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var platformChannel: MethodChannel? = null

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingQrResult: MethodChannel.Result? = null
    private var pendingOpenNowPlaying: Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val bridge = AudioBridge(this).also { it.attach() }
        audioBridge = bridge

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        methodChannel = MethodChannel(messenger, AudioBridge.METHOD_CHANNEL).apply {
            setMethodCallHandler(bridge)
        }
        eventChannel = EventChannel(messenger, AudioBridge.EVENT_CHANNEL).apply {
            setStreamHandler(bridge)
        }
        platformChannel = MethodChannel(messenger, PLATFORM_CHANNEL).apply {
            setMethodCallHandler(::onPlatformMethodCall)
        }

        if (consumeOpenNowPlayingIntent(intent)) {
            pendingOpenNowPlaying = true
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (consumeOpenNowPlayingIntent(intent)) {
            val channel = platformChannel
            if (channel != null) {
                channel.invokeMethod("openNowPlaying", null)
            } else {
                pendingOpenNowPlaying = true
            }
        }
    }

    private fun consumeOpenNowPlayingIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        val triggered = intent.action == PlaybackService.ACTION_OPEN_NOW_PLAYING ||
            intent.getBooleanExtra(PlaybackService.EXTRA_OPEN_NOW_PLAYING, false)
        if (triggered) {
            intent.removeExtra(PlaybackService.EXTRA_OPEN_NOW_PLAYING)
            if (intent.action == PlaybackService.ACTION_OPEN_NOW_PLAYING) {
                intent.action = null
            }
        }
        return triggered
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        platformChannel?.setMethodCallHandler(null)
        platformChannel = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        audioBridge?.detach()
        audioBridge = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun onPlatformMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "consumePendingOpenNowPlaying" -> {
                val pending = pendingOpenNowPlaying
                pendingOpenNowPlaying = false
                result.success(pending)
            }

            "getAppIcon" -> {
                result.success(currentAppIcon())
            }

            "setAppIcon" -> {
                val icon = call.argument<String>("icon")
                if (icon == null || !APP_ICON_ALIASES.containsKey(icon)) {
                    result.error("INVALID_ICON", "Unknown app icon id: $icon", null)
                    return
                }
                result.success(applyAppIcon(icon))
            }

            "checkAudioPermission" -> {
                val hasAudio = hasAudioPermission()
                if (hasAudio && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    !hasNotificationPermission()
                ) {
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQUEST_NOTIFICATION_PERMISSION,
                    )
                }
                result.success(hasAudio)
            }

            "requestAudioPermission" -> {
                if (hasAudioPermission()) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        !hasNotificationPermission()
                    ) {
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQUEST_NOTIFICATION_PERMISSION,
                        )
                    }
                    result.success(true)
                    return
                }
                if (pendingPermissionResult != null) {
                    result.error(
                        "PERMISSION_IN_PROGRESS",
                        "Audio permission request already in progress",
                        null,
                    )
                    return
                }
                pendingPermissionResult = result
                val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    arrayOf(
                        Manifest.permission.READ_MEDIA_AUDIO,
                        Manifest.permission.POST_NOTIFICATIONS,
                    )
                } else {
                    arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
                }
                ActivityCompat.requestPermissions(
                    this,
                    perms,
                    REQUEST_AUDIO_PERMISSION,
                )
            }

            "scanQrCode" -> {
                if (pendingQrResult != null) {
                    result.error(
                        "SCAN_IN_PROGRESS",
                        "QR code scan already in progress",
                        null,
                    )
                    return
                }
                pendingQrResult = result
                if (hasCameraPermission()) {
                    launchQrScanner()
                } else {
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.CAMERA),
                        REQUEST_CAMERA_PERMISSION,
                    )
                }
            }

            "getInstalledApkPath" -> {
                val src = applicationInfo.sourceDir
                result.success(if (src.isNullOrBlank()) null else src)
            }

            "installApk" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "APK path is required", null)
                    return
                }
                try {
                    val file = File(path).canonicalFile
                    val updatesRoot = File(cacheDir, "updates").canonicalFile
                    if (!file.exists() || !file.path.startsWith(updatesRoot.path + File.separator)) {
                        result.error("INVALID_APK", "APK file not found in updates cache", null)
                        return
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        val settingsIntent = Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName"),
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(settingsIntent)
                        result.success("permission_required")
                        return
                    }
                    val uri = FileProvider.getUriForFile(
                        this,
                        "$packageName.fileprovider",
                        file,
                    )
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_ACTIVITY_NEW_TASK,
                        )
                    }
                    startActivity(intent)
                    result.success("launched")
                } catch (e: Exception) {
                    result.error(
                        "INSTALL_FAILED",
                        e.message ?: "Failed to launch APK installer",
                        null,
                    )
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun launchQrScanner() {
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(
                Intent(this, QrScanActivity::class.java),
                REQUEST_QR_SCAN,
            )
        } catch (e: Exception) {
            val pending = pendingQrResult
            pendingQrResult = null
            pending?.error(
                "SCAN_FAILED",
                e.message ?: "Failed to launch QR scanner",
                null,
            )
        }
    }

    private fun hasCameraPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun audioPermissionName(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
    }

    private fun hasAudioPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            audioPermissionName(),
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        when (requestCode) {
            REQUEST_AUDIO_PERMISSION -> {
                val pending = pendingPermissionResult
                pendingPermissionResult = null
                pending?.success(hasAudioPermission())
            }
            REQUEST_CAMERA_PERMISSION -> {
                val granted = grantResults.isNotEmpty() &&
                    grantResults[0] == PackageManager.PERMISSION_GRANTED
                if (granted || hasCameraPermission()) {
                    launchQrScanner()
                } else {
                    val pending = pendingQrResult
                    pendingQrResult = null
                    pending?.success(null)
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_QR_SCAN) {
            val pending = pendingQrResult
            pendingQrResult = null
            val scanned = if (resultCode == Activity.RESULT_OK) {
                data?.getStringExtra(QrScanActivity.EXTRA_QR_TEXT)
            } else {
                null
            }
            pending?.success(scanned)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun currentAppIcon(): String {
        for ((key, alias) in APP_ICON_ALIASES) {
            val state = packageManager.getComponentEnabledSetting(
                ComponentName(packageName, "$packageName$alias"),
            )
            if (state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
                return key
            }
        }
        return "default"
    }

    private fun applyAppIcon(selectedKey: String): Boolean {
        val targetAlias = APP_ICON_ALIASES[selectedKey] ?: return false
        // Enable the target alias before disabling others so the launcher always
        // sees an active entry.
        packageManager.setComponentEnabledSetting(
            ComponentName(packageName, "$packageName$targetAlias"),
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP,
        )
        for ((key, alias) in APP_ICON_ALIASES) {
            if (key == selectedKey) continue
            packageManager.setComponentEnabledSetting(
                ComponentName(packageName, "$packageName$alias"),
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
        return true
    }

    companion object {
        const val PLATFORM_CHANNEL = "io.github.r0madeus.neomodern/platform"
        private const val REQUEST_AUDIO_PERMISSION = 4101
        private const val REQUEST_CAMERA_PERMISSION = 4102
        private const val REQUEST_QR_SCAN = 4103
        private const val REQUEST_NOTIFICATION_PERMISSION = 4104
        private val APP_ICON_ALIASES = linkedMapOf(
            "default" to ".MainActivityDefault",
            "paper" to ".MainActivityPaper",
            "sage" to ".MainActivitySage",
            "terracotta" to ".MainActivityTerracotta",
            "mono" to ".MainActivityMono",
        )
    }
}
