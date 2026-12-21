package app.phonedive

import java.util.Locale
import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.role.RoleManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Clean, minimal Dark Control Hub.
 * Contextual config (shows only the active provider), segmented controls, instant auto-save, zero clutter.
 */
class MainActivity : Activity() {
    private lateinit var prefs: Prefs
    private lateinit var memory: Memory
    private lateinit var chatGptAuth: ChatGptAuth
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private lateinit var statusDot: View
    private lateinit var statusBadge: TextView
    private lateinit var startButton: Button
    private lateinit var permList: LinearLayout
    private lateinit var providerChips: LinearLayout
    private lateinit var providerConfig: LinearLayout
    private lateinit var micBar: LinearLayout
    private lateinit var micHint: TextView
    private lateinit var langBar: LinearLayout
    private lateinit var langHint: TextView
    private lateinit var pauseBar: LinearLayout
    private lateinit var pauseHint: TextView
    private lateinit var ttsBar: LinearLayout
    private lateinit var ttsExtra: LinearLayout
    private lateinit var macrosContainer: LinearLayout
    private lateinit var notesContainer: LinearLayout
    private lateinit var advancedBody: LinearLayout
    private lateinit var advancedToggle: TextView

    private val d get() = resources.displayMetrics.density
    private fun dp(v: Float) = (v * d).toInt()

    // Palette
    private val bgPage = 0xFF090C12.toInt()
    private val bgCard = 0xFF111622.toInt()
    private val bgField = 0xFF0B0F19.toInt()
    private val strokeSubtle = 0xFF1F2937.toInt()
    private val textPrimary = 0xFFF8FAFC.toInt()
    private val textMuted = 0xFF94A3B8.toInt()
    private val accentBlue = 0xFF3B82F6.toInt()
    private val accentGreen = 0xFF10B981.toInt()
    private val accentRed = 0xFFEF4444.toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        memory = Memory(this)
        chatGptAuth = ChatGptAuth(prefs)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bgPage)
            setPadding(dp(20f), dp(48f), dp(20f), dp(36f))
        }

        // ---- Top Minimal Header ----
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(TextView(this).apply {
            text = "PhoneDive"
            textSize = 26f
            setTextColor(textPrimary)
            setTypeface(typeface, Typeface.BOLD)
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        })
        val badgeWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10f), dp(5f), dp(12f), dp(5f))
            background = rounded(bgCard, 20f, strokeSubtle)
        }
        statusDot = View(this).apply {
            background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(accentGreen) }
        }
        statusBadge = TextView(this).apply {
            textSize = 12f
            setTextColor(textMuted)
            setPadding(dp(7f), 0, 0, 0)
        }
        badgeWrap.addView(statusDot, LinearLayout.LayoutParams(dp(8f), dp(8f)))
        badgeWrap.addView(statusBadge)
        header.addView(badgeWrap)
        root.addView(header, lp(bottom = 16))

        // ---- Hero Start / Stop Button ----
        startButton = pillButton("Start", accentBlue) {
            val svc = AgentService.instance ?: run {
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                return@pillButton
            }
            if (svc.sessionOn) svc.endSession("hub") else { svc.startSession(listenNow = false); moveTaskToBack(true) }
            refresh()
        }
        root.addView(startButton, lp(bottom = 14))

        // ---- Quick Run Bar (instant test) ----
        val runWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12f), dp(6f), dp(6f), dp(6f))
            background = rounded(bgCard, 16f, strokeSubtle)
        }
        val quickInput = EditText(this).apply {
            hint = "Ask or run a command…"
            setHintTextColor(0xFF64748B.toInt())
            setTextColor(textPrimary)
            textSize = 14.5f
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_GO
            background = null
            setPadding(dp(4f), dp(8f), dp(8f), dp(8f))
        }
        val runBtn = TextView(this).apply {
            text = "Run"
            textSize = 13.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
            setPadding(dp(16f), dp(9f), dp(16f), dp(9f))
            background = rounded(accentBlue, 12f)
            setOnClickListener {
                val t = quickInput.text.toString().trim()
                if (t.isEmpty()) return@setOnClickListener
                val svc = AgentService.instance ?: run {
                    Toast.makeText(this@MainActivity, "Enable Controls first", Toast.LENGTH_SHORT).show()
                    return@setOnClickListener
                }
                quickInput.setText("")
                if (!svc.sessionOn) svc.startSession(listenNow = false)
                moveTaskToBack(true)
                svc.agent.handle(t)
            }
        }
        quickInput.setOnEditorActionListener { _, id, _ ->
            if (id == EditorInfo.IME_ACTION_GO || id == EditorInfo.IME_ACTION_DONE) { runBtn.performClick(); true } else false
        }
        runWrap.addView(quickInput, LinearLayout.LayoutParams(0, -2, 1f))
        runWrap.addView(runBtn)
        root.addView(runWrap, lp(bottom = 20))

        // ---- Section 1: Model ----
        root.addView(sectionLabel("MODEL"), lp(bottom = 8))
        val modelCard = card()
        providerChips = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        providerConfig = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(10f), 0, 0)
        }
        modelCard.addView(providerChips)
        modelCard.addView(providerConfig)
        root.addView(modelCard, lp(bottom = 18))

        // ---- Section 2: Voice & Input ----
        root.addView(sectionLabel("VOICE"), lp(bottom = 8))
        val voiceCard = card()
        voiceCard.addView(rowLabel("Listening"), lp(bottom = 6))
        micBar = segmentedContainer()
        voiceCard.addView(micBar, lp(bottom = 6))
        micHint = mutedText("")
        voiceCard.addView(micHint, lp(bottom = 14))

        voiceCard.addView(rowLabel("Language"), lp(bottom = 6))
        langBar = segmentedContainer()
        voiceCard.addView(langBar, lp(bottom = 6))
        langHint = mutedText("")
        voiceCard.addView(langHint, lp(bottom = 14))

        voiceCard.addView(rowLabel("Pause that ends your sentence"), lp(bottom = 6))
        pauseBar = segmentedContainer()
        voiceCard.addView(pauseBar, lp(bottom = 6))
        pauseHint = mutedText("")
        voiceCard.addView(pauseHint, lp(bottom = 14))

        voiceCard.addView(rowLabel("Spoken Replies"), lp(bottom = 6))
        ttsBar = segmentedContainer()
        voiceCard.addView(ttsBar, lp(bottom = 6))
        ttsExtra = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        voiceCard.addView(ttsExtra, lp(bottom = 8))

        voiceCard.addView(divider(), lp(top = 4, bottom = 6))
        voiceCard.addView(switchRow("Volume Down push-to-talk", prefs.volumePtt) { prefs.volumePtt = it })
        voiceCard.addView(switchRow("Quiet after actions", prefs.quietAfterActions) { prefs.quietAfterActions = it })
        voiceCard.addView(mutedText("On: Live speaks only when you ask a question. Off: it can say a short sentence after it acts."), lp(bottom = 6))
        root.addView(voiceCard, lp(bottom = 18))

        // ---- Section 3: Access ----
        root.addView(sectionLabel("ACCESS"), lp(bottom = 8))
        val accessCard = card()
        permList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        accessCard.addView(permList)
        root.addView(accessCard, lp(bottom = 18))

        // ---- Section 4: Routines & More (Collapsible so Home stays spotless!) ----
        advancedToggle = TextView(this).apply {
            text = "Routines, Notes & Options ▾"
            textSize = 13.5f
            setTextColor(textMuted)
            setPadding(dp(4f), dp(6f), dp(4f), dp(10f))
        }
        root.addView(advancedToggle)

        advancedBody = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        advancedToggle.setOnClickListener {
            val show = advancedBody.visibility != View.VISIBLE
            advancedBody.visibility = if (show) View.VISIBLE else View.GONE
            advancedToggle.text = if (show) "Routines, Notes & Options ▴" else "Routines, Notes & Options ▾"
        }

        // Capabilities card inside collapsible section
        val capCard = card()
        capCard.addView(switchRow("Intent Teleportation", prefs.teleportEnabled) { prefs.teleportEnabled = it })
        capCard.addView(switchRow("960px Vision + Set-of-Marks", prefs.setOfMarks) { prefs.setOfMarks = it })
        capCard.addView(switchRow("Routine Replay", prefs.macroReplayEnabled) { prefs.macroReplayEnabled = it })
        capCard.addView(switchRow("Notifications & Clipboard", prefs.phoneBrainEnabled) { prefs.phoneBrainEnabled = it })
        val langField = cleanInput("Languages (ar-JO,en-US)", prefs.languages)
        langField.setOnFocusChangeListener { _, has ->
            if (!has) prefs.languages = langField.text.toString().replace(" ", "").ifEmpty { "ar-JO,en-US" }
        }
        capCard.addView(langField, lp(top = 8))
        advancedBody.addView(capCard, lp(bottom = 14))

        // Teach-by-Showing card
        val routineCard = card()
        routineCard.addView(rowLabel("Routines"), lp(bottom = 8))
        val recRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val macroName = cleanInput("Name", "")
        val recBtn = TextView(this).apply {
            text = "Record"; textSize = 13f; setTypeface(typeface, Typeface.BOLD); setTextColor(Color.WHITE)
            setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
            background = rounded(accentRed, 12f)
            setOnClickListener {
                val svc = AgentService.instance ?: run {
                    Toast.makeText(this@MainActivity, "Enable Controls first", Toast.LENGTH_SHORT).show(); return@setOnClickListener
                }
                val name = macroName.text.toString().trim().ifEmpty { "Routine ${memory.allMacros().size + 1}" }
                macroName.setText("")
                svc.startRecordingMacro(name)
                moveTaskToBack(true)
            }
        }
        recRow.addView(macroName, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8f) })
        recRow.addView(recBtn)
        routineCard.addView(recRow, lp(bottom = 8))
        macrosContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        routineCard.addView(macrosContainer)
        advancedBody.addView(routineCard, lp(bottom = 14))

        // Per-App Notes card
        val noteCard = card()
        noteCard.addView(rowLabel("App Notes"), lp(bottom = 8))
        val noteApp = cleanInput("App or global", "global")
        val noteText = cleanInput("Note", "")
        noteCard.addView(noteApp, lp(bottom = 6))
        val saveNoteRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val saveNoteBtn = TextView(this).apply {
            text = "Add"; textSize = 13f; setTypeface(typeface, Typeface.BOLD); setTextColor(Color.WHITE)
            setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
            background = rounded(accentBlue, 12f)
            setOnClickListener {
                memory.setAppNote(noteApp.text.toString(), noteText.text.toString())
                noteText.setText("")
                renderMemory()
            }
        }
        saveNoteRow.addView(noteText, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8f) })
        saveNoteRow.addView(saveNoteBtn)
        noteCard.addView(saveNoteRow, lp(bottom = 8))
        notesContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        noteCard.addView(notesContainer)
        advancedBody.addView(noteCard)

        root.addView(advancedBody)

        setContentView(ScrollView(this).apply {
            setBackgroundColor(bgPage)
            addView(root)
        })
    }

    override fun onResume() {
        super.onResume()
        memory.load()
        refresh()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun refresh() {
        val access = AgentService.instance != null
        val on = AgentService.instance?.sessionOn == true

        (statusDot.background as GradientDrawable).setColor(when {
            on -> accentGreen
            access -> accentBlue
            else -> accentRed
        })
        statusBadge.text = when {
            on -> "Active"
            access -> "Ready"
            else -> "Setup"
        }

        startButton.text = when {
            !access -> "Enable Controls"
            on -> "Stop"
            else -> "Start"
        }
        startButton.background = rounded(when {
            !access -> 0xFF334155.toInt()
            on -> accentRed
            else -> accentBlue
        }, 16f)

        renderProviders()
        renderVoiceControls()
        renderPermissions()
        renderMemory()
    }

    // ---- Contextual Provider Selector (Shows ONLY selected provider's settings!) ----

    private fun renderProviders() {
        providerChips.removeAllViews()
        val items = listOf(
            Triple("gemini_live", "Gemini Live", "Free · Voice + Vision"),
            Triple("openai_realtime", "OpenAI Realtime", if (prefs.openaiKey != null) "Voice + Vision" else "API Key"),
            Triple("chatgpt", "ChatGPT", if (prefs.chatGptSignedIn) "Connected" else "Your Plan"),
            Triple("deepseek", "DeepSeek Flash", if (prefs.deepseekKey != null) "Ready" else "API Key"),
            Triple("gemini_flash", "Gemini 3.8 Flash", "Free API"),
            Triple("claude", "Claude", "Local Bridge"),
        )
        for ((id, title, tag) in items) {
            val active = prefs.provider == id
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12f), dp(11f), dp(12f), dp(11f))
                background = rounded(
                    if (active) 0xFF172554.toInt() else Color.TRANSPARENT,
                    12f,
                    if (active) accentBlue else 0
                )
                setOnClickListener {
                    prefs.provider = id
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
            }
            val dot = View(this).apply {
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(if (active) accentBlue else 0xFF334155.toInt())
                }
            }
            row.addView(dot, LinearLayout.LayoutParams(dp(9f), dp(9f)).apply { marginEnd = dp(10f) })
            row.addView(TextView(this).apply {
                text = title
                textSize = 14.5f
                setTextColor(if (active) Color.WHITE else 0xFFCBD5E1.toInt())
                setTypeface(typeface, if (active) Typeface.BOLD else Typeface.NORMAL)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            })
            row.addView(TextView(this).apply {
                text = tag
                textSize = 12f
                setTextColor(if (active) 0xFF93C5FD.toInt() else 0xFF64748B.toInt())
            })
            providerChips.addView(row, lp(bottom = 4))
        }

        // Contextual config panel for ONLY the chosen provider.
        providerConfig.removeAllViews()
        providerConfig.addView(divider(), lp(bottom = 10))
        when (prefs.provider) {
            "openai_realtime" -> {
                val models = listOf("gpt-realtime-2.1", "gpt-realtime-2.1-mini", "gpt-realtime-2")
                val bar = segmentedContainer()
                (models + prefs.openaiRealtimeModel).distinct().forEach { m ->
                    bar.addView(segmentBtn(m.removePrefix("gpt-"), prefs.openaiRealtimeModel == m) {
                        prefs.openaiRealtimeModel = m
                        AgentService.instance?.applySettings()
                        renderProviders()
                    })
                }
                providerConfig.addView(bar, lp(bottom = 6))
                providerConfig.addView(mutedText("Official OpenAI Realtime API · 24 kHz full-duplex voice + live screen + tools"), lp(bottom = 10))
                val key = cleanInput(if (prefs.openaiKey != null) "Key saved · paste to update" else "OpenAI API key (sk-…)", "", secret = true)
                providerConfig.addView(keySaveRow(key, "Save") {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.openaiKey = it; key.setText(""); key.hint = "Key saved"
                        AgentService.instance?.applySettings()
                        Toast.makeText(this, "OpenAI key saved", Toast.LENGTH_SHORT).show()
                        renderProviders()
                    }
                })
            }
            "chatgpt" -> {
                val btn = pillButton(
                    if (prefs.chatGptSignedIn) "Sign out" else "Sign in with ChatGPT",
                    if (prefs.chatGptSignedIn) 0xFF334155.toInt() else 0xFF10A37F.toInt()
                ) {
                    if (prefs.chatGptSignedIn) {
                        scope.launch { chatGptAuth.signOut(); refresh() }
                    } else {
                        scope.launch {
                            Toast.makeText(this@MainActivity, "Opening ChatGPT sign-in…", Toast.LENGTH_SHORT).show()
                            runCatching { chatGptAuth.signIn(this@MainActivity) }
                                .onSuccess { refresh() }
                                .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                        }
                    }
                }
                providerConfig.addView(btn, lp(bottom = 8))
                addChatGptModelPickers()
                addThinkingPicker()
            }
            "gemini_live", "gemini_flash" -> {
                if (prefs.provider == "gemini_live") {
                    // The two Live models. Each connection is one request against the free daily limit.
                    val models = listOf("gemini-live-1", "gemini-4-live")
                    val bar = segmentedContainer()
                    (models + prefs.geminiLiveModel).distinct().forEach { m ->
                        bar.addView(segmentBtn(m, prefs.geminiLiveModel == m) {
                            prefs.geminiLiveModel = m
                            AgentService.instance?.applySettings()
                            renderProviders()
                        })
                    }
                    providerConfig.addView(bar, lp(bottom = 6))
                    providerConfig.addView(mutedText(when (prefs.geminiLiveModel) {
                        "gemini-live-1" -> "Newest Live model · free: 20 connections each day"
                        "gemini-4-live" -> "Free: no daily limit set"
                        else -> "Custom Live model"
                    }), lp(bottom = 10))
                }
                val key = cleanInput(if (prefs.geminiKey != null) "Key saved · paste to update" else "AI Studio key (AIza…)", "", secret = true)
                providerConfig.addView(keySaveRow(key, "Save") {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.geminiKey = it; key.setText(""); key.hint = "Key saved"
                        Toast.makeText(this, "Gemini key saved", Toast.LENGTH_SHORT).show()
                    }
                })
                if (prefs.provider == "gemini_flash") addThinkingPicker()
            }
            "deepseek" -> {
                val key = cleanInput(if (prefs.deepseekKey != null) "Key saved · paste to update" else "DeepSeek key (sk-…)", "", secret = true)
                providerConfig.addView(keySaveRow(key, "Save") {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.deepseekKey = it; key.setText(""); key.hint = "Key saved"
                        Toast.makeText(this, "DeepSeek key saved", Toast.LENGTH_SHORT).show()
                    }
                })
                addThinkingPicker()
            }
            "claude" -> {
                val m = cleanInput("Model (sonnet)", prefs.claudeModel)
                val e = cleanInput("Effort (low)", prefs.claudeEffort)
                val u = cleanInput("Bridge URL", prefs.bridgeUrl)
                providerConfig.addView(m, lp(bottom = 6))
                providerConfig.addView(e, lp(bottom = 6))
                providerConfig.addView(keySaveRow(u, "Save") {
                    prefs.claudeModel = m.text.toString().trim().ifEmpty { "sonnet" }
                    prefs.claudeEffort = e.text.toString().trim().ifEmpty { "low" }
                    prefs.bridgeUrl = u.text.toString().trim().ifEmpty { "http://127.0.0.1:8765" }
                    Toast.makeText(this, "Saved", Toast.LENGTH_SHORT).show()
                })
            }
        }
    }

    // ---- Segmented Voice & TTS Controls ----

    private fun renderVoiceControls() {
        micBar.removeAllViews()
        listOf("smart" to "Smart", "wake" to "Hey Jarvis", "live" to "Live", "type" to "Type").forEach { (id, label) ->
            micBar.addView(segmentBtn(label, prefs.micMode == id) {
                prefs.micMode = id
                AgentService.instance?.applySettings()
                renderVoiceControls()
            })
        }
        micHint.text = when (prefs.micMode) {
            "wake" -> "Offline \"Hey Jarvis\" wake word · 0 cloud audio until triggered"
            "live" -> "Always listening with noise gate"
            "type" -> "Mic muted · tap orb to type"
            else -> "Mic off at rest · tap orb or hold Vol−"
        }

        langBar.removeAllViews()
        listOf("ar" to "العربية", "en" to "English", "auto" to "Auto").forEach { (id, label) ->
            langBar.addView(segmentBtn(label, prefs.languageMode == id) {
                prefs.languageMode = id
                AgentService.instance?.applySettings()
                renderVoiceControls()
            })
        }
        langHint.text = when (prefs.languageMode) {
            "ar" -> "Arabic only · never switches to English even when you say English app names"
            "en" -> "English only · never switches to Arabic"
            else -> "Matches each sentence cleanly without mixing languages in one reply"
        }

        pauseBar.removeAllViews()
        val pauses = listOf(800, 1200, 1800, 2500)
        (pauses + prefs.pauseMs).distinct().sorted().forEach { ms ->
            pauseBar.addView(segmentBtn("${"%.1f".format(Locale.US, ms / 1000f)} s", prefs.pauseMs == ms) {
                prefs.pauseMs = ms
                renderVoiceControls()
            })
        }
        pauseHint.text = when {
            prefs.geminiKey.isNullOrBlank() -> "Android speech is in use. Add a Gemini key for Arabic + English, and for this pause."
            AgentService.instance?.voice?.engineName == "android" -> "Gemini speech is not available now. Android speech is in use."
            else -> "Gemini speech · Arabic + English · a longer pause lets you stop and think"
        }

        ttsBar.removeAllViews()
        listOf("off" to "Off", "gemini_tts" to "Gemini", "system" to "System").forEach { (id, label) ->
            ttsBar.addView(segmentBtn(label, prefs.ttsMode == id) {
                prefs.ttsMode = id
                renderVoiceControls()
            })
        }
        ttsExtra.removeAllViews()
        if (prefs.ttsMode == "system") {
            ttsExtra.addView(TextView(this).apply {
                text = "Get offline Jordanian voice (Sherpa-ONNX) ↗"
                textSize = 12.5f
                setTextColor(0xFF60A5FA.toInt())
                setPadding(dp(2f), dp(4f), 0, dp(4f))
                setOnClickListener {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://k2-fsa.github.io/sherpa/onnx/tts/apk-engine.html")))
                }
            })
        }
    }

    // ---- Compact Permission Rows ----

    private fun renderPermissions() {
        permList.removeAllViews()
        val access = AgentService.instance != null
        val mic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val assist = getSystemService(RoleManager::class.java)?.isRoleHeld(RoleManager.ROLE_ASSISTANT) == true
        val notif = PhoneBrain.isEnabled(this)

        permList.addView(accessRow("Accessibility Controls", access) {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        })
        permList.addView(divider())
        permList.addView(accessRow("Microphone", mic) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS), 1)
        })
        permList.addView(divider())
        permList.addView(accessRow("Default Assistant", assist) {
            val rm = getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) {
                startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT), 42)
            } else startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
        })
        permList.addView(divider())
        permList.addView(accessRow("Notifications Access", notif) {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        })
    }

    private fun renderMemory() {
        macrosContainer.removeAllViews()
        val macros = memory.allMacros()
        if (macros.isEmpty()) macrosContainer.addView(mutedText("No routines yet"))
        else macros.take(8).forEach { m ->
            val r = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4f), 0, dp(4f)) }
            r.addView(TextView(this).apply {
                text = "${m.name} (${m.steps.size})"; textSize = 13f; setTextColor(textPrimary)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            })
            r.addView(TextView(this).apply {
                text = "✕"; textSize = 13f; setTextColor(accentRed); setPadding(dp(8f), dp(2f), dp(4f), dp(2f))
                setOnClickListener { memory.deleteMacro(m.name); renderMemory() }
            })
            macrosContainer.addView(r)
        }

        notesContainer.removeAllViews()
        val notes = memory.allAppNotes()
        if (notes.isEmpty()) notesContainer.addView(mutedText("No notes yet"))
        else notes.forEach { (k, v) ->
            val r = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4f), 0, dp(4f)) }
            r.addView(TextView(this).apply {
                text = "$k: $v"; textSize = 13f; setTextColor(textPrimary)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            })
            r.addView(TextView(this).apply {
                text = "✕"; textSize = 13f; setTextColor(accentRed); setPadding(dp(8f), dp(2f), dp(4f), dp(2f))
                setOnClickListener { memory.setAppNote(k, ""); renderMemory() }
            })
            notesContainer.addView(r)
        }
    }

    // ---- Minimal UI Building Blocks ----

    private fun rounded(color: Int, radiusDp: Float, stroke: Int = 0) = GradientDrawable().apply {
        setColor(color); cornerRadius = dp(radiusDp).toFloat()
        if (stroke != 0) setStroke(dp(1f), stroke)
    }

    private fun card() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14f), dp(12f), dp(14f), dp(12f))
        background = rounded(bgCard, 18f, strokeSubtle)
    }

    private fun sectionLabel(s: String) = TextView(this).apply {
        text = s; textSize = 11.5f; letterSpacing = 0.08f; setTextColor(0xFF64748B.toInt())
        setTypeface(typeface, Typeface.BOLD); setPadding(dp(4f), 0, 0, 0)
    }

    /** The ChatGPT model and reasoning pickers. The list comes from the signed-in account. */
    private fun addThinkingPicker() {
        providerConfig.addView(rowLabel("Thinking"), lp(top = 10, bottom = 6))
        val bar = segmentedContainer()
        val options = listOf("auto" to "Adaptive", "off" to "Off", "low" to "Always Low")
        for ((value, label) in options) {
            bar.addView(segmentBtn(label, prefs.thinkingMode == value) {
                prefs.thinkingMode = value
                renderProviders()
            })
        }
        providerConfig.addView(bar, lp(bottom = 4))
        providerConfig.addView(mutedText(when (prefs.thinkingMode) {
            "off" -> "Thinking always disabled for lowest latency on every turn."
            "low" -> "Light reasoning enabled on every turn (slightly slower, smarter on complex screens)."
            else -> "0-thinking speed on routine taps; auto-enables light reasoning when stuck, sparse, or multi-step."
        }), lp(bottom = 6))
    }

    private fun addChatGptModelPickers() {
        val models = prefs.chatGptModels
        val model = prefs.chatGptModel
        val info = models.firstOrNull { it.id == model }
        val efforts = info?.efforts?.ifEmpty { null } ?: ChatGptModelInfo.STANDARD_EFFORTS
        val effort = prefs.chatGptEffectiveEffort(model)

        providerConfig.addView(rowLabel("Model"), lp(top = 4, bottom = 6))
        providerConfig.addView(pickerField(info?.name ?: model) {
            val names = models.map { it.name } + "Other model…"
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle("ChatGPT model")
                .setSingleChoiceItems(names.toTypedArray(), models.indexOfFirst { it.id == model }) { d, which ->
                    d.dismiss()
                    if (which < models.size) {
                        prefs.chatGptModel = models[which].id
                        AgentService.instance?.applySettings()
                        renderProviders()
                    } else askCustomChatGptModel()
                }
                .setNegativeButton("Cancel", null)
                .show()
        }, lp(bottom = 4))
        val hint = when {
            models.isEmpty() && prefs.chatGptSignedIn -> "No model list yet. Tap Refresh list."
            models.isEmpty() -> "Sign in to load your model list."
            info == null -> "This model is not in your list."
            else -> info.description
        }
        if (hint.isNotBlank()) providerConfig.addView(mutedText(hint), lp(bottom = 10))

        providerConfig.addView(rowLabel("Reasoning"), lp(bottom = 6))
        providerConfig.addView(pickerField(effortLabel(effort)) {
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle("Reasoning level")
                .setSingleChoiceItems(efforts.map { effortLabel(it) }.toTypedArray(), efforts.indexOf(effort)) { d, which ->
                    d.dismiss()
                    prefs.setChatGptEffort(model, efforts[which])
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
                .setNegativeButton("Cancel", null)
                .show()
        }, lp(bottom = 4))
        providerConfig.addView(mutedText("Higher levels think longer, so each phone step takes more time."), lp(bottom = 8))

        if (prefs.chatGptSignedIn) {
            providerConfig.addView(TextView(this).apply {
                text = "Refresh list"; textSize = 13f; setTypeface(typeface, Typeface.BOLD)
                setTextColor(0xFF60A5FA.toInt()); setPadding(0, dp(6f), 0, dp(6f))
                setOnClickListener {
                    text = "Refreshing…"; isEnabled = false
                    scope.launch {
                        runCatching { chatGptAuth.refreshModels() }
                            .onSuccess { Toast.makeText(this@MainActivity, "${it.size} models", Toast.LENGTH_SHORT).show() }
                            .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                        renderProviders()
                    }
                }
            }, lp(bottom = 4))
        }
    }

    private fun askCustomChatGptModel() {
        val field = cleanInput("Model id, for example gpt-6.1-terra", prefs.chatGptModel)
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Other model")
            .setView(field)
            .setPositiveButton("Use") { _, _ ->
                val id = field.text.toString().trim()
                if (id.isNotEmpty()) {
                    prefs.chatGptModel = id
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun effortLabel(e: String) = when (e) {
        "xhigh" -> "Extra high"
        else -> e.replaceFirstChar { it.uppercase() }
    }

    private fun pickerField(value: String, onClick: () -> Unit) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(12f), dp(11f), dp(12f), dp(11f))
        background = rounded(bgField, 12f, strokeSubtle)
        setOnClickListener { onClick() }
        addView(TextView(this@MainActivity).apply {
            text = value; textSize = 14f; setTextColor(textPrimary)
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        })
        addView(TextView(this@MainActivity).apply { text = "▾"; textSize = 14f; setTextColor(textMuted) })
    }

    private fun rowLabel(s: String) = TextView(this).apply {
        text = s; textSize = 13f; setTextColor(textMuted); setTypeface(typeface, Typeface.BOLD)
    }

    private fun mutedText(s: String) = TextView(this).apply {
        text = s; textSize = 12f; setTextColor(0xFF64748B.toInt())
    }

    private fun divider() = View(this).apply {
        setBackgroundColor(strokeSubtle)
        layoutParams = LinearLayout.LayoutParams(-1, dp(1f))
    }

    private fun segmentedContainer() = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        setPadding(dp(3f), dp(3f), dp(3f), dp(3f))
        background = rounded(bgField, 12f, strokeSubtle)
    }

    private fun segmentBtn(label: String, active: Boolean, onClick: () -> Unit) = TextView(this).apply {
        text = label; textSize = 13f; gravity = Gravity.CENTER
        setTypeface(typeface, if (active) Typeface.BOLD else Typeface.NORMAL)
        setTextColor(if (active) Color.WHITE else textMuted)
        setPadding(0, dp(9f), 0, dp(9f))
        background = if (active) rounded(accentBlue, 9f) else null
        layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        setOnClickListener { onClick() }
    }

    private fun accessRow(title: String, enabled: Boolean, onClick: () -> Unit) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(2f), dp(11f), dp(2f), dp(11f))
        setOnClickListener { onClick() }
        addView(TextView(this@MainActivity).apply {
            text = title; textSize = 14f; setTextColor(textPrimary)
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        })
        addView(TextView(this@MainActivity).apply {
            text = if (enabled) "On" else "Enable"
            textSize = 12.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(if (enabled) accentGreen else 0xFF60A5FA.toInt())
        })
    }

    private fun switchRow(title: String, checked: Boolean, onChange: (Boolean) -> Unit) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(2f), dp(6f), dp(2f), dp(6f))
        addView(TextView(this@MainActivity).apply {
            text = title; textSize = 14f; setTextColor(textPrimary)
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        })
        addView(Switch(this@MainActivity).apply {
            isChecked = checked
            setOnCheckedChangeListener { _, v -> onChange(v) }
        })
    }

    private fun cleanInput(hint: String, value: String, secret: Boolean = false) = EditText(this).apply {
        this.hint = hint; setText(value); isSingleLine = true
        setHintTextColor(0xFF64748B.toInt()); setTextColor(textPrimary); textSize = 14f
        setPadding(dp(12f), dp(10f), dp(12f), dp(10f))
        background = rounded(bgField, 12f, strokeSubtle)
        if (secret) inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
    }

    private fun keySaveRow(field: EditText, btnLabel: String, onSave: () -> Unit) = LinearLayout(this).apply {
        orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
        addView(field, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8f) })
        addView(TextView(this@MainActivity).apply {
            text = btnLabel; textSize = 13f; setTypeface(typeface, Typeface.BOLD); setTextColor(Color.WHITE)
            setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
            background = rounded(accentBlue, 12f)
            setOnClickListener { onSave() }
        })
    }

    private fun pillButton(label: String, color: Int, onClick: () -> Unit) = Button(this).apply {
        text = label; isAllCaps = false; textSize = 15f; setTextColor(Color.WHITE)
        setTypeface(typeface, Typeface.BOLD); gravity = Gravity.CENTER
        background = rounded(color, 16f)
        setPadding(dp(16f), dp(13f), dp(16f), dp(13f))
        setOnClickListener { onClick() }
    }

    private fun lp(top: Int = 0, bottom: Int = 0) =
        LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(top.toFloat()); bottomMargin = dp(bottom.toFloat()) }
}
