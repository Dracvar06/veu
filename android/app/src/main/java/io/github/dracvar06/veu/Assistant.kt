package io.github.dracvar06.veu

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/** Something your assistant waits for your yes to, with what you answered. */
data class Approval(
    val id: Int, val what: String, val detail: String, val why: String, val after: String,
    val canAlways: Boolean, val alwaysLabel: String, var outcome: String = "", var sending: Boolean = false,
) {
    fun json(): JSONObject = JSONObject().put("id", id).put("what", what).put("detail", detail).put("why", why).put("after", after)
        .put("can_always", canAlways).put("always_label", alwaysLabel).put("outcome", outcome)

    companion object {
        fun from(o: JSONObject) = Approval(o.getInt("id"), o.optString("what"), o.optString("detail"), o.optString("why"),
            o.optString("after"), o.optBoolean("can_always"), o.optString("always_label"), o.optString("outcome"))
        fun list(a: JSONArray?) = (0 until (a?.length() ?: 0)).mapNotNull { runCatching { from(a!!.getJSONObject(it)) }.getOrNull() }
    }
}

/** One question and its answer. `note`: said under the answer when it isn't one (couldn't reach the assistant…). */
data class Turn(val question: String, var answer: String = "", val approvals: MutableList<Approval> = mutableListOf(), var failed: Boolean = false) {
    fun json(): JSONObject = JSONObject().put("question", question).put("answer", answer).put("failed", failed)
        .put("approvals", JSONArray(approvals.map { it.json() }))
    companion object {
        fun from(o: JSONObject) = Turn(o.getString("question"), o.optString("answer"),
            Approval.list(o.optJSONArray("approvals")).toMutableList(), o.optBoolean("failed"))
    }
}

/**
 * Your own assistant (optional, off until you set it): the same contract as Veu on the Mac (see the README).
 * `POST <address>` {text, said, earlier} → {reply, approvals}; `POST <address without its last part>/approve` {id, answer, yes} → {reply}.
 * The key stays in this app's private storage (no backups).
 */
object Assistant {
    private fun prefs(c: Context) = c.getSharedPreferences("veu", Context.MODE_PRIVATE)
    fun name(c: Context) = prefs(c).getString("assistantName", "")!!.ifEmpty { "Assistant" }
    fun address(c: Context) = prefs(c).getString("assistantAddress", "")!!
    private fun key(c: Context) = prefs(c).getString("assistantKey", "")!!
    fun hasKey(c: Context) = key(c).isNotEmpty()
    fun isSet(c: Context) = address(c).isNotEmpty() && hasKey(c)
    /** An empty key keeps the one there is. */
    fun save(c: Context, name: String, address: String, key: String) = prefs(c).edit().putString("assistantName", name.trim())
        .putString("assistantAddress", address.trim()).apply { if (key.isNotBlank()) putString("assistantKey", key.trim()) }.apply()

    /** Only Tailscale addresses over http (Tailscale encrypts the way), anything else over https. */
    fun allowed(address: String): Boolean {
        val url = runCatching { URL(address) }.getOrNull() ?: return false
        // 127.0.0.1 is this phone itself (for testing with `adb reverse`): nothing leaves the phone that way.
        return url.protocol == "https" || (url.protocol == "http" && (Uploader.isTailscale(url.host) || url.host == "127.0.0.1"))
    }

    sealed class Answer {
        data class Reply(val text: String, val approvals: List<Approval>) : Answer()
        data class Failed(val why: Int) : Answer()
    }

    private fun post(c: Context, url: String, body: JSONObject, seconds: Int): Pair<Int, JSONObject?> = runCatching {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"; doOutput = true; connectTimeout = 8000; readTimeout = seconds * 1000
            setRequestProperty("Content-Type", "application/json")
            setRequestProperty("Authorization", "Bearer " + key(c))
        }
        val bytes = body.toString().toByteArray()
        conn.setFixedLengthStreamingMode(bytes.size)  // a length, not chunks: small servers (Python's) can't read chunks
        conn.outputStream.use { it.write(bytes) }
        val code = conn.responseCode
        val json = if (code == 200) runCatching { JSONObject(conn.inputStream.bufferedReader().readText()) }.getOrNull() else null
        conn.disconnect()
        code to json
    }.getOrElse { android.util.Log.w("Veu", "assistant: ${it.javaClass.simpleName}"); 0 to null }

    /** Off the main thread. `earlier`: the last turns, so "write that draft" can be understood. */
    fun ask(c: Context, said: String, earlier: List<Turn>): Answer {
        val address = address(c)
        if (!allowed(address)) return Answer.Failed(R.string.ask_bad_address)
        val before = JSONArray(earlier.filter { !it.failed }.takeLast(6).map { t ->
            // What the assistant said after your Accept, Change or Deny is part of it too ("Què hi canvio?").
            val said = (listOf(t.answer) + t.approvals.map { it.outcome }.filter { it.isNotEmpty() }).joinToString("\n\n")
            JSONObject().put("user", t.question.take(800)).put("veu", said.take(800))
        })
        val body = JSONObject().put("text", said).put("said", said)
        if (before.length() > 0) body.put("earlier", before)
        val (code, json) = post(c, address, body, 90)  // changing a plan can take half a minute
        val reply = json?.optString("reply").orEmpty()
        return when {
            code == 200 && reply.isNotEmpty() -> Answer.Reply(reply, Approval.list(json?.optJSONArray("approvals")))
            code == 401 || code == 403 -> Answer.Failed(R.string.ask_wrong_key)
            else -> Answer.Failed(R.string.ask_unreachable)
        }
    }

    /** Your answer to something it asked about: "yes", "no", "edit" (change it first) or "always". The reply, or null. */
    fun approve(c: Context, id: Int, answer: String): String? {
        val base = address(c).trimEnd('/').substringBeforeLast('/')
        val body = JSONObject().put("id", id).put("answer", answer)
        if (answer == "yes" || answer == "no") body.put("yes", answer == "yes")
        val (code, json) = post(c, "$base/approve", body, 60)
        return json?.optString("reply")?.takeIf { code == 200 && it.isNotEmpty() }
    }

    /** The conversation on screen, kept until you start a new one. */
    private fun file(c: Context) = File(c.filesDir, "conversation.json")
    fun load(c: Context): MutableList<Turn> = runCatching {
        val a = JSONArray(file(c).readText()); (0 until a.length()).map { Turn.from(a.getJSONObject(it)) }.toMutableList()
    }.getOrDefault(mutableListOf())
    fun store(c: Context, turns: List<Turn>) { runCatching { file(c).writeText(JSONArray(turns.map { it.json() }).toString()) } }
}
