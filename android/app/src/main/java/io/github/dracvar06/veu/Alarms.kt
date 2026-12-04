package io.github.dracvar06.veu

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.VibratorManager
import android.text.format.DateFormat
import android.view.Gravity
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.Date
import java.util.UUID
import kotlin.concurrent.thread

class Alarm(val id: String, val at: Long, val label: String) {
    fun json(): JSONObject = JSONObject().put("id", id).put("at", at).put("label", label)
    fun clock(c: Context): String = DateFormat.getTimeFormat(c).format(Date(at))
}

/** Alarms that Veu on your Mac sends here. They're real Android alarms: they ring on time, also with the phone asleep or on silent. */
object Alarms {
    private fun prefs(c: Context) = c.getSharedPreferences("alarms", Context.MODE_PRIVATE)

    @Synchronized fun all(c: Context): List<Alarm> = runCatching {
        val a = JSONArray(prefs(c).getString("all", "[]"))
        (0 until a.length()).map { a.getJSONObject(it) }.map { Alarm(it.getString("id"), it.getLong("at"), it.optString("label")) }.sortedBy { it.at }
    }.getOrDefault(emptyList())

    fun json(c: Context) = JSONArray(all(c).map { it.json() }).toString()

    @Synchronized private fun save(c: Context, list: List<Alarm>) {
        prefs(c).edit().putString("all", JSONArray(list.map { it.json() }).toString()).commit()
    }

    /** The same alarm twice stays one (the Mac may ask again if the answer got lost). */
    @Synchronized fun add(c: Context, at: Long, label: String) {
        if (all(c).any { it.at == at && it.label == label }) return
        val a = Alarm(UUID.randomUUID().toString(), at, label)
        save(c, all(c) + a)
        schedule(c, a)
    }

    @Synchronized fun remove(c: Context, id: String): Alarm? {
        val gone = all(c).find { it.id == id } ?: return null
        save(c, all(c).filter { it.id != id })
        c.getSystemService(AlarmManager::class.java).cancel(fire(c, gone))
        return gone
    }

    private fun fire(c: Context, a: Alarm): PendingIntent = PendingIntent.getBroadcast(c, 0,
        Intent(c, AlarmReceiver::class.java).setData(Uri.parse("alarm:${a.id}")), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun schedule(c: Context, a: Alarm) {
        val show = PendingIntent.getActivity(c, 0, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        c.getSystemService(AlarmManager::class.java).setAlarmClock(AlarmManager.AlarmClockInfo(a.at, show), fire(c, a))
    }

    /** Android forgets alarms when the phone restarts. One that passed meanwhile rings now, unless it's old. */
    fun scheduleAll(c: Context) {
        for (a in all(c)) if (a.at > System.currentTimeMillis() - 30 * 60_000L) schedule(c, a) else remove(c, a.id)
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(c: Context, i: Intent) {
        if (i.data?.scheme == "alarm") {
            val a = Alarms.remove(c, i.data!!.schemeSpecificPart) ?: return
            c.startForegroundService(Intent(c, RingService::class.java).setAction(RingService.RING).putExtra("at", a.at).putExtra("label", a.label))
        } else if (i.action == Intent.ACTION_BOOT_COMPLETED || i.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            Alarms.scheduleAll(c)
            MacService.update(c)
        }
    }
}

/** Rings until you stop it (10 minutes at most). */
class RingService : Service() {
    companion object {
        const val RING = "ring"; const val STOP = "stop"; const val SNOOZE = "snooze"
        const val SNOOZE_MS = 5 * 60_000L
        val ringing = mutableListOf<Alarm>()
        fun send(c: Context, action: String) { c.startService(Intent(c, RingService::class.java).setAction(action)) }
    }
    private var player: MediaPlayer? = null
    private val handler = Handler(Looper.getMainLooper())
    private val giveUp = Runnable { missed(); end() }

    override fun onBind(i: Intent?) = null

    override fun onStartCommand(i: Intent?, flags: Int, id: Int): Int {
        when (i?.action) {
            RING -> {
                ringing += Alarm(UUID.randomUUID().toString(), i.getLongExtra("at", 0), i.getStringExtra("label") ?: "")
                startForeground(2, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
                if (player == null) sound()
                handler.removeCallbacks(giveUp)
                handler.postDelayed(giveUp, 10 * 60_000L)
            }
            SNOOZE -> { for (a in ringing) Alarms.add(this, System.currentTimeMillis() + SNOOZE_MS, a.label); end() }
            else -> end()
        }
        return START_NOT_STICKY
    }

    private fun sound() {
        val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_ALARM) ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        player = MediaPlayer()
        runCatching {
            player!!.run {
                setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
                setDataSource(this@RingService, uri)
                isLooping = true
                setWakeMode(this@RingService, android.os.PowerManager.PARTIAL_WAKE_LOCK)
                prepare()
                start()
            }
        }
        // Also if there's no sound to play.
        getSystemService(VibratorManager::class.java).defaultVibrator.run {
            val pattern = VibrationEffect.createWaveform(longArrayOf(0, 600, 900), 0)
            if (android.os.Build.VERSION.SDK_INT >= 33) vibrate(pattern, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_ALARM)) else vibrate(pattern)
        }
    }

    private fun end() {
        handler.removeCallbacks(giveUp)
        player?.release()
        player = null
        getSystemService(VibratorManager::class.java).defaultVibrator.cancel()
        ringing.clear()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
    override fun onDestroy() { if (player != null) end(); super.onDestroy() }

    private fun text() = ringing.joinToString("\n") { it.label.ifEmpty { getString(R.string.alarm) } }
    private fun title() = ringing.joinToString(" · ") { it.clock(this) }

    private fun missed() {
        getSystemService(NotificationManager::class.java).notify(3, Notification.Builder(this, "alarm").setSmallIcon(R.drawable.bars_small)
            .setContentTitle(getString(R.string.missed, title())).setContentText(text()).setAutoCancel(true).setOnlyAlertOnce(true).build())
    }

    private fun notification(): Notification {
        // Silent channel: the sound is played here, on the alarm volume.
        val channel = NotificationChannel("alarm", getString(R.string.alarm), NotificationManager.IMPORTANCE_HIGH)
        channel.setSound(null, null)
        getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        fun service(name: String) = PendingIntent.getService(this, name.hashCode(), Intent(this, RingService::class.java).setAction(name), PendingIntent.FLAG_IMMUTABLE)
        val screen = PendingIntent.getActivity(this, 1, Intent(this, AlarmActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, "alarm")
            .setSmallIcon(R.drawable.bars_small).setContentTitle(title()).setContentText(text())
            .setCategory(Notification.CATEGORY_ALARM).setOngoing(true).setVisibility(Notification.VISIBILITY_PUBLIC)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(screen).setFullScreenIntent(screen, true).setDeleteIntent(service(STOP))
            .addAction(Notification.Action.Builder(null, getString(R.string.stop_alarm), service(STOP)).build())
            .addAction(Notification.Action.Builder(null, getString(R.string.snooze), service(SNOOZE)).build())
            .build()
    }
}

/** The whole screen while it rings, also over the lock screen. */
class AlarmActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private lateinit var time: TextView
    private lateinit var label: TextView
    private val watch = object : Runnable {
        override fun run() {
            if (RingService.ringing.isEmpty()) return finishAndRemoveTask()
            time.text = RingService.ringing.last().clock(this@AlarmActivity)
            label.text = RingService.ringing.joinToString("\n") { it.label.ifEmpty { getString(R.string.alarm) } }
            handler.postDelayed(this, 300)
        }
    }

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val d = resources.displayMetrics.density
        fun words(size: Float) = TextView(this).apply { textSize = size; setTextColor(getColor(R.color.ink)); gravity = Gravity.CENTER }
        fun button(title: Int, colour: Int, text: Int, action: String) = Button(this).apply {
            setText(title); isAllCaps = false; textSize = 22f; setTextColor(getColor(text)); stateListAnimator = null
            background = android.graphics.drawable.GradientDrawable().apply { setColor(getColor(colour)); cornerRadius = 40 * d; setStroke(d.toInt(), getColor(R.color.line)) }
            setOnClickListener { RingService.send(this@AlarmActivity, action); finishAndRemoveTask() }
        }
        time = words(76f)
        label = words(24f)
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER
            setPadding((28 * d).toInt(), 0, (28 * d).toInt(), 0); setBackgroundColor(getColor(R.color.paper))
        }
        fun add(v: android.view.View, h: Int, top: Int) = page.addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, h).apply { topMargin = (top * d).toInt() })
        add(time, ViewGroup.LayoutParams.WRAP_CONTENT, 0)
        add(label, ViewGroup.LayoutParams.WRAP_CONTENT, 8)
        add(button(R.string.stop_alarm, R.color.red, android.R.color.white, RingService.STOP), (88 * d).toInt(), 64)
        add(button(R.string.snooze, R.color.card, R.color.ink, RingService.SNOOZE), (72 * d).toInt(), 16)
        setContentView(page)
    }
    override fun onResume() { super.onResume(); handler.post(watch) }
    override fun onPause() { handler.removeCallbacks(watch); super.onPause() }
}

/**
 * Listens for alarms from your Mac, and from nobody else: only the address you typed in "My Mac", and only with the code.
 * `GET /alarms`, `POST /alarm {"at": ms, "label": ""}`, `DELETE /alarm?id=…`: all answer with the alarms that are set.
 */
class MacService : Service() {
    companion object {
        const val PORT = 7465
        /** Starts or stops it, as you chose. */
        fun update(c: Context) {
            val i = Intent(c, MacService::class.java)
            if (Store.macAlarms(c) && Uploader.isTailscale(Store.address(c))) runCatching { c.startForegroundService(i) } else c.stopService(i)
        }
    }
    private var server: ServerSocket? = null

    override fun onBind(i: Intent?) = null

    override fun onStartCommand(i: Intent?, flags: Int, id: Int): Int {
        // Lowest importance: folded away at the bottom, without sound or an icon at the top.
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel("mac", getString(R.string.mac_channel), NotificationManager.IMPORTANCE_MIN))
        startForeground(4, Notification.Builder(this, "mac").setSmallIcon(R.drawable.bars_small).setContentTitle(getString(R.string.mac_channel))
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)).build(),
            if (android.os.Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0)
        if (server == null) {
            listen()
            thread { Uploader.hello(applicationContext) }  // tells the Mac where this phone is
        }
        return START_STICKY
    }

    private fun listen() {
        val s = runCatching { ServerSocket(PORT, 8) }.getOrNull() ?: return stopSelf()
        server = s
        thread {
            while (!s.isClosed) {
                val link = runCatching { s.accept() }.getOrNull() ?: continue
                if (link.inetAddress.hostAddress?.removePrefix("::ffff:") != Store.address(this)) { link.close(); continue }
                thread { link.use { runCatching { serve(it) } } }
            }
        }
    }

    private fun serve(link: Socket) {
        link.soTimeout = 5_000
        val input = link.getInputStream()
        val head = StringBuilder()
        while (!head.endsWith("\r\n\r\n")) {
            val b = input.read()
            if (b < 0 || head.length > 8_000) return
            head.append(b.toChar())
        }
        val lines = head.lines()
        fun header(name: String) = lines.firstOrNull { it.startsWith("$name:", true) }?.substringAfter(":")?.trim()
        fun answer(code: Int, text: String) {
            val body = text.toByteArray()
            link.getOutputStream().run {
                write("HTTP/1.1 $code ${if (code == 200) "OK" else "No"}\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\nConnection: close\r\n\r\n".toByteArray())
                write(body); flush()
            }
        }
        val code = Store.code(this)
        if (code.isEmpty() || !MessageDigest.isEqual((header("Authorization") ?: "").toByteArray(), "Bearer $code".toByteArray())) return answer(403, "\"wrong code\"")
        val (method, path) = lines[0].split(" ").let { it[0] to (it.getOrNull(1) ?: "") }
        when {
            method == "GET" && path == "/alarms" -> {}
            method == "POST" && path == "/alarm" -> {
                val size = header("Content-Length")?.toIntOrNull() ?: 0
                if (size !in 1..4_000) return answer(400, "\"?\"")
                val body = ByteArray(size)
                var got = 0
                while (got < size) { val n = input.read(body, got, size - got); if (n < 0) return; got += n }
                val o = runCatching { JSONObject(String(body)) }.getOrNull() ?: return answer(400, "\"?\"")
                val at = o.optLong("at")
                if (at <= System.currentTimeMillis() || at > System.currentTimeMillis() + 370L * 86_400_000) return answer(400, "\"bad time\"")
                Alarms.add(this, at, o.optString("label").take(120))
            }
            method == "DELETE" && path.startsWith("/alarm?id=") -> if (Alarms.remove(this, path.substringAfter("id=")) == null) return answer(404, "\"no such alarm\"")
            else -> return answer(404, "\"?\"")
        }
        answer(200, Alarms.json(this))
    }

    override fun onDestroy() { runCatching { server?.close() }; server = null; super.onDestroy() }
}
