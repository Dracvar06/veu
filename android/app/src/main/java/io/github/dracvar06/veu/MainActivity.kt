package io.github.dracvar06.veu

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.content.res.ColorStateList
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import kotlin.concurrent.thread

class MainActivity : Activity() {
    private lateinit var clock: TextView
    private lateinit var state: TextView
    private lateinit var bars: Bars
    private lateinit var main: Button
    private lateinit var pause: Button
    private lateinit var list: LinearLayout
    private lateinit var ask: Button
    private var shown = ""
    private val handler = Handler(Looper.getMainLooper())
    private val tick = object : Runnable { override fun run() { refresh(); handler.postDelayed(this, 100) } }

    private fun dp(x: Int) = (x * resources.displayMetrics.density).toInt()
    private fun text(t: String, size: Float, colour: Int = R.color.ink, bold: Boolean = false) = TextView(this).apply {
        text = t; textSize = size; setTextColor(getColor(colour)); if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }
    private fun shape(colour: Int, radius: Int, stroke: Boolean = false) = GradientDrawable().apply {
        setColor(getColor(colour)); cornerRadius = dp(radius).toFloat(); if (stroke) setStroke(dp(1), getColor(R.color.line))
    }
    private fun button(title: String, filled: Boolean, tap: () -> Unit) = Button(this).apply {
        text = title; isAllCaps = false; textSize = 16f; stateListAnimator = null
        setTextColor(getColor(if (filled) android.R.color.white else R.color.ink))
        background = RippleDrawable(ColorStateList.valueOf(0x33888888), shape(if (filled) R.color.red else R.color.card, 28, !filled), null)
        minHeight = dp(48); minimumHeight = dp(48); setPadding(dp(20), 0, dp(20), 0)
        setOnClickListener { tap() }
    }
    private fun row(w: Int, h: Int, top: Int = 0) = LinearLayout.LayoutParams(w, h).apply { topMargin = dp(top) }
    private val wide = LinearLayout.LayoutParams.MATCH_PARENT
    private val fit = LinearLayout.LayoutParams.WRAP_CONTENT

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        val page = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL }
        val top = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        top.addView(text("Veu", 26f, bold = true), LinearLayout.LayoutParams(0, fit, 1f))
        top.addView(button(getString(R.string.mac), false) { macSettings() })
        page.addView(top, row(wide, fit))
        // Your own assistant (optional, shown once it's set in My Mac). When it's set, the app opens on it (Eloi asks it
        // more often than he records), and this screen is for lectures.
        ask = button("", false) { startActivity(android.content.Intent(this, AskActivity::class.java)) }
            .apply { textSize = 17f; setTextColor(getColor(R.color.red)) }
        page.addView(ask, row(wide, dp(52), 16))

        bars = Bars(this)
        page.addView(bars, row(wide, dp(96), 36))
        clock = text("", 52f).apply { typeface = Typeface.create("sans-serif-light", Typeface.NORMAL); fontFeatureSettings = "tnum" }
        page.addView(clock, row(fit, fit, 8))
        state = text("", 16f, R.color.soft).apply { gravity = Gravity.CENTER }
        page.addView(state, row(fit, fit))
        main = button("", true) {
            if (RecordService.current == null) begin() else RecordService.send(this, RecordService.STOP)
        }.apply { textSize = 19f; minHeight = dp(68); minimumHeight = dp(68) }
        page.addView(main, row(wide, dp(68), 24))
        pause = button("", false) { RecordService.send(this, if (RecordService.paused) RecordService.RESUME else RecordService.PAUSE) }
        page.addView(pause, row(wide, dp(52), 10))
        page.addView(text(getString(R.string.consent), 14f, R.color.soft), row(fit, fit, 14))
        list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        page.addView(list, row(wide, fit, 28))

        val scroll = ScrollView(this).apply { addView(page); isVerticalScrollBarEnabled = false }
        scroll.setOnApplyWindowInsetsListener { _, w ->
            val i = w.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            page.setPadding(i.left + dp(22), i.top + dp(16), i.right + dp(22), i.bottom + dp(24))
            w
        }
        setContentView(scroll)
        if (b == null) openAsk(intent)
    }

    override fun onNewIntent(i: android.content.Intent) { super.onNewIntent(i); openAsk(i) }

    /** Opened from the app icon, with an assistant set and no lecture recording: go straight to asking. */
    private fun openAsk(i: android.content.Intent?) {
        if (i?.action != android.content.Intent.ACTION_MAIN || i.hasCategory(android.content.Intent.CATEGORY_LAUNCHER) != true) return
        if (!Assistant.isSet(this) || RecordService.current != null) return
        startActivity(android.content.Intent(this, AskActivity::class.java))
        @Suppress("DEPRECATION") overridePendingTransition(0, 0)
    }

    override fun onResume() { super.onResume(); shown = ""; showAsk(); handler.post(tick); SendJob.schedule(this); MacService.update(this) }
    override fun onPause() { handler.removeCallbacks(tick); super.onPause() }

    private fun showAsk() {
        ask.visibility = if (Assistant.isSet(this)) View.VISIBLE else View.GONE
        ask.text = getString(R.string.ask_button, Assistant.name(this))
    }

    private fun begin() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) RecordService.send(this, RecordService.START)
        else requestPermissions(buildList {
            add(Manifest.permission.RECORD_AUDIO)
            if (android.os.Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }.toTypedArray(), 1)
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<String>, results: IntArray) {
        if (code != 1) return
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) RecordService.send(this, RecordService.START)
        else say(getString(R.string.mic_needed))
    }

    private fun say(t: String) = Toast.makeText(this, t, Toast.LENGTH_LONG).show()
    private fun time(ms: Long): String {
        val s = ms / 1000
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%02d:%02d".format(s / 60, s % 60)
    }

    private fun refresh() {
        val on = RecordService.current != null
        clock.text = time(RecordService.elapsed.takeIf { on } ?: 0)
        state.setText(if (!on) R.string.ready else if (RecordService.paused) R.string.paused else R.string.recording)
        main.setText(if (on) R.string.stop else R.string.start)
        pause.visibility = if (on) View.VISIBLE else View.INVISIBLE
        pause.setText(if (RecordService.paused) R.string.resume else R.string.pause)
        bars.add(if (on) RecordService.level() else 0f, on)
        // The list only changes when something in it did.
        val all = Store.all(this).filter { it.started != RecordService.current?.started }
        val alarms = Alarms.all(this)
        val now = all.joinToString { "${it.started}${it.sent}" } + Uploader.sending + alarms.joinToString { it.id }
        if (now == shown) return
        shown = now
        list.removeAllViews()
        for (a in alarms) list.addView(card(a), row(wide, fit, 10))
        if (all.isEmpty()) list.addView(text(getString(R.string.none), 15f, R.color.soft).apply { gravity = Gravity.CENTER }, row(wide, fit))
        for (r in all) list.addView(card(r), row(wide, fit, 10))
    }

    private fun card(a: Alarm) = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        background = shape(R.color.card, 18, true)
        setPadding(dp(18), dp(12), dp(10), dp(12))
        val words = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val day = if (DateUtils.isToday(a.at)) "" else DateUtils.formatDateTime(context, a.at, DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_ALL) + ", "
        words.addView(text("⏰ $day${a.clock(context)}", 17f, bold = true))
        if (a.label.isNotEmpty()) words.addView(text(a.label, 15f, R.color.soft))
        addView(words, LinearLayout.LayoutParams(0, fit, 1f))
        addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply {
            setText(R.string.cancel_alarm); isAllCaps = false; textSize = 15f; setTextColor(getColor(R.color.red))
            setOnClickListener { Alarms.remove(context, a.id) }
        })
    }

    /** What Android wants you to allow before an alarm can be trusted. */
    private fun askForAlarms() {
        if (android.os.Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2)
        // Otherwise the Mac can't reach a phone that has been lying still for a while.
        if (!getSystemService(android.os.PowerManager::class.java).isIgnoringBatteryOptimizations(packageName))
            runCatching { startActivity(android.content.Intent(android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, android.net.Uri.parse("package:$packageName"))) }
    }

    private fun card(r: Recording) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = shape(R.color.card, 18, true)
        setPadding(dp(18), dp(14), dp(10), dp(8))
        addView(text(DateUtils.formatDateTime(context, r.started,
            DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_ABBREV_ALL), 17f, bold = true))
        val where = if (Uploader.sending == r.started) R.string.sending else if (r.sent) R.string.on_mac else R.string.on_phone
        addView(text("${time(r.length)} · ${getString(where)}", 15f, R.color.soft))
        val actions = LinearLayout(context).apply { gravity = Gravity.END }
        fun small(title: Int, tap: () -> Unit) = actions.addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply {
            setText(title); isAllCaps = false; textSize = 15f; setTextColor(getColor(R.color.red)); minWidth = 0; minimumWidth = 0
            setPadding(dp(12), 0, dp(12), 0); setOnClickListener { tap() }
        })
        small(R.string.delete) { confirmDelete(r) }
        small(if (r.sent) R.string.send_again else R.string.send) { sendNow(r) }
        addView(actions, row(wide, dp(48)))
    }

    private fun confirmDelete(r: Recording) {
        AlertDialog.Builder(this).setTitle(R.string.delete_ask).setMessage(if (r.sent) R.string.delete_sent else R.string.delete_unsent)
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.delete) { _, _ -> r.delete(); shown = "" }.show()
    }

    private fun message(r: Uploader.Result) = getString(when (r) {
        Uploader.Result.OK -> R.string.found
        Uploader.Result.NO_MAC -> R.string.no_mac
        Uploader.Result.WRONG_CODE -> R.string.wrong_code
        Uploader.Result.BAD_ADDRESS -> R.string.bad_address
        Uploader.Result.FAILED -> R.string.failed
    })

    private fun sendNow(r: Recording) {
        if (Store.address(this).isEmpty()) return macSettings()
        val app = applicationContext
        thread {
            val result = Uploader.send(app, r)
            runOnUiThread { shown = ""; if (result != Uploader.Result.OK) say(message(result)) }
        }
    }

    private fun macSettings() {
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(24), dp(8), dp(24), 0) }
        box.addView(text(getString(R.string.mac_help), 15f, R.color.soft))
        val address = EditText(this).apply { setHint(R.string.address); setText(Store.address(context)); inputType = InputType.TYPE_CLASS_PHONE; setSingleLine() }
        val code = EditText(this).apply {
            setHint(R.string.code); setText(Store.code(context)); setSingleLine()
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        }
        val auto = CheckBox(this).apply { setText(R.string.auto); isChecked = Store.auto(context) }
        val alarms = CheckBox(this).apply { setText(R.string.mac_alarms); isChecked = Store.macAlarms(context) }
        val answer = text("", 15f, bold = true)
        for (v in listOf(address, code, auto, alarms, answer)) box.addView(v, row(wide, fit, 8))
        // Your own assistant, asked from the phone straight away (not through the Mac).
        box.addView(text(getString(R.string.assistant_title), 17f, bold = true), row(wide, fit, 20))
        box.addView(text(getString(R.string.assistant_help), 14f, R.color.soft), row(wide, fit, 4))
        val helperName = EditText(this).apply { setHint(R.string.assistant_name); setText(context.getSharedPreferences("veu", MODE_PRIVATE).getString("assistantName", "")); setSingleLine() }
        val helperAddress = EditText(this).apply {
            setHint(R.string.assistant_address); setText(Assistant.address(context)); setSingleLine()
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        }
        val helperKey = EditText(this).apply {
            setHint(if (Assistant.hasKey(context)) R.string.assistant_key_kept else R.string.assistant_key); setSingleLine()
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
        }
        for (v in listOf(helperName, helperAddress, helperKey)) box.addView(v, row(wide, fit, 8))
        val dialog = AlertDialog.Builder(this).setTitle(R.string.mac).setView(ScrollView(this).apply { addView(box) })
            .setNegativeButton(R.string.cancel, null).setPositiveButton(R.string.save, null).create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener {
                Store.save(this, address.text.toString(), code.text.toString(), auto.isChecked, alarms.isChecked)
                val helper = helperAddress.text.toString().trim()
                if (helper.isNotEmpty() && !Assistant.allowed(helper)) { answer.setText(R.string.ask_bad_address); return@setOnClickListener }
                Assistant.save(this, helperName.text.toString(), helper, helperKey.text.toString())
                showAsk()
                MacService.update(this)
                if (alarms.isChecked) askForAlarms()
                answer.text = "…"
                val app = applicationContext
                thread { val r = Uploader.hello(app); runOnUiThread { answer.text = message(r); if (r == Uploader.Result.OK) SendJob.schedule(app) } }
            }
        }
        dialog.show()
    }

    /** The last few seconds of sound, as the bars of Veu's icon. */
    class Bars(c: Context) : View(c) {
        private val heights = ArrayDeque<Float>()
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap = Paint.Cap.ROUND }
        init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
        fun add(level: Float, on: Boolean) {
            if (!on && heights.all { it == 0f } && heights.size >= 31) return
            heights.addLast(if (on) kotlin.math.sqrt(level) else 0f)
            while (heights.size > 31) heights.removeFirst()
            paint.color = context.getColor(if (on) R.color.red else R.color.yellow)
            invalidate()
        }
        override fun onDraw(canvas: Canvas) {
            val step = width / 31f
            paint.strokeWidth = step * 0.5f
            val room = height / 2f - paint.strokeWidth
            heights.forEachIndexed { i, h ->
                val x = step * (i + 0.5f + (31 - heights.size)); val y = maxOf(1f, h * room)
                canvas.drawLine(x, height / 2f - y, x, height / 2f + y, paint)
            }
        }
    }
}
