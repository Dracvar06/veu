package io.github.dracvar06.veu

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/** Sends recordings to Veu on your Mac (PhoneInbox.swift), and to nowhere else: only a Tailscale address is accepted. */
object Uploader {
    enum class Result { OK, NO_MAC, WRONG_CODE, BAD_ADDRESS, FAILED }
    private const val PORT = 7464
    /** The one being sent right now. */
    @Volatile var sending: Long? = null; private set

    fun isTailscale(a: String): Boolean {
        val n = a.split(".").map { it.toIntOrNull() ?: return false }
        return n.size == 4 && n.all { it in 0..255 } && n[0] == 100 && n[1] in 64..127
    }

    private fun open(c: Context, path: String): HttpURLConnection =
        (URL("http://${Store.address(c)}:$PORT$path").openConnection() as HttpURLConnection).apply {
            connectTimeout = 8_000
            readTimeout = 60_000
            instanceFollowRedirects = false
            setRequestProperty("Authorization", "Bearer " + Store.code(c))
            setRequestProperty("X-Veu-Alarms", if (Store.macAlarms(c)) "1" else "0")  // whether the Mac may send alarms back
        }

    private fun result(code: Int) = when (code) { 200 -> Result.OK; 403 -> Result.WRONG_CODE; else -> Result.FAILED }

    fun hello(c: Context): Result {
        if (!isTailscale(Store.address(c))) return Result.BAD_ADDRESS
        return try { open(c, "/hello").run { val r = result(responseCode); disconnect(); r } } catch (e: Exception) { Result.NO_MAC }
    }

    /** One at a time, so the same recording never goes twice at once. Call it off the main thread. */
    @Synchronized fun send(c: Context, r: Recording): Result {
        if (!isTailscale(Store.address(c))) return Result.BAD_ADDRESS
        if (!r.file.exists()) return Result.FAILED
        sending = r.started
        try {
            val link = open(c, "/recording?started=${r.started}")
            link.requestMethod = "PUT"
            link.doOutput = true
            link.setFixedLengthStreamingMode(r.file.length())
            try { link.connect() } catch (e: Exception) { return Result.NO_MAC }
            r.file.inputStream().use { from -> link.outputStream.use { from.copyTo(it, 65_536) } }
            val answer = result(link.responseCode)
            link.disconnect()
            if (answer == Result.OK) r.sent = true  // only once the Mac says it has all of it
            return answer
        } catch (e: Exception) {
            return Result.FAILED
        } finally {
            sending = null
        }
    }
}

/** Sends what's waiting when there's Wi-Fi, and tries again later while the Mac is asleep. */
class SendJob : JobService() {
    companion object {
        fun schedule(c: Context) {
            if (!Store.auto(c) || !Uploader.isTailscale(Store.address(c)) || Store.waiting(c).isEmpty()) return
            c.getSystemService(JobScheduler::class.java).schedule(JobInfo.Builder(1, ComponentName(c, SendJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED)
                .setBackoffCriteria(5 * 60_000L, JobInfo.BACKOFF_POLICY_LINEAR)
                .setPersisted(true).build())
        }
    }
    @Volatile private var stopped = false

    override fun onStartJob(p: JobParameters): Boolean {
        stopped = false
        thread {
            var again = false
            for (r in Store.waiting(this)) {
                if (stopped) return@thread
                if (Uploader.send(this, r) != Uploader.Result.OK) { again = true; break }
            }
            if (!stopped) jobFinished(p, again)
        }
        return true
    }

    override fun onStopJob(p: JobParameters): Boolean { stopped = true; return true }
}
