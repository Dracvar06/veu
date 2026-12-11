package io.github.dracvar06.veu

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.concurrent.thread

/**
 * Ask your own assistant from the phone: speak (the phone's speech recognition turns it into text) or write, and the
 * answer appears here, with Accept · Change · Deny when it waits for your yes. Only shown once an assistant is set.
 */
class AskActivity : Activity() {

    private lateinit var chat: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var input: EditText
    private lateinit var mic: Button
    private lateinit var language: Button
    private lateinit var status: TextView
    private var turns = mutableListOf<Turn>()
    private var waiting = false
    private var recognizer: SpeechRecognizer? = null
    private var listening = false
    private var recorder: WhisperRecorder? = null   // Whisper on the phone, when it's downloaded
    private var writing = false                     // Whisper is still writing down the last piece
    private lateinit var speech: TextView

    private fun dp(x: Int) = (x * resources.displayMetrics.density).toInt()
    private fun text(t: String, size: Float, colour: Int = R.color.ink, bold: Boolean = false) = TextView(this).apply {
        text = t; textSize = size; setTextColor(getColor(colour)); setTextIsSelectable(true)
        if (bold) typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
    }
    private fun shape(colour: Int, radius: Int, stroke: Boolean = false) = GradientDrawable().apply {
        setColor(getColor(colour)); cornerRadius = dp(radius).toFloat(); if (stroke) setStroke(dp(1), getColor(R.color.line))
    }
    private fun button(title: String, filled: Boolean, tap: () -> Unit) = Button(this).apply {
        text = title; isAllCaps = false; textSize = 15f; stateListAnimator = null
        setTextColor(getColor(if (filled) android.R.color.white else R.color.ink))
        background = RippleDrawable(ColorStateList.valueOf(0x33888888), shape(if (filled) R.color.red else R.color.card, 24, !filled), null)
        minHeight = dp(44); minimumHeight = dp(44); minWidth = 0; minimumWidth = 0; setPadding(dp(16), 0, dp(16), 0)
        setOnClickListener { tap() }
    }
    private fun row(w: Int, h: Int, top: Int = 0) = LinearLayout.LayoutParams(w, h).apply { topMargin = dp(top) }
    private val wide = LinearLayout.LayoutParams.MATCH_PARENT
    private val fit = LinearLayout.LayoutParams.WRAP_CONTENT

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        if (!Assistant.isSet(this)) return finish()
        // A new conversation every time: older ones are in Telegram, not here.
        Assistant.forgetSaved(this)
        val page = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        val top = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        top.addView(button(getString(R.string.ask_lectures), false) { finish() })
        top.addView(text(Assistant.name(this), 22f, bold = true).apply { setTextIsSelectable(false); setPadding(dp(12), 0, 0, 0) },
            LinearLayout.LayoutParams(0, fit, 1f))
        top.addView(button(getString(R.string.ask_new), false) { turns.clear(); session++; draw() })
        page.addView(top, row(wide, fit))

        chat = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(0, dp(8), 0, dp(8)) }
        scroll = ScrollView(this).apply {
            addView(chat); isVerticalScrollBarEnabled = false
            defaultFocusHighlightEnabled = false; isFocusable = false; descendantFocusability = ScrollView.FOCUS_AFTER_DESCENDANTS
        }
        page.addView(scroll, LinearLayout.LayoutParams(wide, 0, 1f))

        status = text("", 14f, R.color.soft).apply { setTextIsSelectable(false); visibility = View.GONE }
        page.addView(status, row(wide, fit, 4))
        val write = LinearLayout(this).apply { gravity = Gravity.BOTTOM }
        input = EditText(this).apply {
            setHint(getString(R.string.ask_hint, Assistant.name(context))); textSize = 16f; maxLines = 5
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            background = shape(R.color.card, 22, true); setPadding(dp(16), dp(10), dp(16), dp(10))
        }
        write.addView(input, LinearLayout.LayoutParams(0, fit, 1f))
        write.addView(button("↑", true) { send(input.text.toString()) }.apply { textSize = 18f; contentDescription = getString(R.string.ask_send) },
            LinearLayout.LayoutParams(dp(48), dp(48)).apply { leftMargin = dp(8) })
        page.addView(write, row(wide, fit, 8))
        val talk = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
        language = button(Languages.label(this), false) { Languages.next(this); language.text = Languages.label(this) }
            .apply { contentDescription = getString(R.string.ask_language) }
        talk.addView(language, LinearLayout.LayoutParams(fit, dp(84)))
        mic = button(getString(R.string.ask_talk), true) {}.apply { textSize = 19f;  setOnTouchListener { _, e -> touch(e); true } }
        talk.addView(mic, LinearLayout.LayoutParams(0, dp(84), 1f).apply { leftMargin = dp(10) })
        page.addView(talk, row(wide, fit, 10))
        speech = text("", 13f, R.color.soft).apply { setTextIsSelectable(false); gravity = Gravity.CENTER; setPadding(0, dp(8), 0, 0) }
        page.addView(speech, row(wide, fit))
        speechLine()
        Whisper.warm(this)

        page.setOnApplyWindowInsetsListener { _, w ->
            val i = w.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
            page.setPadding(i.left + dp(16), i.top + dp(10), i.right + dp(16), i.bottom + dp(14))
            w
        }
        setContentView(page)
        draw()
    }

    override fun onDestroy() { recognizer?.destroy(); recorder?.cancel(); Whisper.release(); super.onDestroy() }

    /** Under the button: which speech-to-text is used, and the offer to download Whisper. */
    private fun speechLine() {
        speech.setOnClickListener(null)
        when {
            Whisper.ready(this) -> {
                speech.text = getString(R.string.whisper_on)
                speech.setOnClickListener {
                    android.app.AlertDialog.Builder(this).setMessage(R.string.whisper_delete_q)
                        .setPositiveButton(R.string.whisper_delete) { _, _ -> Whisper.delete(this); speech.postDelayed({ speechLine() }, 500) }
                        .setNegativeButton(android.R.string.cancel, null).show()
                }
            }
            Whisper.downloading -> speech.text = getString(R.string.whisper_downloading, 0)
            else -> {
                speech.text = getString(R.string.whisper_offer)
                speech.setOnClickListener {
                    android.app.AlertDialog.Builder(this).setTitle(R.string.whisper_title).setMessage(R.string.whisper_explain)
                        .setPositiveButton(R.string.whisper_download) { _, _ ->
                            speech.setOnClickListener(null)
                            speech.text = getString(R.string.whisper_downloading, 0)
                            Whisper.download(this, { f -> speech.text = getString(R.string.whisper_downloading, (f * 100).toInt()) }) { err ->
                                if (isDestroyed) return@download
                                if (err == null) { speechLine(); Whisper.warm(this) }
                                else { speechLine(); say(getString(R.string.whisper_failed)) }
                            }
                        }
                        .setNegativeButton(android.R.string.cancel, null).show()
                }
            }
        }
    }

    // Talking. Like Veu on the Mac, it never stops by itself: the phone's recognizer ends at every pause (and ignores the
    // setting that should make it wait), so it's started again at once and what you said is kept, until you let go of
    // the button, or tap it again if you tapped to start.

    private var talking = false    // you want it to listen
    private var session = 0        // one press, so a late answer from an earlier one is ignored
    private var heard = ""         // the finished pieces of this press
    private var partial = ""       // the piece being heard now
    private var online = false     // the language has no pack on the phone: Google's servers
    private var downAt = 0L
    private var startedAt = 0L

    private fun touch(e: android.view.MotionEvent) {
        when (e.actionMasked) {
            android.view.MotionEvent.ACTION_DOWN -> {
                mic.isPressed = true
                downAt = System.currentTimeMillis()
                if (talking) stopTalking() else start()
            }
            android.view.MotionEvent.ACTION_UP, android.view.MotionEvent.ACTION_CANCEL -> {
                mic.isPressed = false
                // Held: letting go sends. A quick tap: it goes on listening until the next tap.
                if (talking && System.currentTimeMillis() - downAt > 500) stopTalking()
                else if (talking) mic.setText(R.string.ask_tap_to_send)
            }
        }
    }

    private fun start() {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED)
            return requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 3)
        if (waiting || writing) return
        if (Whisper.ready(this)) return startWhisper()
        if (!SpeechRecognizer.isRecognitionAvailable(this)) return say(getString(R.string.ask_no_speech))
        talking = true; session++; heard = ""; partial = ""; startedAt = System.currentTimeMillis()
        online = false
        // Held: "let go to send"; started by a tap or by opening this screen: "tap to send".
        mic.setText(if (mic.isPressed) R.string.ask_listening else R.string.ask_tap_to_send); say(null)
        listen(session)
    }

    private fun startWhisper() {
        talking = true
        mic.setText(if (mic.isPressed) R.string.ask_listening else R.string.ask_tap_to_send); say(null)
        input.setText("")
        val lang = Languages.current(this).substringBefore('-')
        recorder = WhisperRecorder(this, lang, shown = { t -> input.setText(t); input.setSelection(t.length) }) { text ->
            recorder = null; writing = false
            mic.setText(R.string.ask_talk); mic.isEnabled = true
            if (text.isEmpty()) say(getString(R.string.ask_not_heard)) else { input.setText(text); send(text) }
        }.also { it.start() }
    }

    private fun stopTalking() {
        if (!talking) return
        talking = false
        recorder?.let { writing = true; mic.setText(R.string.whisper_writing); mic.isEnabled = false; it.finish(); return }
        mic.setText(R.string.ask_talk)
        if (listening) recognizer?.stopListening()  // its last piece comes in onResults, then it's sent
        else deliver(session)
    }

    private fun shown() = listOf(heard, partial).filter { it.isNotBlank() }.joinToString(" ")

    private fun deliver(s: Int) {
        if (s != session) return
        session++  // once
        listening = false
        val text = shown().trim()
        heard = ""; partial = ""
        mic.setText(R.string.ask_talk)
        if (text.isEmpty()) say(getString(R.string.ask_not_heard)) else { input.setText(text); send(text) }
    }

    /** One piece; when it ends at a pause and you're still talking, the next starts at once. */
    private fun listen(s: Int) {
        val r = recognizer ?: SpeechRecognizer.createSpeechRecognizer(this).also { recognizer = it }
        fun again() {
            // Ten minutes is far more than a question: a forgotten tap shouldn't listen all day.
            if (talking && s == session && System.currentTimeMillis() - startedAt < 10 * 60_000) listen(s) else deliver(s)
        }
        r.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(p: Bundle?) { listening = true }
            override fun onPartialResults(p: Bundle?) {
                if (s != session) return
                partial = best(p).orEmpty(); input.setText(shown()); input.setSelection(input.text.length)
            }
            override fun onResults(p: Bundle?) {
                if (s != session) return
                listening = false
                val piece = best(p).orEmpty().ifBlank { partial }
                heard = listOf(heard, piece).filter { it.isNotBlank() }.joinToString(" "); partial = ""
                input.setText(heard); input.setSelection(input.text.length)
                again()
            }
            override fun onError(e: Int) {
                if (s != session) return
                listening = false
                when (e) {
                    SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED, SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ->
                        if (!online) { online = true; return listen(s) }
                    // A pause with nothing said, or the end you asked for: keep what there is.
                    SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT, SpeechRecognizer.ERROR_CLIENT -> {
                        if (partial.isNotBlank()) { heard = shown(); partial = "" }
                        return again()
                    }
                    SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> { mic.postDelayed({ again() }, 150); return }
                }
                talking = false
                say(getString(if (e == SpeechRecognizer.ERROR_NETWORK || e == SpeechRecognizer.ERROR_NETWORK_TIMEOUT) R.string.ask_speech_offline
                    else R.string.ask_speech_failed))
                if (shown().isNotBlank()) deliver(s) else { session++; mic.setText(R.string.ask_talk) }
            }
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(v: Float) {}
            override fun onBufferReceived(b: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onEvent(t: Int, p: Bundle?) {}
        })
        r.startListening(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Languages.current(this@AskActivity))
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, !online)  // on the phone when it can
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 5000L)  // (often ignored)
            if (Build.VERSION.SDK_INT >= 34 && !online) {  // switch when you switch language (only on the phone)
                putExtra(RecognizerIntent.EXTRA_ENABLE_LANGUAGE_DETECTION, true)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_DETECTION_ALLOWED_LANGUAGES, ArrayList(Languages.all))
                putExtra(RecognizerIntent.EXTRA_ENABLE_LANGUAGE_SWITCH, RecognizerIntent.LANGUAGE_SWITCH_BALANCED)
            }
        })
    }

    private fun best(p: Bundle?) = p?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()

    override fun onRequestPermissionsResult(code: Int, names: Array<String>, results: IntArray) {
        if (code == 3 && checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) start()
    }

    private fun say(t: String?) { status.text = t ?: ""; status.visibility = if (t.isNullOrEmpty()) View.GONE else View.VISIBLE }

    // Asking

    private fun send(question: String) {
        val q = question.trim()
        if (q.isEmpty() || waiting) return
        waiting = true
        input.setText("")
        val earlier = turns.toList()
        val turn = Turn(q)
        turns.add(turn)
        draw()
        val app = applicationContext
        thread {
            val answer = Assistant.ask(app, q, earlier)
            runOnUiThread {
                waiting = false
                when (answer) {
                    is Assistant.Answer.Reply -> { turn.answer = answer.text; turn.approvals.addAll(answer.approvals) }
                    is Assistant.Answer.Failed -> { turn.answer = getString(answer.why, Assistant.name(this)); turn.failed = true }
                }
                draw()
            }
        }
    }

    private fun approve(a: Approval, answer: String) {
        if (a.sending) return
        a.sending = true
        draw()
        val app = applicationContext
        thread {
            val reply = Assistant.approve(app, a.id, answer)
            runOnUiThread {
                a.sending = false
                if (reply == null) say(getString(R.string.ask_unreachable, Assistant.name(this)))
                else {
                    a.outcome = reply
                        if (answer == "edit") {  // it asks what to change: the box is ready for your answer
                        input.requestFocus()
                        getSystemService(InputMethodManager::class.java).showSoftInput(input, 0)
                    }
                }
                draw()
            }
        }
    }

    // Drawing

    private fun draw() {
        chat.removeAllViews()
        if (turns.isEmpty()) chat.addView(text(getString(R.string.ask_empty, Assistant.name(this)), 15f, R.color.soft)
            .apply { setTextIsSelectable(false) }, row(wide, fit, 24))
        for (t in turns) {
            chat.addView(text(t.question, 16f).apply {
                background = shape(R.color.line, 18); setPadding(dp(14), dp(9), dp(14), dp(9))
            }, LinearLayout.LayoutParams(fit, fit).apply { topMargin = dp(14); gravity = Gravity.END; leftMargin = dp(48) })
            when {
                t.answer.isEmpty() -> chat.addView(text(getString(R.string.ask_thinking, Assistant.name(this)), 15f, R.color.soft)
                    .apply { setTextIsSelectable(false) }, row(wide, fit, 10))
                t.failed -> chat.addView(text(t.answer, 15f, R.color.red), row(wide, fit, 10))
                else -> chat.addView(text(t.answer, 16f), row(wide, fit, 10))
            }
            for (a in t.approvals) chat.addView(card(a), row(wide, fit, 10))
        }
        scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
    }

    /** What, the exact change, why it asks, how to undo it, then the buttons (or what happened). */
    private fun card(a: Approval) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = shape(R.color.card, 18, true)
        setPadding(dp(16), dp(14), dp(16), dp(14))
        addView(text(a.what, 16f, bold = true))
        if (a.detail.isNotEmpty()) addView(text(a.detail, 14f).apply {
            typeface = Typeface.MONOSPACE; maxLines = 10
            setOnClickListener { maxLines = if (maxLines == 10) Int.MAX_VALUE else 10 }
        }, row(wide, fit, 8))
        if (a.why.isNotEmpty()) addView(text(a.why, 13f, R.color.soft), row(wide, fit, 8))
        if (a.after.isNotEmpty()) addView(text(a.after, 13f, R.color.soft), row(wide, fit, 4))
        when {
            a.outcome.isNotEmpty() -> addView(text(a.outcome, 15f, bold = true), row(wide, fit, 10))
            a.sending -> addView(text(getString(R.string.sending), 15f, R.color.soft), row(wide, fit, 10))
            else -> {
                val buttons = LinearLayout(context)
                fun add(b: Button) = buttons.addView(b, LinearLayout.LayoutParams(0, dp(44), 1f).apply { rightMargin = dp(6) })
                add(button(getString(R.string.ask_accept), true) { approve(a, "yes") })
                add(button(getString(R.string.ask_change), false) { approve(a, "edit") })
                add(button(getString(R.string.ask_deny), false) { approve(a, "no") })
                addView(buttons, row(wide, fit, 12))
                if (a.canAlways) addView(Button(context, null, android.R.attr.borderlessButtonStyle).apply {
                    text = a.alwaysLabel.ifEmpty { getString(R.string.ask_always) }; isAllCaps = false; textSize = 14f
                    setTextColor(getColor(R.color.red)); gravity = Gravity.START or Gravity.CENTER_VERTICAL
                    setOnClickListener { approve(a, "always") }
                }, row(wide, fit, 4))
            }
        }
    }
}

/** The language you speak in, for the phone's speech recognition (it may switch by itself on newer Android). */
object Languages {
    val all = listOf("ca-ES", "en-US", "es-ES")
    private fun prefs(c: android.content.Context) = c.getSharedPreferences("veu", android.content.Context.MODE_PRIVATE)
    fun current(c: android.content.Context) = prefs(c).getString("speechLanguage", null)?.takeIf { it in all } ?: all[0]
    fun next(c: android.content.Context) = prefs(c).edit().putString("speechLanguage", all[(all.indexOf(current(c)) + 1) % all.size]).apply()
    fun label(c: android.content.Context) = current(c).substringBefore('-').uppercase()
}
