package io.github.dracvar06.veu

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import kotlin.concurrent.thread
import kotlin.math.sqrt

/**
 * Whisper on the phone (optional): the same speech-to-text Veu uses on the Mac (large-v3-turbo, shrunk to 575 MB),
 * running on the phone itself. Better than Android's speech recognition in Catalan, and nothing leaves the phone.
 * Until the model is downloaded, Ask uses Android's speech recognition.
 */
object Whisper {
    const val SIZE = 574_041_195L
    private const val SHA256 = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    private const val URL_MODEL = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin"
    const val RATE = 16000

    private val native by lazy { runCatching { System.loadLibrary("veuwhisper"); true }.getOrDefault(false) }
    private external fun load(path: String): Long
    private external fun free(ctx: Long)
    private external fun transcribe(ctx: Long, audio: FloatArray, language: String, prompt: String?, threads: Int): String

    private fun dir(c: Context) = File(c.filesDir, "whisper").apply { mkdirs() }
    fun model(c: Context) = File(dir(c), "ggml-large-v3-turbo-q5_0.bin")
    fun ready(c: Context) = native && model(c).length() == SIZE

    /** Your own words and names (one per line), so Whisper spells them right. Optional, kept only on the phone. */
    private fun words(c: Context) = runCatching { File(dir(c), "words.txt").readLines() }.getOrDefault(emptyList())
        .map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }.take(60).joinToString(", ")

    private var ctx = 0L
    private val work = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** Loads the model in the background (about a second), so the first question doesn't wait for it. */
    fun warm(c: Context) { if (ready(c)) work.execute { context(c) } }
    @Synchronized private fun context(c: Context): Long {
        if (ctx == 0L && ready(c)) ctx = load(model(c).path)
        return ctx
    }
    fun release() = work.execute { synchronized(this) { if (ctx != 0L) { free(ctx); ctx = 0L } } }

    /** Turns one piece of speech into text, in order, off the main thread. */
    fun text(c: Context, audio: FloatArray, language: String, before: String, done: (String) -> Unit) = work.execute {
        val t = System.currentTimeMillis()
        val h = context(c)
        val prompt = listOf(words(c), before.takeLast(200)).filter { it.isNotBlank() }.joinToString(". ").ifBlank { null }
        val threads = (Runtime.getRuntime().availableProcessors() - 2).coerceIn(2, 6)
        val out = if (h == 0L) "" else transcribe(h, audio, language, prompt, threads).trim()
        Log.i("Veu", "whisper: ${audio.size / RATE} s of speech in ${System.currentTimeMillis() - t} ms")
        main.post { done(out) }
    }

    // Download

    @Volatile var downloading = false; private set

    /** Downloads the model (resumes if it was cut off) and checks it. progress: 0..1; done: null when it worked. */
    fun download(c: Context, progress: (Float) -> Unit, done: (String?) -> Unit) {
        if (downloading) return
        downloading = true
        thread {
            val part = File(dir(c), "model.part")
            val error = runCatching {
                val have = part.length()
                val conn = (URL(URL_MODEL).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 15_000; readTimeout = 30_000
                    if (have > 0) setRequestProperty("Range", "bytes=$have-")
                }
                val append = conn.responseCode == 206
                if (conn.responseCode !in listOf(200, 206)) error("HTTP ${conn.responseCode}")
                var got = if (append) have else 0L
                var shown = 0L
                conn.inputStream.use { input ->
                    java.io.FileOutputStream(part, append).use { out ->
                        val buf = ByteArray(1 shl 16)
                        while (true) {
                            val n = input.read(buf); if (n < 0) break
                            out.write(buf, 0, n); got += n
                            if (got - shown > 4_000_000) { shown = got; val f = got.toFloat() / SIZE; main.post { progress(f) } }
                        }
                    }
                }
                if (part.length() != SIZE) error("incomplete")
                val sha = MessageDigest.getInstance("SHA-256").let { md ->
                    part.inputStream().use { s -> val b = ByteArray(1 shl 16); while (true) { val n = s.read(b); if (n < 0) break; md.update(b, 0, n) } }
                    md.digest().joinToString("") { "%02x".format(it) }
                }
                if (sha != SHA256) { part.delete(); error("damaged") }
                if (!part.renameTo(model(c))) error("couldn't save")
            }.exceptionOrNull()
            downloading = false
            main.post { done(error?.message) }
        }
    }

    fun delete(c: Context) { release(); work.execute { model(c).delete(); File(dir(c), "model.part").delete() } }
}

/**
 * Records while you talk; Whisper writes it down when you let go (long talks in pieces, at pauses).
 * Never stops by itself: only [finish] ends it.
 */
class WhisperRecorder(private val c: Context, private val language: String,
                      private val shown: (String) -> Unit, private val done: (String) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var running = true
    private val pieces = mutableListOf<String>()   // texts, in order (main thread)
    private var sent = 0                           // pieces handed to Whisper
    private var back = 0                           // pieces written down
    private var finished = false
    @Volatile private var cancelled = false

    @SuppressLint("MissingPermission")  // asked for before this starts
    fun start() = thread(name = "veu-whisper-mic") {
        val size = maxOf(AudioRecord.getMinBufferSize(Whisper.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), Whisper.RATE)
        val rec = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, Whisper.RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, size)
        val block = ShortArray(Whisper.RATE / 10)          // 100 ms
        val piece = ArrayList<Float>(Whisper.RATE * 30)
        var floor = 0.01f; var quiet = 0; var spoke = false
        // Test only (debug builds): files/whisper/fake-mic.wav (16 kHz mono) is heard instead of the microphone, in real time.
        val fake = File(c.filesDir, "whisper/fake-mic.wav").takeIf { it.exists() && (c.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE) != 0 }
            ?.readBytes()?.let { java.nio.ByteBuffer.wrap(it, 44, it.size - 44).order(java.nio.ByteOrder.LITTLE_ENDIAN).asShortBuffer() }
        if (fake == null) rec.startRecording()
        while (running) {
            val n = if (fake == null) rec.read(block, 0, block.size)
                else { Thread.sleep(100); val k = minOf(block.size, fake.remaining()); if (k == 0) block.fill(0) else fake.get(block, 0, k); block.size }
            if (n <= 0) continue
            var sum = 0.0
            for (i in 0 until n) { val v = block[i] / 32768f; piece.add(v); sum += v * v }
            val rms = sqrt(sum / n).toFloat()
            floor = if (rms < floor) rms else floor * 0.995f + rms * 0.005f   // background noise, slowly
            val speech = rms > maxOf(0.012f, floor * 3f)
            if (speech) { spoke = true; quiet = 0 } else quiet++
            val seconds = piece.size / Whisper.RATE
            // Only long talks are cut (at a 1 s pause after 20 s, or at 28 s): every cut loses words around it (tried
            // Dec 10: cut at 3 s and at 8 s, Whisper dropped "d'Israel"). A whole question in one go is as good as the Mac.
            if ((seconds >= 20 && quiet >= 10 && spoke) || seconds >= 28) {
                hand(piece.toFloatArray(), spoke); piece.clear(); spoke = false; quiet = 0
            }
        }
        if (fake == null) rec.stop(); rec.release()
        hand(piece.toFloatArray(), spoke)
        main.post { finished = true; maybeDone() }
    }

    private fun hand(audio: FloatArray, spoke: Boolean) {
        if (!spoke || audio.size < Whisper.RATE / 3) return   // only silence: Whisper would invent a "Gràcies."
        main.post {
            val i = sent++
            pieces.add("")
            Whisper.text(c, audio, language, pieces.take(i).joinToString(" ")) { t ->
                pieces[i] = t; back++
                shown(pieces.filter { it.isNotBlank() }.joinToString(" "))
                maybeDone()
            }
        }
    }

    private fun maybeDone() { if (!cancelled && finished && back == sent) done(pieces.filter { it.isNotBlank() }.joinToString(" ").trim()) }

    /** Stop listening; [done] comes once the last piece is written down. */
    fun finish() { running = false }
    /** Stop and throw it away. */
    fun cancel() { cancelled = true; running = false }
}
