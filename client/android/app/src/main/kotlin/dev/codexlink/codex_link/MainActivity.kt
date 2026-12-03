package dev.codexlink.codex_link

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowInsets
import android.graphics.Insets
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private lateinit var channel: MethodChannel
    private val store by lazy { NotificationStore(this) }
    private var permissionResult: MethodChannel.Result? = null
    private val visibilityOwner = Any()
    private var visibleThread: String? = null
    private var packagePermission: MethodChannel.Result? = null
    private var downloadPermission: MethodChannel.Result? = null
    private lateinit var packages: ApkPackages
    private var refreshInsetsOnReturn = false
    private var resumed = false
    private var pendingThread: String? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "codexlink/app_info").setMethodCallHandler { call, result ->
            if (call.method != "read") result.notImplemented()
            else {
                @Suppress("DEPRECATION")
                val info = packageManager.getPackageInfo(packageName, 0)
                result.success(mapOf("version" to info.versionName, "supportedAbis" to Build.SUPPORTED_ABIS.toList()))
            }
        }
        val packageChannel = MethodChannel(engine.dartExecutor.binaryMessenger, "codexlink/packages")
        packages = ApkPackages(this, packageChannel)
        packageChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "allowSource" -> if (Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls()) result.success(true)
                        else if (packagePermission != null) result.error("busy","Ожидаем разрешения Android.",null)
                        else {
                            packagePermission = result
                            startActivityForResult(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")), 740)
                        }
                    "allowDownloads" -> {
                        if (Build.VERSION.SDK_INT >= 29 || checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED) {
                            result.success(true)
                        } else if (downloadPermission != null) {
                            result.error("busy", "Ожидаем разрешения Android.", null)
                        } else {
                            downloadPermission = result
                            requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 742)
                        }
                    }
                    "preview", "status", "install", "saveToDownloads" -> packages.handle(call.method, call.arguments as Map<*, *>, result)
                    else -> result.notImplemented()
                }
            } catch (_:Exception) {
                if (call.method == "allowDownloads") {
                    downloadPermission = null
                    result.error("apk_download", "Не удалось получить доступ к «Загрузкам».", null)
                    return@setMethodCallHandler
                }
                if(call.method=="allowSource") packagePermission=null
                result.error("package_install","Не удалось открыть установщик. Проверьте APK и разрешения.",null)
            }
        }
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "codexlink/task_notifications")
        channel.setMethodCallHandler { call, result ->
            try {
                synchronized(TaskNotificationService.deliveryLock) {
                    when (call.method) {
                        "configure" -> {
                            val origin = call.argument<String>("origin")!!
                            val token = call.argument<String>("token")!!
                            val uri = Uri.parse(origin)
                            require(uri.scheme in listOf("http", "https") && uri.host != null &&
                                uri.userInfo == null && uri.query == null && uri.fragment == null &&
                                (uri.path.isNullOrEmpty() || uri.path == "/") && token.isNotBlank())
                            val previous=store.read()
                            val alternate=call.argument<String>("alternate")
                            val cert=call.argument<String>("certificate")
                            if(cert!=null) require(uri.scheme=="https" && cert.length<=24000)
                            if(alternate!=null) require(cert!=null && Uri.parse(alternate).scheme=="https")
                            val changed = store.save(origin, token, call.argument<String>("storageOrigin") ?: origin, alternate, cert)
                            if (changed) { cancelPermission(); stopNotifications(); pendingThread = null; visibleThread = null; publishVisibility() }
                            store.preferences.edit().putBoolean("supported", call.argument<Boolean>("supported") == true).apply()
                            if (!store.preferences.getBoolean("supported", false)) {
                                store.preferences.edit().putBoolean("enabled", false).apply()
                                stopNotifications()
                            } else startIfEnabled(reconnect = previous?.origin != origin || previous?.alternate != alternate || previous?.certificate != cert)
                            acceptIntent(intent)
                            result.success(status())
                        }
                        "status" -> result.success(status())
                        "enable" -> {
                            if (!store.preferences.getBoolean("supported", false)) {
                                result.error("server_upgrade", "Обновите шлюз на компьютере для фоновых уведомлений", null)
                            } else if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                                if (permissionResult != null) result.error("busy", "Ожидаем разрешения системы", null)
                                else {
                                    permissionResult = result
                                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 701)
                                }
                            } else { enable(); result.success(status()) }
                        }
                        "disable" -> {
                            store.preferences.edit().putBoolean("enabled", false).apply()
                            stopNotifications()
                            result.success(status())
                        }
                        "clear" -> {
                            visibleThread = null; publishVisibility()
                            cancelPermission(); store.clear(); pendingThread = null; stopNotifications(); result.success(null)
                        }
                        "takePendingThread" -> { result.success(pendingThread); pendingThread = null }
                        "batterySettings" -> {
                            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                Uri.parse("package:$packageName")))
                            result.success(null)
                        }
                        "visibleThread" -> {
                            visibleThread = call.argument<String>("threadId")
                            publishVisibility()
                            result.success(null)
                        }
                        "connectionChannelSettings" -> {
                            if (Build.VERSION.SDK_INT >= 26) {
                                startActivity(Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                    .putExtra(Settings.EXTRA_CHANNEL_ID, TaskNotificationService.STATUS_CHANNEL))
                            }
                            result.success(null)
                        }
                        "notificationSettings" -> {
                            val settings = if (Build.VERSION.SDK_INT >= 26)
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                            startActivity(settings); result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                }
            } catch (_: Exception) {
                result.error("notifications_unavailable", "Не удалось настроить уведомления. Проверьте системные настройки", null)
            }
        }
    }
    private fun enabledPermission() = getSystemService(NotificationManager::class.java).areNotificationsEnabled()
    private fun enable() {
        if (!enabledPermission()) return
        store.preferences.edit().putBoolean("enabled", true).remove("error").apply()
        startIfEnabled(reconnect = true)
    }
    private fun startIfEnabled(reconnect: Boolean = false) {
        if (!resumed || !store.preferences.getBoolean("enabled", false) || !enabledPermission()) return
        val intent = Intent(this, TaskNotificationService::class.java).putExtra("reconnect", reconnect)
        TaskNotificationService.preparingToStart()
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent) else startService(intent)
        } catch (error: Exception) {
            TaskNotificationService.startFailed()
            throw error
        }
    }
    private fun stopNotifications() {
        stopService(Intent(this, TaskNotificationService::class.java))
        getSystemService(NotificationManager::class.java).cancelAll()
    }
    private fun status(): Map<String, Any?> {
        val manager = getSystemService(NotificationManager::class.java)
        val channelAllowed = Build.VERSION.SDK_INT < 26 || manager.getNotificationChannel(TaskNotificationService.TASK_CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
        return mapOf("platform" to "android", "permission" to if (enabledPermission() && channelAllowed) "granted" else "denied",
            "hasConnectionChannel" to (Build.VERSION.SDK_INT >= 26 && manager.getNotificationChannel(TaskNotificationService.STATUS_CHANNEL) != null),
            "enabled" to store.preferences.getBoolean("enabled", false),
            "batteryExempt" to getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName),
            "connection" to TaskNotificationService.connection,
            "error" to store.preferences.getString("error", null))
    }
    private fun publishVisibility() {
        TaskNotificationService.updateVisibleThread(visibilityOwner, if (resumed && hasWindowFocus()) visibleThread else null)
    }
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) refreshKeyboardInsets()
        publishVisibility()
    }
    override fun onStop() {
        refreshInsetsOnReturn = true
        super.onStop()
    }

    private fun refreshKeyboardInsets() {
        if (!refreshInsetsOnReturn || !resumed || !hasWindowFocus()) return
        val view = findViewById<FlutterView>(FlutterActivity.FLUTTER_VIEW_ID) ?: return
        view.postOnAnimation {
            if (!refreshInsetsOnReturn || !resumed || !hasWindowFocus() || !view.isAttachedToWindow) return@postOnAnimation
            refreshInsetsOnReturn = false
            view.requestApplyInsets()
            if (Build.VERSION.SDK_INT >= 30) {
                val insets = view.rootWindowInsets ?: return@postOnAnimation
                if (!insets.isVisible(WindowInsets.Type.ime())) {
                    // A stopped window may miss the last IME animation frame. Send Flutter
                    // the current hidden IME geometry while preserving system bars and cutouts.
                    view.onApplyWindowInsets(WindowInsets.Builder(insets)
                        .setInsets(WindowInsets.Type.ime(), Insets.NONE).build())
                    view.requestLayout()
                }
            }
        }
    }

    override fun onResume() { super.onResume(); resumed = true; refreshKeyboardInsets(); if (::packages.isInitialized) packages.resumed(); publishVisibility(); startIfEnabled() }
    override fun onPause() { if (::packages.isInitialized) packages.paused(); resumed = false; publishVisibility(); super.onPause() }
    override fun onCreate(savedInstanceState: Bundle?) { super.onCreate(savedInstanceState); acceptIntent(intent) }
    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); acceptIntent(intent) }
    private fun acceptIntent(intent: Intent?) {
        if (intent?.action != "dev.codexlink.OPEN_TASK") return
        val session = store.preferences.getString("identity", null) ?: return
        if (intent.getStringExtra("noticeSession") != session) return
        val thread = intent.getStringExtra("noticeThread") ?: return
        val tag = intent.getStringExtra("noticeTag")
        val id = intent.getStringExtra("noticeId")
        if (id != null && tag != null && (tag == "task:$thread" || tag.startsWith("question:$thread:"))) {
            synchronized(TaskNotificationService.deliveryLock) {
                val manager = getSystemService(NotificationManager::class.java)
                // A newer completion may already have reused this thread's tray entry.
                if (manager.activeNotifications.any { it.tag == tag && it.id == 0 &&
                        it.notification.extras.getString("noticeId") == id }) {
                    manager.cancel(tag, 0)
                }
            }
        }
        pendingThread = thread
        intent.removeExtra("noticeThread")
        if (::channel.isInitialized) channel.invokeMethod("openThread", thread)
    }
    private fun cancelPermission() {
        permissionResult?.error("cancelled", "Вход выполнен заново. Включите уведомления ещё раз", null)
        permissionResult = null
    }
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 742) {
            downloadPermission?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            downloadPermission = null
            return
        }
        if (requestCode != 701 || permissionResult == null) return
        try { enable(); permissionResult?.success(status()) }
        catch (_: Exception) { permissionResult?.error("notifications_unavailable", "Не удалось запустить фоновые уведомления", null) }
        permissionResult = null
    }
    @Deprecated("Handled for the external Android settings activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode,resultCode,data)
        if(requestCode == 740) {
            packagePermission?.success(Build.VERSION.SDK_INT < 26 || packageManager.canRequestPackageInstalls())
            packagePermission=null
        }
    }
    override fun onDestroy() {
        downloadPermission?.error("cancelled", "Разрешение на сохранение не получено.", null)
        downloadPermission = null
        packagePermission?.error("cancelled","Разрешение не подтверждено.",null); packagePermission=null
        TaskNotificationService.updateVisibleThread(visibilityOwner, null)
        permissionResult?.error("cancelled", "Разрешение на уведомления не получено", null); permissionResult = null
        super.onDestroy()
    }
}
