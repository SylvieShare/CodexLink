package dev.codexlink.codex_link

import android.app.DownloadManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

private const val APK_MIME = "application/vnd.android.package-archive"

private class BuildChanged : IOException("Сборка изменилась. Проверьте обновлённую карточку.")

private fun prefs(context: Context) = context.getSharedPreferences("apk_sessions", Context.MODE_PRIVATE)

@Suppress("DEPRECATION")
private fun PackageInfo.code(): Long =
    if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()

internal class ApkPackages(private val activity: MainActivity, private val channel: MethodChannel) {
    companion object {
        private val worker = Executors.newSingleThreadExecutor()
        private val confirmations = mutableMapOf<Int, Intent>()
        private var foreground: ApkPackages? = null

        fun changed(session: Int, confirmation: Intent?) {
            if (confirmation == null) confirmations.remove(session) else confirmations[session] = confirmation
            foreground?.present()
            foreground?.channel?.invokeMethod("changed", null)
        }
    }

    private val pm get() = activity.packageManager
    fun resumed() {
        foreground = this
        present()
        channel.invokeMethod("changed", null)
    }
    fun paused() { if (foreground === this) foreground = null }

    private fun present() {
        val next = confirmations.entries.firstOrNull() ?: return
        confirmations.remove(next.key)
        try { activity.startActivity(next.value) }
        catch (_: RuntimeException) { confirmations[next.key] = next.value }
    }

    @Suppress("DEPRECATION")
    private fun installed(name: String): PackageInfo? = try { pm.getPackageInfo(name, 0) }
        catch (_: PackageManager.NameNotFoundException) { null }

    private fun status(name: String): Map<String, Any?> {
        val installed = installed(name)
        val store = prefs(activity)
        val id = store.getInt("$name.id", -1)
        val state = store.getString("$name.state", null)
        val exists = id >= 0 && pm.packageInstaller.getSessionInfo(id) != null
        return mapOf("installedCode" to installed?.code(), "installedVersion" to installed?.versionName,
            "previouslyInstalled" to store.getBoolean("$name.everInstalled", false),
            "state" to when {
                state == "waiting" && exists -> "waiting"
                state == "installing" && exists -> "installing"
                else -> if (state == "waiting" || state == "installing") null else state
            }, "session" to id, "targetCode" to store.getLong("$name.code", -1),
            "message" to store.getString("$name.message", null))
    }

    @Suppress("DEPRECATION")
    private fun info(file: File): PackageInfo =
        pm.getPackageArchiveInfo(file.path, 0) ?: throw IOException("Не удалось прочитать APK.")

    private fun preview(bytes: ByteArray): Map<String, Any?> {
        require(bytes.size in 1..(12 * 1024 * 1024))
        val file = File.createTempFile("codexlink-preview-", ".apk", activity.cacheDir)
        try {
            file.writeBytes(bytes)
            val pkg = info(file)
            val app = requireNotNull(pkg.applicationInfo)
            app.sourceDir = file.path
            app.publicSourceDir = file.path
            val label = runCatching { app.loadLabel(pm).toString().take(120) }.getOrNull()
            val icon = if (app.icon == 0) null else runCatching {
                val drawable = app.loadIcon(pm)
                val bitmap = Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888)
                try {
                    drawable.setBounds(0, 0, 128, 128)
                    drawable.draw(Canvas(bitmap))
                    ByteArrayOutputStream().use { out ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                        out.toByteArray()
                    }
                } finally { bitmap.recycle() }
            }.getOrNull()
            return mapOf("package" to pkg.packageName, "name" to (label ?: pkg.packageName),
                "version" to pkg.versionName, "code" to pkg.code(), "icon" to icon) + status(pkg.packageName)
        } finally { file.delete() }
    }

    fun handle(method: String, args: Map<*, *>, result: MethodChannel.Result) {
        worker.execute {
            try {
                val value = when (method) {
                    "preview" -> preview(args["bytes"] as ByteArray)
                    "status" -> status(args["package"] as String)
                    "install" -> install(args)
                    "saveToDownloads" -> saveToDownloads(cachedPackage(args), args["name"] as String)
                    else -> throw IOException("Неизвестная операция.")
                }
                activity.runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                val message = if (e is IOException) e.localizedMessage else null
                activity.runOnUiThread { result.error(if (e is BuildChanged) "apk_changed" else "apk", message ?: "Не удалось обработать файл приложения.", null) }
            }
        }
    }

    private fun cachedPackage(args: Map<*, *>): File {
        val file = File(args["path"] as String).canonicalFile
        require(file.parentFile == File(activity.cacheDir, "codexlink-apk").canonicalFile &&
            file.isFile && file.name.endsWith(".apk") && file.length() in 1..(512L * 1024 * 1024))
        return file
    }

    private fun saveToDownloads(file: File, requestedName: String): String {
        val name = requestedName.substringAfterLast('/').substringAfterLast('\\').trim()
            .map { if (it.isISOControl() || it in "<>:\"|?*") '_' else it }.joinToString("")
        if (!name.endsWith(".apk", ignoreCase = true) || name.length <= 4) {
            throw IOException("Некорректное имя APK.")
        }
        if (Build.VERSION.SDK_INT < 29) return saveLegacyDownload(file, name)

        val resolver = activity.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, APK_MIME)
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("Не удалось создать файл в «Загрузках».")
        try {
            val stream = resolver.openOutputStream(uri, "w") ?: throw IOException("Не удалось открыть файл для записи.")
            stream.use { out -> file.inputStream().use { input -> input.copyTo(out) } }
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            if (resolver.update(uri, values, null, null) != 1) throw IOException("Не удалось завершить сохранение APK.")
        } catch (e: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw e
        }
        // MediaStore chooses a unique display name when the file already exists.
        return runCatching {
            resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0) else null
            }
        }.getOrNull() ?: name
    }

    @Suppress("DEPRECATION")
    private fun saveLegacyDownload(file: File, name: String): String {
        val dir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) throw IOException("Папка «Загрузки» недоступна.")
        val part = File.createTempFile(".codexlink-", ".part", dir)
        try {
            part.outputStream().use { out -> file.inputStream().use { input -> input.copyTo(out) } }
            var target = File(dir, name)
            var number = 1
            while (!target.createNewFile()) {
                target = File(dir, "${name.dropLast(4)} ($number)${name.takeLast(4)}")
                number++
            }
            if (!part.renameTo(target)) {
                target.delete()
                throw IOException("Не удалось завершить сохранение APK.")
            }
            runCatching {
                activity.getSystemService(DownloadManager::class.java).addCompletedDownload(
                    target.name, target.name, false, APK_MIME, target.absolutePath, target.length(), false)
            }
            return target.name
        } finally { part.delete() }
    }

    private fun install(args: Map<*, *>): Map<String, Any?> {
        val file = cachedPackage(args)
        val pkg = info(file)
        val name = pkg.packageName
        if (args["package"] != null && (args["package"] != name || (args["code"] as? Number)?.toLong() != pkg.code()))
            throw BuildChanged()
        val installer = pm.packageInstaller
        val store = prefs(activity)
        val prior = store.getInt("$name.id", -1)
        if (prior >= 0 && installer.getSessionInfo(prior) != null) {
            if (store.getString("$name.state", null) != "waiting")
                throw IOException("Установка этого приложения уже выполняется.")
            // A pending confirmation can be lost when Android recreates the process.
            // A new explicit tap retries only this installer's session for the same app.
            installer.abandonSession(prior)
        }
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(name)
            setSize(file.length())
            if (Build.VERSION.SDK_INT >= 31 && (name == activity.packageName || installed(name) != null))
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            if (Build.VERSION.SDK_INT >= 33) setPackageSource(PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE)
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, file.length()).use { dst ->
                    file.inputStream().use { it.copyTo(dst) }
                    session.fsync(dst)
                }
                val callback = Intent(activity, ApkInstallReceiver::class.java).apply {
                    data = Uri.Builder().scheme("codexlink-package").authority("install").appendPath(name)
                        .appendPath(id.toString()).build()
                }
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                val pending = PendingIntent.getBroadcast(activity, id, callback, flags)
                store.edit().putInt("$name.id", id).putLong("$name.code", pkg.code())
                    .putString("$name.state", "installing").remove("$name.message").commit()
                session.commit(pending.intentSender)
            }
        } catch (e: Exception) {
            runCatching { installer.abandonSession(id) }
            throw e
        }
        return mapOf("package" to name, "code" to pkg.code(), "version" to pkg.versionName)
    }
}

class ApkInstallReceiver : BroadcastReceiver() {
    @Suppress("DEPRECATION")
    override fun onReceive(context: Context, intent: Intent) {
        val path = intent.data?.pathSegments ?: return
        if (path.size != 2) return
        val name = path[0]
        val id = path[1].toIntOrNull() ?: return
        val store = prefs(context)
        if (store.getInt("$name.id", -1) != id) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val confirmation = if (status == PackageInstaller.STATUS_PENDING_USER_ACTION)
            intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT) else null
        val state = when (status) {
            PackageInstaller.STATUS_SUCCESS -> "success"
            PackageInstaller.STATUS_FAILURE_ABORTED -> "cancelled"
            PackageInstaller.STATUS_PENDING_USER_ACTION -> if (confirmation != null) "waiting" else "failed"
            else -> "failed"
        }
        val message = when (status) {
            PackageInstaller.STATUS_FAILURE_CONFLICT -> "Версия или подпись несовместима с установленным приложением."
            PackageInstaller.STATUS_FAILURE_STORAGE -> "На телефоне недостаточно места."
            PackageInstaller.STATUS_FAILURE_BLOCKED -> "Установку заблокировала система."
            PackageInstaller.STATUS_FAILURE_INVALID -> "Android отклонил файл APK."
            else -> if (state == "failed") "Android не завершил установку." else null
        }
        store.edit().apply {
            putString("$name.state", state)
            putString("$name.message", message)
            if (state == "success") putBoolean("$name.everInstalled", true)
        }.commit()
        ApkPackages.changed(id, confirmation)
    }
}
