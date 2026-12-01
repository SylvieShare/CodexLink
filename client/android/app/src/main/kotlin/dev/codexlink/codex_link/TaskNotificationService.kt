package dev.codexlink.codex_link

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLException
import kotlin.math.min
import kotlin.random.Random

/** Independent of Flutter's UI connection and engine lifecycle. */
class TaskNotificationService : Service() {
    companion object {
        const val TASK_CHANNEL = "task_results"
        const val STATUS_CHANNEL = "task_connection"
        private const val STATUS_ID = 7100
        internal val deliveryLock = Any()
        private var visibleOwner: Any? = null
        @Volatile private var visibleThread: String? = null

        internal fun updateVisibleThread(owner: Any, id: String?) = synchronized(deliveryLock) {
            if (id != null || visibleOwner === owner) {
                visibleOwner = if (id == null) null else owner
                visibleThread = id
            }
        }
        @Volatile var connection = "stopped"
            private set
        internal fun preparingToStart() {
            // startForegroundService returns before onStartCommand runs. The
            // permission action must not report a stopped service in that gap.
            if (connection == "stopped") connection = "connecting"
        }
        internal fun startFailed() { connection = "stopped" }
    }
    private class NotificationsBlocked : IOException()
    private class InvalidFeed(val reason: String) : IOException()
    private val store by lazy { NotificationStore(this) }
    private val manager by lazy { getSystemService(NotificationManager::class.java) }
    @Volatile private var generation = 0
    @Volatile private var transport: HttpURLConnection? = null
    private var worker: Thread? = null
    private var identity: String? = null

    override fun onBind(intent: Intent?): IBinder? = null
    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(STATUS_CHANNEL, "Фоновое подключение для уведомлений", NotificationManager.IMPORTANCE_LOW))
            manager.createNotificationChannel(NotificationChannel(TASK_CHANNEL, "Вопросы и результаты задач", NotificationManager.IMPORTANCE_HIGH))
        }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Every startForegroundService call must promptly enter foreground, even if config was revoked.
        val notification = builder(STATUS_CHANNEL).setSmallIcon(R.drawable.ic_task_notification)
            .setContentTitle("Уведомления CodexLink")
            .setContentText("Ожидание вопросов и результатов в фоне")
            .setContentIntent(openApp()).setOngoing(true).setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(STATUS_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(STATUS_ID, notification)
        val session = try { store.read() } catch (_: Exception) { null }
        if (session == null || !store.preferences.getBoolean("enabled", false) || !manager.areNotificationsEnabled()) {
            stopSelf(); return START_NOT_STICKY
        }
        if (identity == session.identity && worker?.isAlive == true && intent?.getBooleanExtra("reconnect", false) != true) return START_STICKY
        generation++
        transport?.disconnect(); worker?.interrupt()
        identity = session.identity
        val current = generation
        worker = Thread({ listen(session, current) }, "codexlink-task-notices").apply { start() }
        return START_STICKY
    }
    private fun current(session: NoticeSession, expected: Int) = generation == expected &&
        store.preferences.getBoolean("enabled", false) && store.preferences.getString("identity", null) == session.identity

    private fun listen(session: NoticeSession, expected: Int) {
        var retry = 0
        var useAlternate = false
        val tls = session.certificate?.let { encoded ->
            val bytes = android.util.Base64.decode(encoded, android.util.Base64.DEFAULT)
            val cert = java.security.cert.CertificateFactory.getInstance("X.509").generateCertificate(bytes.inputStream())
            val keys = java.security.KeyStore.getInstance(java.security.KeyStore.getDefaultType()).apply {
                load(null, null); setCertificateEntry("paired-gateway", cert)
            }
            val managers = javax.net.ssl.TrustManagerFactory.getInstance(javax.net.ssl.TrustManagerFactory.getDefaultAlgorithm()).apply { init(keys) }
            javax.net.ssl.SSLContext.getInstance("TLS").apply { init(null,managers.trustManagers,null) }.socketFactory
        }
        while (current(session, expected) && !Thread.currentThread().isInterrupted) {
            var socket: HttpURLConnection? = null
            try {
                connection = "connecting"
                val epoch = store.preferences.getString("epoch", null)
                val origin = if (useAlternate) session.alternate ?: session.origin else session.origin
                val endpoint = Uri.parse(origin + "/api/notifications/events").buildUpon()
                if (epoch != null) endpoint.appendQueryParameter("epoch", epoch)
                    .appendQueryParameter("after", store.preferences.getLong("cursor", 0).toString())
                socket = URL(endpoint.build().toString()).openConnection() as HttpURLConnection
                if (tls != null) (socket as javax.net.ssl.HttpsURLConnection).sslSocketFactory = tls
                transport = socket
                socket.instanceFollowRedirects = false
                socket.connectTimeout = if (session.alternate != null) 3500 else 15000
                socket.readTimeout = 45000
                socket.setRequestProperty("Authorization", "Bearer ${session.token}")
                socket.setRequestProperty("Accept", "text/event-stream")
                socket.setRequestProperty("Accept-Encoding", "identity")
                socket.setRequestProperty("Cache-Control", "no-cache")
                val code = socket.responseCode
                if (code in listOf(401, 403, 404) || code in 300..399) {
                    synchronized(deliveryLock) {
                        if (current(session, expected)) {
                            store.preferences.edit().putBoolean("enabled", false).putString("error",
                                if (code == 404) "Обновите шлюз на компьютере для фоновых уведомлений" else "Подключение для уведомлений истекло. Войдите заново и включите уведомления").commit()
                            connection = "stopped"
                            stopSelf()
                        }
                    }
                    return
                }
                if (code != 200) throw InvalidFeed("Служба уведомлений вернула HTTP $code. Повторяем попытку")
                if (socket.contentType?.startsWith("text/event-stream", ignoreCase = true) != true)
                    throw InvalidFeed("Сервер не открыл поток уведомлений. Проверьте адрес и настройки прокси")
                if (!current(session, expected)) return
                socket.inputStream.bufferedReader(Charsets.UTF_8).use { input ->
                    var event = ""
                    var id = ""
                    var data = ""
                    while (current(session, expected)) {
                        val line = boundedLine(input) ?: break
                        if (line.isEmpty()) {
                            if (data.isNotEmpty()) {
                                synchronized(deliveryLock) {
                                    if (current(session, expected)) consume(event, id, JSONObject(data), session)
                                }
                                retry = 0
                            }
                            event = ""; id = ""; data = ""
                        } else if (line.startsWith("event:")) event = line.substring(6).trim()
                        else if (line.startsWith("id:")) id = line.substring(3).trim()
                        else if (line.startsWith("data:")) {
                            data += line.substring(5).trimStart() + "\n"
                            if (data.length > 65536) throw IOException("Notification frame too large")
                        }
                    }
                }
                throw IOException("Notification stream ended")
            } catch (_: NotificationsBlocked) {
                synchronized(deliveryLock) {
                    if (current(session, expected)) {
                        store.preferences.edit().putBoolean("enabled", false)
                            .putString("error", "Разрешите системные уведомления и включите их в приложении").commit()
                        stopSelf()
                    }
                }
                return
            } catch (error: Exception) {
                // Show a fixed diagnostic without leaking URLs, tokens or server bodies.
                val reason = when (error) {
                    is InvalidFeed -> error.reason
                    is UnknownHostException -> "Не удалось определить адрес службы уведомлений. Повторяем попытку"
                    is ConnectException -> "Нет связи со службой уведомлений. Проверьте сеть и шлюз на компьютере"
                    is SocketTimeoutException -> "Истекло время ожидания. Проверьте сеть и буферизацию потока на прокси"
                    is SSLException -> "При подключении по HTTPS не удалось проверить сертификат. Проверьте его настройки"
                    else -> "Связь прервана. Переподключаемся"
                }
                synchronized(deliveryLock) {
                    if (current(session, expected)) store.preferences.edit().putString("error", reason).apply()
                }
                if (session.alternate != null) useAlternate = !useAlternate
            } finally {
                socket?.disconnect()
                if (transport === socket) transport = null
            }
            if (!current(session, expected)) return
            connection = "reconnecting"
            val delay = min(30000L, 1000L shl min(retry++, 5)) + Random.nextLong(500)
            try { Thread.sleep(delay) } catch (_: InterruptedException) { return }
        }
    }
    private fun boundedLine(input: BufferedReader): String? {
        val line = StringBuilder()
        while (true) {
            val char = input.read()
            if (char == -1) return if (line.isEmpty()) null else line.toString().removeSuffix("\r")
            if (char == 10) return line.toString().removeSuffix("\r")
            if (line.length >= 65536) throw IOException("Notification line too large")
            line.append(char.toChar())
        }
    }
    private fun consume(event: String, eventId: String, data: JSONObject, session: NoticeSession) {
        if (event == "task" || event == "question") {
            val id = data.getString("id")
            val thread = data.getString("threadId")
            val state = data.getString("status")
            val question = if (event == "question") data.getString("questionId") else null
            val preview = data.optString("preview", "Нажмите, чтобы открыть чат").take(240)
            require(id.length <= 513 && thread.length <= 256 &&
                if (question == null) state in listOf("completed", "failed")
                else question.length <= 1024 && state in listOf("question", "resolved"))
            val tag = if (question == null) "task:$thread" else "question:$thread:$question"
            val recent = JSONArray(store.preferences.getString("seen", "[]"))
            val seen = (0 until recent.length()).map { recent.getString(it) }.toMutableList()
            if (id !in seen) {
                // Persist after delivery: a process death can repeat a tag, but cannot acknowledge an unseen result.
                if (state == "resolved") manager.cancel(tag, 0)
                else if (!(state == "completed" && visibleThread == thread &&
                        getSystemService(android.os.PowerManager::class.java).isInteractive &&
                        !getSystemService(android.app.KeyguardManager::class.java).isKeyguardLocked)) {
                    postResult(id, thread, state, preview, tag, session)
                }
                seen.add(id)
                store.preferences.edit().putString("seen", JSONArray(seen.takeLast(256)).toString()).commit()
            }
            saveCursor(eventId)
        } else if (event == "ready") {
            connection = "connected"
            store.preferences.edit().remove("error").apply()
            if (data.optBoolean("gap")) {
                manager.notify("task-gap", 0, builder(TASK_CHANNEL).setSmallIcon(R.drawable.ic_task_notification)
                    .setContentTitle("Некоторые уведомления могли устареть")
                    .setContentText("Нажмите, чтобы открыть CodexLink и проверить состояние чата")
                    .setContentIntent(openApp()).setAutoCancel(true).build())
            }
            saveCursor(eventId)
        }
    }
    private fun saveCursor(id: String) {
        val split = id.lastIndexOf(':')
        if (split < 1) return
        val sequence = id.substring(split + 1).toLongOrNull() ?: return
        if (sequence < 0) return
        store.preferences.edit().putString("epoch", id.substring(0, split)).putLong("cursor", sequence).commit()
    }
    private fun postResult(id: String, thread: String, state: String, preview: String, tag: String, session: NoticeSession) {
        if (!manager.areNotificationsEnabled()) throw NotificationsBlocked()
        if (Build.VERSION.SDK_INT >= 26 && manager.getNotificationChannel(TASK_CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE)
            throw NotificationsBlocked()
        val intent = Intent(this, MainActivity::class.java)
            .setAction("dev.codexlink.OPEN_TASK")
            .setData(Uri.Builder().scheme("codexlink").authority("task").appendPath(session.identity).appendPath(thread).appendPath(id).build())
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            .putExtra("noticeThread", thread).putExtra("noticeSession", session.identity)
            .putExtra("noticeTag", tag).putExtra("noticeId", id)
        val pending = PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = builder(TASK_CHANNEL).setSmallIcon(R.drawable.ic_task_notification)
            .setContentTitle(when (state) { "question" -> "Требуется ваш ответ"; "failed" -> "Шаг завершился с ошибкой"; else -> "Шаг завершён" })
            .setContentText(preview).setStyle(Notification.BigTextStyle().bigText(preview))
            .addExtras(android.os.Bundle().apply { putString("noticeId", id) })
            .setContentIntent(pending).setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setCategory(Notification.CATEGORY_STATUS)
            .setPriority(Notification.PRIORITY_HIGH).setDefaults(Notification.DEFAULT_ALL).build()
        // Keep each pending question independently, with at most twenty unread cards.
        val active = manager.activeNotifications.filter { (it.tag?.startsWith("task:") == true || it.tag?.startsWith("question:") == true) && it.tag != tag }
            .sortedBy { it.postTime }
        active.take((active.size - 19).coerceAtLeast(0)).forEach { manager.cancel(it.tag, it.id) }
        manager.notify(tag, 0, notification)
    }
    private fun openApp() = PendingIntent.getActivity(this, 0,
        Intent(this, MainActivity::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    @Suppress("DEPRECATION")
    private fun builder(channel: String) = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
    override fun onDestroy() {
        synchronized(deliveryLock) { generation++; connection = "stopped" }
        transport?.disconnect(); worker?.interrupt(); worker = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }
}
