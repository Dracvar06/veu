package io.github.dracvar06.veu

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.widget.Toast
import java.io.File

/** Records in the background, with a notification to pause and stop. */
class RecordService : Service() {
    companion object {
        const val START = "start"; const val PAUSE = "pause"; const val RESUME = "resume"; const val STOP = "stop"
        var current: Recording? = null; private set
        var paused = false; private set
        private var recorder: MediaRecorder? = null
        private var before = 0L       // ms recorded until the last pause
        private var since = 0L        // when it went on
        val elapsed get() = before + if (current != null && !paused) SystemClock.elapsedRealtime() - since else 0
        /** The loudest moment since the last time you asked, 0..1. */
        fun level(): Float = if (paused) 0f else runCatching { (recorder?.maxAmplitude ?: 0) / 32767f }.getOrDefault(0f)

        fun send(c: Context, action: String) {
            val i = Intent(c, RecordService::class.java).setAction(action)
            if (action == START) c.startForegroundService(i) else c.startService(i)
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private val handler = Handler(Looper.getMainLooper())
    private val keepLength = object : Runnable {
        override fun run() {
            current?.length = elapsed
            // Stop while there's still room to save, not when it's too late.
            if (filesDir.usableSpace < 100_000_000) { say(R.string.space); return finish() }
            handler.postDelayed(this, 10_000)
        }
    }

    override fun onBind(i: Intent?) = null

    override fun onStartCommand(i: Intent?, flags: Int, id: Int): Int {
        when (i?.action) {
            START -> if (current == null) begin()
            PAUSE -> if (current != null && !paused) { before = elapsed; paused = true; runCatching { recorder?.pause() }; note() }
            RESUME -> if (current != null && paused) { runCatching { recorder?.resume() }; since = SystemClock.elapsedRealtime(); paused = false; note() }
            STOP -> finish()
            else -> if (current == null) stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun begin() {
        startForeground(1, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        val file = File(Store.folder(this), "${System.currentTimeMillis()}.aac")
        val r = MediaRecorder(this)
        try {
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            // A plain stream: whatever is on disk plays, even if the phone dies in the middle. (An .m4a would be lost.)
            r.setOutputFormat(MediaRecorder.OutputFormat.AAC_ADTS)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioChannels(1)
            r.setAudioSamplingRate(48_000)
            r.setAudioEncodingBitRate(96_000)
            r.setOutputFile(file)
            r.setOnErrorListener { _, _, _ -> finish() }
            r.prepare()
            r.start()
        } catch (e: Exception) {
            r.release()
            file.delete()
            say(R.string.mic_failed)
            stopForeground(STOP_FOREGROUND_REMOVE)
            return stopSelf()
        }
        recorder = r
        before = 0; since = SystemClock.elapsedRealtime(); paused = false
        current = Recording(file)
        wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "veu:recording").apply { acquire(12 * 3600_000L) }
        handler.postDelayed(keepLength, 10_000)
        note()
    }

    private fun finish() {
        val done = current ?: return stopSelf()
        handler.removeCallbacks(keepLength)
        done.length = elapsed
        runCatching { recorder?.stop() }
        recorder?.release()
        recorder = null
        current = null
        paused = false
        wake?.let { if (it.isHeld) it.release() }
        if (done.file.length() < 1000) done.delete() else SendJob.schedule(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /** Swiping the app away keeps recording; if Android ends the service, what's recorded is kept. */
    override fun onDestroy() { if (current != null) finish(); super.onDestroy() }

    private fun say(text: Int) = Toast.makeText(this, text, Toast.LENGTH_LONG).show()
    private fun note() = getSystemService(NotificationManager::class.java).notify(1, notification())

    private fun notification(): Notification {
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel("recording", getString(R.string.channel), NotificationManager.IMPORTANCE_LOW))
        fun action(name: String, title: Int) = Notification.Action.Builder(null, getString(title), PendingIntent.getService(
            this, name.hashCode(), Intent(this, RecordService::class.java).setAction(name), PendingIntent.FLAG_IMMUTABLE)).build()
        return Notification.Builder(this, "recording")
            .setSmallIcon(R.drawable.bars_small)
            .setContentTitle(getString(if (paused) R.string.paused else R.string.recording))
            .setOngoing(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setUsesChronometer(!paused).setShowWhen(!paused).setWhen(System.currentTimeMillis() - elapsed)
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .addAction(if (paused) action(RESUME, R.string.resume) else action(PAUSE, R.string.pause))
            .addAction(action(STOP, R.string.stop))
            .build()
    }
}
