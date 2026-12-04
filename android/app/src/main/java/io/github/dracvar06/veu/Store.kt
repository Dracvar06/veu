package io.github.dracvar06.veu

import android.content.Context
import java.io.File

/** One recording: `<start in ms>.aac` in the app's own folder, with small files next to it for its length and whether the Mac has it. */
class Recording(val file: File) {
    val started: Long = file.nameWithoutExtension.toLong()
    private fun beside(ext: String) = File(file.parentFile, "$started.$ext")
    var length: Long
        get() = runCatching { beside("ms").readText().toLong() }.getOrDefault(0)
        set(v) = beside("ms").writeText(v.toString())
    var sent: Boolean
        get() = beside("sent").exists()
        set(v) { if (v) beside("sent").createNewFile() else beside("sent").delete() }
    fun delete() { for (f in listOf(file, beside("ms"), beside("sent"))) f.delete() }
}

object Store {
    fun folder(c: Context) = File(c.filesDir, "recordings").apply { mkdirs() }
    fun all(c: Context): List<Recording> = folder(c).listFiles { f -> f.extension == "aac" && f.nameWithoutExtension.toLongOrNull() != null && f.length() > 0 }
        .orEmpty().map(::Recording).sortedByDescending { it.started }
    /** Finished ones that the Mac doesn't have. */
    fun waiting(c: Context) = all(c).filter { !it.sent && it.started != RecordService.current?.started && it.file.length() > 1000 }

    private fun prefs(c: Context) = c.getSharedPreferences("veu", Context.MODE_PRIVATE)
    fun address(c: Context) = prefs(c).getString("address", "")!!
    fun code(c: Context) = prefs(c).getString("code", "")!!
    fun auto(c: Context) = prefs(c).getBoolean("auto", true)
    /** Veu on the Mac may set alarms here. */
    fun macAlarms(c: Context) = prefs(c).getBoolean("macAlarms", false)
    fun save(c: Context, address: String, code: String, auto: Boolean, macAlarms: Boolean) =
        prefs(c).edit().putString("address", address.trim()).putString("code", code.trim().uppercase()).putBoolean("auto", auto).putBoolean("macAlarms", macAlarms).apply()
}
