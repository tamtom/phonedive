package app.phonedive

import java.util.Locale
import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.role.RoleManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import android.service.quicksettings.TileService
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.Gravity
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.Button
import android.widget.EditText
import android.widget.HorizontalScrollView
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
 * Contextual config (shows only the active provider), segmented controls, instant auto-save,
 * full runtime EN/AR localization (defaulting to EN), zero clutter.
 */
class MainActivity : Activity() {
    private lateinit var prefs: Prefs
    private lateinit var memory: Memory
    private lateinit var chatGptAuth: ChatGptAuth
    private lateinit var skydiveAuth: SkydiveAuth
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    private lateinit var statusDot: View
    private lateinit var statusBadge: TextView
    private lateinit var settingsToggleBtn: TextView
    private lateinit var cockpitPage: LinearLayout
    private lateinit var settingsPage: LinearLayout
    private lateinit var heroSummary: TextView
    private lateinit var setupBanner: LinearLayout
    private lateinit var cockpitMain: LinearLayout
    private var showKeyEntry = false
    private var showRestrictedHelp = false
    private lateinit var quickModelStrip: LinearLayout
    private lateinit var shortcutTipBox: LinearLayout
    private lateinit var starterChipsBox: LinearLayout
    private lateinit var startButton: Button
    private lateinit var permList: LinearLayout
    private lateinit var optionalPermList: LinearLayout
    private lateinit var appLangBar: LinearLayout
    private lateinit var appLangHint: TextView
    private lateinit var providerChips: LinearLayout
    private lateinit var providerConfig: LinearLayout
    private lateinit var micBar: LinearLayout
    private lateinit var micHint: TextView
    private lateinit var busyBar: LinearLayout
    private lateinit var busyHint: TextView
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
    private var showingSettings = false
    private var pendingStartAfterMicGrant = false
    private var micBlocked = false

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

    override fun attachBaseContext(newBase: Context) {
        val lang = Prefs(newBase).appLanguage
        super.attachBaseContext(Strings.localizedContext(newBase, lang))
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBoolean(STATE_SHOWING_SETTINGS, showingSettings)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        prefs = Prefs(this)
        memory = Memory(this)
        chatGptAuth = ChatGptAuth(prefs)
        skydiveAuth = SkydiveAuth(prefs)
        showingSettings = savedInstanceState?.getBoolean(STATE_SHOWING_SETTINGS, false) ?: false

        val isRtl = Strings.isRtl(prefs.appLanguage)
        window.decorView.layoutDirection = if (isRtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutDirection = if (isRtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
            setBackgroundColor(bgPage)
            setPadding(dp(20f), dp(48f), dp(20f), dp(36f))
        }

        // ---- Top Minimal Header ----
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(TextView(this).apply {
            text = getString(R.string.app_name)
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
            setPaddingRelative(dp(7f), 0, 0, 0)
        }
        badgeWrap.addView(statusDot, LinearLayout.LayoutParams(dp(8f), dp(8f)))
        badgeWrap.addView(statusBadge)
        header.addView(badgeWrap, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(8f) })

        settingsToggleBtn = TextView(this).apply {
            text = "⚙"
            textSize = 16f
            setTextColor(textPrimary)
            gravity = Gravity.CENTER
            setPadding(dp(10f), dp(4f), dp(10f), dp(5f))
            background = rounded(bgCard, 20f, strokeSubtle)
            setOnClickListener { setSettingsVisible(!showingSettings) }
        }
        header.addView(settingsToggleBtn)
        root.addView(header, lp(bottom = 16))

        // ==================== PAGE 1: CLEAN 1-SCREEN SKYDIVE COCKPIT ====================
        cockpitPage = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        // Compact Setup Card (ONLY shown while required permissions or keep-alive need attention)
        setupBanner = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        cockpitPage.addView(setupBanner, lp(bottom = 14))
        // The main controls show only after the required setup steps.
        cockpitMain = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }

        // Hero Cockpit Card
        val heroCard = card()
        heroSummary = TextView(this).apply {
            textSize = 13f
            setTextColor(textMuted)
            setPaddingRelative(dp(2f), 0, 0, dp(12f))
        }
        heroCard.addView(heroSummary)
        startButton = pillButton(getString(R.string.btn_start_diving), accentBlue) { handleStartOrStopTap() }
        heroCard.addView(startButton)
        cockpitMain.addView(heroCard, lp(bottom = 14))

        // Quick Run Bar (instant typed command)
        val runWrap = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPaddingRelative(dp(12f), dp(6f), dp(6f), dp(6f))
            background = rounded(bgCard, 16f, strokeSubtle)
        }
        val quickInput = EditText(this).apply {
            hint = getString(R.string.hint_quick_command)
            setHintTextColor(0xFF64748B.toInt())
            setTextColor(textPrimary)
            textSize = 14.5f
            isSingleLine = true
            imeOptions = EditorInfo.IME_ACTION_GO
            background = null
            setPaddingRelative(dp(4f), dp(8f), dp(8f), dp(8f))
        }
        val runBtn = TextView(this).apply {
            text = getString(R.string.btn_run)
            textSize = 13.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(Color.WHITE)
            setPadding(dp(16f), dp(9f), dp(16f), dp(9f))
            background = rounded(accentBlue, 12f)
            setOnClickListener {
                val t = quickInput.text.toString().trim()
                if (t.isEmpty()) return@setOnClickListener
                val svc = AgentService.instance ?: run {
                    Toast.makeText(this@MainActivity, getString(R.string.toast_enable_controls_first), Toast.LENGTH_SHORT).show()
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
        cockpitMain.addView(runWrap, lp(bottom = 14))

        // Compact 1-row Quick Model Switcher
        quickModelStrip = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val modelScroller = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(quickModelStrip)
        }
        cockpitMain.addView(modelScroller, lp(bottom = 16))

        // Dismissible 1-time Quick Settings Tile / Power Button tip (shown once setup is complete)
        shortcutTipBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        cockpitMain.addView(shortcutTipBox, lp(bottom = 14))

        // 1-Tap "Try Saying…" starter chips
        starterChipsBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        cockpitMain.addView(starterChipsBox, lp(bottom = 12))

        cockpitPage.addView(cockpitMain)
        root.addView(cockpitPage)

        // ==================== PAGE 2: SETTINGS (ALL CONFIG, KEYS, VOICE, PERMISSIONS) ====================
        settingsPage = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        val backRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(12f))
        }
        backRow.addView(TextView(this).apply {
            text = getString(R.string.action_back_cockpit)
            textSize = 14f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(0xFF60A5FA.toInt())
            setPaddingRelative(dp(2f), dp(4f), dp(12f), dp(4f))
            setOnClickListener { setSettingsVisible(false) }
        })
        settingsPage.addView(backRow)

        // ---- Section 0: App Language ----
        settingsPage.addView(sectionLabel(getString(R.string.section_app_language)), lp(bottom = 8))
        val appLangCard = card()
        appLangCard.addView(rowLabel(getString(R.string.label_app_language)), lp(bottom = 6))
        appLangBar = segmentedContainer()
        appLangCard.addView(appLangBar, lp(bottom = 6))
        appLangHint = mutedText("")
        appLangCard.addView(appLangHint)
        settingsPage.addView(appLangCard, lp(bottom = 18))

        // ---- Section 1: Model ----
        settingsPage.addView(sectionLabel(getString(R.string.section_model)), lp(bottom = 8))
        val modelCard = card()
        providerChips = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        providerConfig = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(10f), 0, 0)
        }
        modelCard.addView(providerChips)
        modelCard.addView(providerConfig)
        settingsPage.addView(modelCard, lp(bottom = 18))

        // ---- Section 2: Voice & Input ----
        settingsPage.addView(sectionLabel(getString(R.string.section_voice)), lp(bottom = 8))
        val voiceCard = card()
        voiceCard.addView(rowLabel(getString(R.string.label_listening)), lp(bottom = 6))
        micBar = segmentedContainer()
        voiceCard.addView(micBar, lp(bottom = 6))
        micHint = mutedText("")
        voiceCard.addView(micHint, lp(bottom = 14))
        voiceCard.addView(rowLabel(getString(R.string.busy_label)), lp(bottom = 6))
        busyBar = segmentedContainer()
        voiceCard.addView(busyBar, lp(bottom = 6))
        busyHint = mutedText("")
        voiceCard.addView(busyHint, lp(bottom = 14))

        voiceCard.addView(rowLabel(getString(R.string.label_voice_language)), lp(bottom = 6))
        langBar = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        voiceCard.addView(langBar, lp(bottom = 6))
        langHint = mutedText("")
        voiceCard.addView(langHint, lp(bottom = 14))

        voiceCard.addView(rowLabel(getString(R.string.label_pause_sentence)), lp(bottom = 6))
        pauseBar = segmentedContainer()
        voiceCard.addView(pauseBar, lp(bottom = 6))
        pauseHint = mutedText("")
        voiceCard.addView(pauseHint, lp(bottom = 14))

        voiceCard.addView(rowLabel(getString(R.string.label_spoken_replies)), lp(bottom = 6))
        ttsBar = segmentedContainer()
        voiceCard.addView(ttsBar, lp(bottom = 6))
        ttsExtra = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        voiceCard.addView(ttsExtra, lp(bottom = 8))

        voiceCard.addView(divider(), lp(top = 4, bottom = 6))
        voiceCard.addView(switchRow(getString(R.string.switch_volume_ptt), prefs.volumePtt) { prefs.volumePtt = it })
        voiceCard.addView(switchRow(getString(R.string.switch_quiet_after_actions), prefs.quietAfterActions) { prefs.quietAfterActions = it })
        voiceCard.addView(mutedText(getString(R.string.hint_quiet_after_actions)), lp(bottom = 8))
        voiceCard.addView(switchRow(getString(R.string.switch_native_aec), prefs.nativeAecEnabled) {
            prefs.nativeAecEnabled = it
            AgentService.instance?.applySettings()
        })
        voiceCard.addView(mutedText(getString(R.string.hint_native_aec)), lp(bottom = 6))
        settingsPage.addView(voiceCard, lp(bottom = 18))

        // ---- Section 3: Access (Required + Keep Alive) ----
        settingsPage.addView(sectionLabel(getString(R.string.section_required_access)), lp(bottom = 8))
        val accessCard = card()
        permList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        accessCard.addView(permList)
        settingsPage.addView(accessCard, lp(bottom = 14))

        settingsPage.addView(sectionLabel(getString(R.string.section_optional_shortcuts)), lp(bottom = 8))
        val optAccessCard = card()
        optionalPermList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        optAccessCard.addView(optionalPermList)
        settingsPage.addView(optAccessCard, lp(bottom = 18))

        // ---- Section 4: Routines & More ----
        advancedToggle = TextView(this).apply {
            text = getString(R.string.advanced_toggle_closed)
            textSize = 13.5f
            setTextColor(textMuted)
            setPadding(dp(4f), dp(6f), dp(4f), dp(10f))
        }
        settingsPage.addView(advancedToggle)

        advancedBody = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
        }
        advancedToggle.setOnClickListener {
            val show = advancedBody.visibility != View.VISIBLE
            advancedBody.visibility = if (show) View.VISIBLE else View.GONE
            advancedToggle.text = getString(if (show) R.string.advanced_toggle_open else R.string.advanced_toggle_closed)
        }

        // Capabilities card inside collapsible section
        val capCard = card()
        capCard.addView(switchRow(getString(R.string.cap_teleport), prefs.teleportEnabled) { prefs.teleportEnabled = it })
        capCard.addView(switchRow(getString(R.string.cap_som), prefs.setOfMarks) { prefs.setOfMarks = it })
        capCard.addView(switchRow(getString(R.string.cap_macro), prefs.macroReplayEnabled) { prefs.macroReplayEnabled = it })
        capCard.addView(switchRow(getString(R.string.cap_brain), prefs.phoneBrainEnabled) { prefs.phoneBrainEnabled = it })
        capCard.addView(switchRow(getString(R.string.cap_fast_capture), prefs.fastScreenCapture) { prefs.fastScreenCapture = it })
        capCard.addView(mutedText(getString(R.string.hint_fast_capture)), lp(bottom = 4))
        val langField = cleanInput(getString(R.string.hint_speech_languages), prefs.languages)
        langField.setOnFocusChangeListener { _, has ->
            if (!has) prefs.languages = langField.text.toString().replace(" ", "").ifEmpty { "en-US,ar-JO" }
        }
        capCard.addView(langField, lp(top = 8))
        advancedBody.addView(capCard, lp(bottom = 14))

        // Teach-by-Showing card
        val routineCard = card()
        routineCard.addView(rowLabel(getString(R.string.label_routines)), lp(bottom = 8))
        val recRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val macroName = cleanInput(getString(R.string.hint_name), "")
        val recBtn = TextView(this).apply {
            text = getString(R.string.btn_record); textSize = 13f; setTypeface(typeface, Typeface.BOLD); setTextColor(Color.WHITE)
            setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
            background = rounded(accentRed, 12f)
            setOnClickListener {
                val svc = AgentService.instance ?: run {
                    Toast.makeText(this@MainActivity, getString(R.string.toast_enable_controls_first), Toast.LENGTH_SHORT).show()
                    return@setOnClickListener
                }
                val name = macroName.text.toString().trim().ifEmpty { getString(R.string.routine_default_name, memory.allMacros().size + 1) }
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
        noteCard.addView(rowLabel(getString(R.string.label_app_notes)), lp(bottom = 8))
        val noteApp = cleanInput(getString(R.string.hint_app_or_global), "global")
        val noteText = cleanInput(getString(R.string.hint_note), "")
        noteCard.addView(noteApp, lp(bottom = 6))
        val saveNoteRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val saveNoteBtn = TextView(this).apply {
            text = getString(R.string.btn_add); textSize = 13f; setTypeface(typeface, Typeface.BOLD); setTextColor(Color.WHITE)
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

        settingsPage.addView(advancedBody)
        root.addView(settingsPage)

        setContentView(ScrollView(this).apply {
            setBackgroundColor(bgPage)
            addView(root)
        })
        setSettingsVisible(showingSettings)
    }

    private fun setSettingsVisible(show: Boolean) {
        showingSettings = show
        cockpitPage.visibility = if (show) View.GONE else View.VISIBLE
        settingsPage.visibility = if (show) View.VISIBLE else View.GONE
        settingsToggleBtn.text = if (show) getString(R.string.action_done) else "⚙"
        settingsToggleBtn.textSize = if (show) 13f else 16f
    }

    @Deprecated("Deprecated in Java")
    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (showingSettings) {
            setSettingsVisible(false)
        } else {
            super.onBackPressed()
        }
    }

    private fun handleStartOrStopTap() {
        val svc = AgentService.instance ?: run {
            openAccessibilitySettings()
            return
        }
        if (svc.sessionOn) {
            svc.endSession("hub")
            refresh()
            return
        }
        if (!prefs.hasActiveCredentials) {
            refresh()
            return
        }
        val wantVoice = prefs.micMode != "type"
        val hasMic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        if (wantVoice && !hasMic) {
            pendingStartAfterMicGrant = true
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS), REQ_MIC_AND_START)
            return
        }
        launchSessionWithOptionalProjection(svc, wantVoice)
    }

    private fun launchSessionWithOptionalProjection(svc: AgentService, wantVoice: Boolean) {
        val wantProjection = ((prefs.provider == "skydive" && prefs.skydiveSignedIn) || prefs.fastScreenCapture) &&
            !svc.projectionStream.isActive && svc.pendingProjectionIntent == null
        if (wantProjection) {
            val mgr = getSystemService(android.media.projection.MediaProjectionManager::class.java)
            if (mgr != null) {
                pendingProjectionVoice = wantVoice
                startActivityForResult(mgr.createScreenCaptureIntent(), REQ_MEDIA_PROJECTION)
                return
            }
        }
        svc.startSession(listenNow = wantVoice)
        moveTaskToBack(true)
        refresh()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_MEDIA_PROJECTION) {
            val svc = AgentService.instance ?: return
            val grant = if (resultCode == RESULT_OK) data else null
            svc.startSession(listenNow = pendingProjectionVoice, projectionIntent = grant)
            moveTaskToBack(true)
            refresh()
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_MIC_AND_START && pendingStartAfterMicGrant) {
            pendingStartAfterMicGrant = false
            val granted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            AgentService.instance?.let { svc ->
                launchSessionWithOptionalProjection(svc, granted && prefs.micMode != "type")
            }
        }
        if (requestCode == REQ_SETUP_MIC &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED &&
            !shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO)
        ) {
            // Android does not show the dialog again after a permanent refusal.
            micBlocked = true
        }
        refresh()
    }

    /** Opens the Accessibility settings. The service brings PhoneDive back when the user turns it on. */
    private fun openAccessibilitySettings() {
        prefs.accessSetupAt = System.currentTimeMillis()
        // These extras make the Settings app scroll to the PhoneDive entry and highlight it.
        val entry = "$packageName/${AgentService::class.java.name}"
        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
            putExtra(":settings:fragment_args_key", entry)
            putExtra(":settings:show_fragment_args", Bundle().apply { putString(":settings:fragment_args_key", entry) })
        })
    }

    private fun openAppInfo() {
        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
    }

    private fun isBatteryUnrestricted(): Boolean {
        val pm = getSystemService(PowerManager::class.java) ?: return true
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    private fun requestUnrestrictedBattery() {
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
        try {
            startActivity(direct)
        } catch (_: Exception) {
            try { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) } catch (_: Exception) {}
        }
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
        val mic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val on = AgentService.instance?.sessionOn == true

        (statusDot.background as GradientDrawable).setColor(when {
            on -> accentGreen
            access && mic -> accentBlue
            else -> accentRed
        })
        statusBadge.text = getString(when {
            on -> R.string.status_active
            access && mic -> R.string.status_ready
            else -> R.string.status_setup
        })

        val providerTitle = when (prefs.provider) {
            "skydive" -> "Skydive"
            "gemini_live" -> "Gemini Live"
            "openai_realtime" -> "OpenAI Realtime"
            "openrouter" -> "OpenRouter"
            "chatgpt" -> "ChatGPT"
            "deepseek" -> "DeepSeek"
            "gemini_flash" -> "Gemini Flash"
            "claude" -> "Claude"
            else -> prefs.provider
        }
        val micTitle = getString(when (prefs.micMode) {
            "live" -> R.string.mic_live_full
            "wake" -> R.string.mic_wake
            "type" -> R.string.mic_type_full
            else -> R.string.mic_smart_full
        })
        val langTitle = VoiceLanguages.displayName(prefs.languageMode, getString(R.string.lang_auto))
        heroSummary.text = "$providerTitle · $micTitle · $langTitle"

        startButton.text = getString(when {
            !access -> R.string.btn_enable_controls
            on -> R.string.btn_stop_session
            else -> R.string.btn_start_diving
        })
        startButton.background = rounded(when {
            !access -> 0xFF334155.toInt()
            on -> accentRed
            else -> accentBlue
        }, 16f)

        renderSetupBanner(access, mic)
        cockpitMain.visibility = if (on || !setupRequired(access, mic)) View.VISIBLE else View.GONE
        renderQuickModelStrip()
        renderShortcutTip(access, mic)
        renderStarterChips()
        renderAppLanguageControls()
        renderProviders()
        renderVoiceControls()
        renderPermissions()
        renderMemory()
    }

    private fun renderAppLanguageControls() {
        appLangBar.removeAllViews()
        listOf(
            Strings.LANG_EN to getString(R.string.lang_english),
            Strings.LANG_AR to getString(R.string.lang_arabic),
        ).forEach { (code, label) ->
            appLangBar.addView(segmentBtn(label, prefs.appLanguage == code) {
                if (prefs.appLanguage == code) return@segmentBtn
                prefs.appLanguage = code
                PhoneDiveWidget.updateAll(this)
                TileService.requestListeningState(this, ComponentName(this, StartTile::class.java))
                AgentService.instance?.applySettings()
                recreate()
            })
        }
        appLangHint.text = getString(
            if (prefs.appLanguage == Strings.LANG_AR) R.string.hint_app_language_ar else R.string.hint_app_language_en
        )
    }

    private enum class SetupStep(val titleRes: Int) {
        MIC(R.string.setup_step_mic),
        AI(R.string.setup_step_ai),
        ACCESS(R.string.setup_step_access),
    }

    /** The required steps in order, easiest first. Type Only mode needs no microphone. */
    private fun setupSteps(access: Boolean, mic: Boolean): List<Pair<SetupStep, Boolean>> = buildList {
        if (prefs.micMode != "type") add(SetupStep.MIC to mic)
        add(SetupStep.AI to prefs.hasActiveCredentials)
        add(SetupStep.ACCESS to access)
    }

    private fun setupRequired(access: Boolean, mic: Boolean) = setupSteps(access, mic).any { !it.second }

    /** The setup shows one step at a time. The battery step is optional and comes last. */
    private fun renderSetupBanner(access: Boolean, mic: Boolean) {
        setupBanner.removeAllViews()
        val steps = setupSteps(access, mic)
        val current = steps.indexOfFirst { !it.second }
        if (current < 0) {
            if (isBatteryUnrestricted() || prefs.dismissedBatteryTip) {
                setupBanner.visibility = View.GONE
            } else {
                setupBanner.visibility = View.VISIBLE
                setupBanner.addView(batteryTipCard())
            }
            return
        }
        if (mic) micBlocked = false
        setupBanner.visibility = View.VISIBLE
        val box = card()
        box.addView(TextView(this).apply {
            text = getString(R.string.setup_title); textSize = 19f; setTextColor(textPrimary); setTypeface(typeface, Typeface.BOLD)
        })
        box.addView(TextView(this).apply {
            text = getString(R.string.setup_step_of, current + 1, steps.size); textSize = 12.5f; setTextColor(textMuted)
            setTypeface(typeface, Typeface.BOLD)
        }, lp(top = 2, bottom = 10))
        val bar = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        steps.forEachIndexed { i, (_, done) ->
            bar.addView(View(this).apply {
                background = rounded(if (done) accentGreen else if (i == current) accentBlue else strokeSubtle, 2f)
            }, LinearLayout.LayoutParams(0, dp(4f), 1f).apply { if (i < steps.size - 1) marginEnd = dp(6f) })
        }
        box.addView(bar, lp(bottom = 12))
        steps.forEachIndexed { i, (step, done) ->
            if (i == current) {
                box.addView(currentStepView(step), lp(bottom = 8))
            } else {
                box.addView(TextView(this).apply {
                    text = (if (done) "✓  " else "○  ") + getString(step.titleRes)
                    textSize = 14f
                    setTextColor(if (done) accentGreen else textMuted)
                    setPadding(dp(2f), dp(6f), dp(2f), dp(6f))
                }, lp(bottom = 4))
            }
        }
        setupBanner.addView(box)
    }

    private fun currentStepView(step: SetupStep) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14f), dp(12f), dp(14f), dp(12f))
        background = rounded(bgField, 14f, accentBlue)
        addView(TextView(this@MainActivity).apply {
            text = getString(step.titleRes); textSize = 16f; setTextColor(textPrimary); setTypeface(typeface, Typeface.BOLD)
        }, lp(bottom = 4))
        when (step) {
            SetupStep.MIC -> {
                addView(setupDetail(getString(if (micBlocked) R.string.setup_mic_blocked_desc else R.string.setup_mic_desc)), lp(bottom = 10))
                addView(pillButton(getString(if (micBlocked) R.string.btn_open_app_settings else R.string.btn_allow_mic), accentBlue) {
                    if (micBlocked) openAppInfo()
                    else requestPermissions(
                        arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS), REQ_SETUP_MIC
                    )
                })
                if (micBlocked) {
                    addView(setupLink(getString(R.string.link_type_instead)) { prefs.micMode = "type"; refresh() }, lp(top = 6))
                }
            }
            SetupStep.AI -> {
                addView(setupDetail(getString(R.string.setup_ai_desc)), lp(bottom = 10))
                addView(pillButton(getString(R.string.btn_signin_chatgpt), 0xFF10A37F.toInt()) {
                    scope.launch {
                        Toast.makeText(this@MainActivity, getString(R.string.toast_opening_chatgpt), Toast.LENGTH_SHORT).show()
                        runCatching { chatGptAuth.signIn(this@MainActivity) }
                            .onSuccess { prefs.provider = "chatgpt"; refresh() }
                            .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                    }
                })
                if (showKeyEntry) {
                    val keyField = cleanInput(getString(R.string.hint_paste_gemini_key), "", secret = true)
                    addView(keySaveRow(keyField, getString(R.string.btn_save)) {
                        keyField.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                            prefs.geminiKey = it
                            if (!prefs.hasActiveCredentials) prefs.provider = "gemini_live"
                            refresh()
                        }
                    }, lp(top = 10))
                    addView(setupLink(getString(R.string.link_get_free_gemini_key)) {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://aistudio.google.com/apikey")))
                    }, lp(top = 6))
                } else {
                    addView(setupLink(getString(R.string.link_use_skydive)) {
                        scope.launch {
                            Toast.makeText(this@MainActivity, getString(R.string.skydive_opening), Toast.LENGTH_SHORT).show()
                            runCatching { skydiveAuth.signIn(this@MainActivity) }
                                .onSuccess { prefs.provider = "skydive"; refresh() }
                                .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                        }
                    }, lp(top = 6))
                    addView(setupLink(getString(R.string.link_use_free_gemini_key)) { showKeyEntry = true; refresh() }, lp(top = 4))
                }
            }
            SetupStep.ACCESS -> {
                val guide = AccessGuide.current()
                val descRes = if (guide.isSamsung) R.string.setup_access_desc_samsung else R.string.setup_access_desc
                addView(setupDetail(getString(descRes)), lp(bottom = 10))
                addView(pillButton(getString(R.string.btn_open_accessibility), accentBlue) { openAccessibilitySettings() })
                if (showRestrictedHelp) {
                    addView(setupDetail(getString(R.string.setup_restricted_desc)), lp(top = 10, bottom = 8))
                    addView(setupLink(getString(R.string.link_open_app_info)) { openAppInfo() })
                } else {
                    addView(setupLink(getString(R.string.link_switch_grey)) { showRestrictedHelp = true; refresh() }, lp(top = 6))
                }
            }
        }
    }

    private fun batteryTipCard() = card().apply {
        addView(TextView(this@MainActivity).apply {
            text = getString(R.string.battery_tip_title); textSize = 15f
            setTextColor(textPrimary); setTypeface(typeface, Typeface.BOLD)
        }, lp(bottom = 4))
        addView(setupDetail(getString(R.string.battery_tip_desc)), lp(bottom = 10))
        addView(pillButton(getString(R.string.btn_allow), accentBlue) { requestUnrestrictedBattery() })
        addView(setupLink(getString(R.string.btn_not_now)) { prefs.dismissedBatteryTip = true; refresh() }, lp(top = 6))
    }

    private fun setupDetail(s: String) = TextView(this).apply {
        text = s; textSize = 13.5f; setTextColor(textMuted); setLineSpacing(dp(2f).toFloat(), 1f)
    }

    private fun setupLink(s: String, onClick: () -> Unit) = TextView(this).apply {
        text = s; textSize = 13f; gravity = Gravity.CENTER
        setTypeface(typeface, Typeface.BOLD); setTextColor(0xFF38BDF8.toInt())
        setPadding(dp(8f), dp(8f), dp(8f), dp(8f))
        setOnClickListener { onClick() }
    }

    private fun renderShortcutTip(access: Boolean, mic: Boolean) {
        shortcutTipBox.removeAllViews()
        val batteryCardShows = !isBatteryUnrestricted() && !prefs.dismissedBatteryTip
        if (!access || !mic || !prefs.hasActiveCredentials || prefs.dismissedShortcutTip || batteryCardShows) {
            shortcutTipBox.visibility = View.GONE
            return
        }
        shortcutTipBox.visibility = View.VISIBLE
        val tipCard = card()
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.TOP }
        val textCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8f) }
        }
        textCol.addView(TextView(this).apply {
            text = getString(R.string.shortcut_tip_title)
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(textPrimary)
        })
        textCol.addView(TextView(this).apply {
            text = getString(R.string.shortcut_tip_desc)
            textSize = 12f
            setTextColor(textMuted)
            setPadding(0, dp(2f), 0, 0)
        })
        row.addView(textCol)
        row.addView(TextView(this).apply {
            text = "✕"
            textSize = 13f
            setTextColor(textMuted)
            setPaddingRelative(dp(8f), dp(2f), dp(4f), dp(4f))
            setOnClickListener { prefs.dismissedShortcutTip = true; renderShortcutTip(access, mic) }
        })
        tipCard.addView(row)
        shortcutTipBox.addView(tipCard)
    }

    private fun renderStarterChips() {
        starterChipsBox.removeAllViews()
        starterChipsBox.addView(sectionLabel(getString(R.string.section_try_saying)), lp(bottom = 8))
        val items = listOf(
            getString(R.string.starter_open_youtube),
            getString(R.string.starter_battery),
            getString(R.string.starter_open_settings),
            getString(R.string.starter_open_whatsapp),
        )
        for (pair in items.chunked(2)) {
            val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
            pair.forEachIndexed { idx, prompt ->
                row.addView(TextView(this).apply {
                    text = prompt
                    textSize = 13f
                    setTypeface(typeface, Typeface.BOLD)
                    setTextColor(textPrimary)
                    setPadding(dp(12f), dp(11f), dp(12f), dp(11f))
                    background = rounded(bgCard, 13f, strokeSubtle)
                    layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply {
                        if (idx == 0 && pair.size > 1) marginEnd = dp(8f)
                    }
                    setOnClickListener {
                        val svc = AgentService.instance ?: run {
                            Toast.makeText(this@MainActivity, getString(R.string.toast_enable_accessibility_first), Toast.LENGTH_SHORT).show()
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            return@setOnClickListener
                        }
                        if (!prefs.hasActiveCredentials) {
                            setSettingsVisible(true)
                            return@setOnClickListener
                        }
                        if (!svc.sessionOn) svc.startSession(listenNow = false)
                        moveTaskToBack(true)
                        svc.agent.handle(prompt)
                    }
                })
            }
            starterChipsBox.addView(row, lp(bottom = 8))
        }
    }

    private fun renderQuickModelStrip() {
        quickModelStrip.removeAllViews()
        val items = listOf(
            "skydive" to "Skydive",
            "gemini_live" to "Gemini Live",
            "openai_realtime" to "OpenAI Realtime",
            "openrouter" to "OpenRouter",
            "chatgpt" to "ChatGPT",
            "deepseek" to "DeepSeek",
            "gemini_flash" to "Gemini Flash",
            "claude" to "Claude",
        )
        for ((id, label) in items) {
            val active = prefs.provider == id
            quickModelStrip.addView(TextView(this).apply {
                text = label
                textSize = 12.5f
                setTypeface(typeface, Typeface.BOLD)
                setTextColor(if (active) Color.WHITE else textMuted)
                setPadding(dp(13f), dp(8f), dp(13f), dp(8f))
                background = rounded(if (active) accentBlue else bgCard, 20f, if (active) accentBlue else strokeSubtle)
                setOnClickListener {
                    prefs.provider = id
                    if ((id == "skydive" || id == "gemini_live" || id == "openai_realtime") && prefs.micMode == "smart") {
                        prefs.micMode = "live"
                    }
                    AgentService.instance?.applySettings()
                    refresh()
                }
            }, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(8f) })
        }
    }

    // ---- Contextual Provider Selector (Shows ONLY selected provider's settings!) ----

    private fun renderProviders() {
        providerChips.removeAllViews()
        val items = listOf(
            Triple("skydive", "Skydive", getString(if (prefs.skydiveSignedIn) R.string.provider_tag_connected else R.string.provider_tag_skydive_webrtc)),
            Triple("gemini_live", "Gemini Live", getString(R.string.provider_tag_free_voice_vision)),
            Triple("openai_realtime", "OpenAI Realtime", getString(if (prefs.openaiKey != null) R.string.provider_tag_voice_vision else R.string.provider_tag_api_key)),
            Triple("openrouter", "OpenRouter", getString(if (prefs.openrouterKey != null) R.string.provider_tag_ready else R.string.provider_tag_100_models)),
            Triple("chatgpt", "ChatGPT", getString(if (prefs.chatGptSignedIn) R.string.provider_tag_connected else R.string.provider_tag_your_plan)),
            Triple("deepseek", "DeepSeek Flash", getString(if (prefs.deepseekKey != null) R.string.provider_tag_ready else R.string.provider_tag_api_key)),
            Triple("gemini_flash", "Gemini 3.8 Flash", getString(R.string.provider_tag_free_api)),
            Triple("claude", "Claude", getString(R.string.provider_tag_local_bridge)),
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
            "skydive" -> {
                val btnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
                val signBtn = pillButton(
                    getString(if (prefs.skydiveSignedIn) R.string.skydive_reconnect else R.string.skydive_sign_in),
                    accentGreen,
                ) {
                    scope.launch {
                        Toast.makeText(this@MainActivity, getString(R.string.skydive_opening), Toast.LENGTH_SHORT).show()
                        runCatching { skydiveAuth.signIn(this@MainActivity) }
                            .onSuccess {
                                Toast.makeText(this@MainActivity, getString(R.string.skydive_signed_in), Toast.LENGTH_SHORT).show()
                                AgentService.instance?.applySettings()
                                refresh()
                            }
                            .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                    }
                }
                btnRow.addView(signBtn, LinearLayout.LayoutParams(0, -2, 1f))
                if (prefs.skydiveSignedIn) {
                    btnRow.addView(pillButton(getString(R.string.btn_sign_out), accentRed) {
                        skydiveAuth.signOut()
                        AgentService.instance?.applySettings()
                        refresh()
                    }, LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(8f) })
                }
                providerConfig.addView(btnRow, lp(bottom = 8))
                providerConfig.addView(mutedText(getString(R.string.skydive_note)))
            }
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
                providerConfig.addView(mutedText(getString(R.string.openai_rt_desc)), lp(bottom = 10))
                val key = cleanInput(getString(if (prefs.openaiKey != null) R.string.hint_key_saved_update else R.string.hint_openai_key), "", secret = true)
                providerConfig.addView(keySaveRow(key, getString(R.string.btn_save)) {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.openaiKey = it; key.setText(""); key.hint = getString(R.string.hint_key_saved)
                        AgentService.instance?.applySettings()
                        Toast.makeText(this, getString(R.string.toast_openai_key_saved), Toast.LENGTH_SHORT).show()
                        renderProviders()
                    }
                })
            }
            "openrouter" -> {
                val savedKey = prefs.openrouterKey
                val hint = if (!savedKey.isNullOrBlank()) {
                    getString(R.string.hint_key_saved_last4_fmt, savedKey.takeLast(4))
                } else {
                    getString(R.string.hint_openrouter_key)
                }
                val keyField = cleanInput(hint, "", secret = true)
                providerConfig.addView(keySaveRow(keyField, getString(R.string.btn_save)) {
                    keyField.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.openrouterKey = it
                        keyField.setText("")
                        AgentService.instance?.applySettings()
                        Toast.makeText(this, getString(R.string.toast_openrouter_key_saved), Toast.LENGTH_SHORT).show()
                        renderProviders()
                    }
                }, lp(bottom = 6))
                val keyActions = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
                keyActions.addView(TextView(this).apply {
                    text = getString(R.string.link_get_openrouter_key)
                    textSize = 12.5f
                    setTypeface(typeface, Typeface.BOLD)
                    setTextColor(0xFF38BDF8.toInt())
                    setPadding(0, dp(4f), dp(12f), dp(6f))
                    layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
                    setOnClickListener { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://openrouter.ai/keys"))) }
                })
                if (!savedKey.isNullOrBlank()) {
                    keyActions.addView(TextView(this).apply {
                        text = getString(R.string.btn_remove)
                        textSize = 12.5f
                        setTypeface(typeface, Typeface.BOLD)
                        setTextColor(accentRed)
                        setPadding(dp(8f), dp(4f), 0, dp(6f))
                        setOnClickListener {
                            prefs.openrouterKey = null
                            Toast.makeText(this@MainActivity, getString(R.string.toast_key_removed), Toast.LENGTH_SHORT).show()
                            renderProviders()
                        }
                    })
                }
                providerConfig.addView(keyActions, lp(bottom = 6))
                addOpenRouterModelPickers()
                addThinkingPicker()
            }
            "chatgpt" -> {
                val btn = pillButton(
                    getString(if (prefs.chatGptSignedIn) R.string.btn_sign_out else R.string.btn_signin_chatgpt),
                    if (prefs.chatGptSignedIn) 0xFF334155.toInt() else 0xFF10A37F.toInt()
                ) {
                    if (prefs.chatGptSignedIn) {
                        scope.launch { chatGptAuth.signOut(); refresh() }
                    } else {
                        scope.launch {
                            Toast.makeText(this@MainActivity, getString(R.string.toast_opening_chatgpt), Toast.LENGTH_SHORT).show()
                            runCatching { chatGptAuth.signIn(this@MainActivity) }
                                .onSuccess { refresh() }
                                .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                        }
                    }
                }
                providerConfig.addView(btn, lp(bottom = 8))
                addChatGptModelPickers()
                addThinkingPicker()
                providerConfig.addView(mutedText(getString(R.string.skydive_desktop)).apply {
                    setOnClickListener {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://help.openai.com/en/articles/20001745-using-skydive-on-mac-and-windows")))
                    }
                })
            }
            "gemini_live", "gemini_flash" -> {
                if (prefs.provider == "gemini_live") {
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
                    providerConfig.addView(mutedText(getString(R.string.live_reasoning)))
                    val reasoning = segmentedContainer()
                    listOf("MINIMAL" to R.string.live_minimal, "LOW" to R.string.live_low, "MEDIUM" to R.string.live_medium).forEach { (level, label) ->
                        reasoning.addView(segmentBtn(getString(label), prefs.geminiLiveReasoning == level) {
                            prefs.geminiLiveReasoning = level
                            AgentService.instance?.applySettings()
                            renderProviders()
                        })
                    }
                    providerConfig.addView(reasoning, lp(bottom = 6))
                    providerConfig.addView(mutedText(getString(when (prefs.geminiLiveModel) {
                        "gemini-live-1" -> R.string.gemini_live_model_1_desc
                        "gemini-4-live" -> R.string.gemini_live_model_4_desc
                        else -> R.string.gemini_live_model_custom_desc
                    })), lp(bottom = 10))
                }
                val key = cleanInput(getString(if (prefs.geminiKey != null) R.string.hint_key_saved_update else R.string.hint_gemini_key), "", secret = true)
                providerConfig.addView(keySaveRow(key, getString(R.string.btn_save)) {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.geminiKey = it; key.setText(""); key.hint = getString(R.string.hint_key_saved)
                        Toast.makeText(this, getString(R.string.toast_gemini_key_saved), Toast.LENGTH_SHORT).show()
                    }
                })
                if (prefs.provider == "gemini_flash") addThinkingPicker()
            }
            "deepseek" -> {
                val key = cleanInput(getString(if (prefs.deepseekKey != null) R.string.hint_key_saved_update else R.string.hint_deepseek_key), "", secret = true)
                providerConfig.addView(keySaveRow(key, getString(R.string.btn_save)) {
                    key.text.toString().trim().takeIf { it.isNotEmpty() }?.let {
                        prefs.deepseekKey = it; key.setText(""); key.hint = getString(R.string.hint_key_saved)
                        Toast.makeText(this, getString(R.string.toast_deepseek_key_saved), Toast.LENGTH_SHORT).show()
                    }
                })
                addThinkingPicker()
            }
            "claude" -> {
                val m = cleanInput(getString(R.string.hint_claude_model), prefs.claudeModel)
                val e = cleanInput(getString(R.string.hint_claude_effort), prefs.claudeEffort)
                val u = cleanInput(getString(R.string.hint_bridge_url), prefs.bridgeUrl)
                providerConfig.addView(m, lp(bottom = 6))
                providerConfig.addView(e, lp(bottom = 6))
                providerConfig.addView(keySaveRow(u, getString(R.string.btn_save)) {
                    prefs.claudeModel = m.text.toString().trim().ifEmpty { "sonnet" }
                    prefs.claudeEffort = e.text.toString().trim().ifEmpty { "low" }
                    prefs.bridgeUrl = u.text.toString().trim().ifEmpty { "http://127.0.0.1:8765" }
                    Toast.makeText(this, getString(R.string.toast_saved), Toast.LENGTH_SHORT).show()
                })
            }
        }
        // Global Automatic Backup Failover selector (for all turn-based providers)
        if (prefs.provider != "skydive" && prefs.provider != "gemini_live" && prefs.provider != "openai_realtime") {
            addBackupProviderPicker()
        }
    }

    // ---- Segmented Voice & TTS Controls ----

    private fun renderVoiceControls() {
        micBar.removeAllViews()
        listOf(
            "smart" to getString(R.string.mic_smart),
            "wake" to getString(R.string.mic_wake),
            "live" to getString(R.string.mic_live),
            "type" to getString(R.string.mic_type),
        ).forEach { (id, label) ->
            micBar.addView(segmentBtn(label, prefs.micMode == id) {
                prefs.micMode = id
                AgentService.instance?.applySettings()
                renderVoiceControls()
            })
        }
        micHint.text = getString(when (prefs.micMode) {
            "wake" -> R.string.mic_hint_wake
            "live" -> R.string.mic_hint_live
            "type" -> R.string.mic_hint_type
            else -> R.string.mic_hint_smart
        })

        busyBar.removeAllViews()
        listOf("steer" to getString(R.string.busy_steer), "queue" to getString(R.string.busy_queue)).forEach { (id, label) ->
            busyBar.addView(segmentBtn(label, prefs.whileBusy == id) {
                prefs.whileBusy = id
                renderVoiceControls()
            })
        }
        busyHint.text = getString(if (prefs.whileBusy == "queue") R.string.busy_queue_hint else R.string.busy_steer_hint)

        langBar.removeAllViews()
        val autoLabel = getString(R.string.lang_auto)
        val currentLangCode = prefs.languageMode
        val currentLangDisplay = VoiceLanguages.displayName(currentLangCode, autoLabel)
        langBar.addView(pickerField(currentLangDisplay) {
            val presets = VoiceLanguages.presets
            val labels = presets.map { opt ->
                when {
                    opt.code == VoiceLanguages.AUTO_CODE -> autoLabel
                    opt.nativeName.equals(opt.englishName, ignoreCase = true) -> opt.nativeName
                    else -> "${opt.nativeName} (${opt.englishName})"
                }
            } + getString(R.string.option_other_language)
            val checked = presets.indexOfFirst { it.code == currentLangCode }
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(getString(R.string.dialog_voice_language_title))
                .setSingleChoiceItems(labels.toTypedArray(), checked) { d, which ->
                    d.dismiss()
                    if (which < presets.size) {
                        prefs.languageMode = presets[which].code
                        AgentService.instance?.applySettings()
                        refresh()
                    } else {
                        askCustomVoiceLanguage()
                    }
                }
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show()
        })
        langHint.text = if (currentLangCode == VoiceLanguages.AUTO_CODE) {
            getString(R.string.lang_hint_auto)
        } else {
            getString(R.string.lang_hint_locked_fmt, currentLangDisplay)
        }

        pauseBar.removeAllViews()
        val pauses = listOf(800, 1200, 1800, 2500)
        (pauses + prefs.pauseMs).distinct().sorted().forEach { ms ->
            pauseBar.addView(segmentBtn(getString(R.string.pause_seconds_fmt, ms / 1000f), prefs.pauseMs == ms) {
                prefs.pauseMs = ms
                renderVoiceControls()
            })
        }
        pauseHint.text = getString(when {
            prefs.geminiKey.isNullOrBlank() -> R.string.pause_hint_no_key
            AgentService.instance?.voice?.engineName == "android" -> R.string.pause_hint_android_fallback
            else -> R.string.pause_hint_gemini
        })

        ttsBar.removeAllViews()
        listOf(
            "off" to getString(R.string.tts_off),
            "gemini_tts" to getString(R.string.tts_gemini),
            "system" to getString(R.string.tts_system),
        ).forEach { (id, label) ->
            ttsBar.addView(segmentBtn(label, prefs.ttsMode == id) {
                prefs.ttsMode = id
                renderVoiceControls()
            })
        }
        ttsExtra.removeAllViews()
        if (prefs.ttsMode == "system") {
            ttsExtra.addView(TextView(this).apply {
                text = getString(R.string.link_offline_voice)
                textSize = 12.5f
                setTextColor(0xFF60A5FA.toInt())
                setPaddingRelative(dp(2f), dp(4f), 0, dp(4f))
                setOnClickListener {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://k2-fsa.github.io/sherpa/onnx/tts/apk-engine.html")))
                }
            })
        }
    }

    // ---- Compact Permission Rows ----

    private fun renderPermissions() {
        permList.removeAllViews()
        optionalPermList.removeAllViews()
        val access = AgentService.instance != null
        val mic = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val battery = isBatteryUnrestricted()
        val assist = getSystemService(RoleManager::class.java)?.isRoleHeld(RoleManager.ROLE_ASSISTANT) == true
        val notif = PhoneBrain.isEnabled(this)

        permList.addView(accessRow(getString(R.string.perm_accessibility), access) {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        })
        permList.addView(divider())
        permList.addView(accessRow(getString(R.string.perm_microphone), mic) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS), 1)
        })
        permList.addView(divider())
        permList.addView(accessRow(getString(R.string.perm_battery), battery) {
            requestUnrestrictedBattery()
        })

        optionalPermList.addView(accessRow(getString(R.string.perm_assistant), assist) {
            val rm = getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) {
                startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT), 42)
            } else startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
        })
        optionalPermList.addView(divider())
        optionalPermList.addView(accessRow(getString(R.string.perm_notifications), notif) {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        })
    }

    private fun renderMemory() {
        macrosContainer.removeAllViews()
        val macros = memory.allMacros()
        if (macros.isEmpty()) macrosContainer.addView(mutedText(getString(R.string.empty_routines)))
        else macros.take(8).forEach { m ->
            val r = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4f), 0, dp(4f)) }
            r.addView(TextView(this).apply {
                text = "${m.name} (${m.steps.size})"; textSize = 13f; setTextColor(textPrimary)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            })
            r.addView(TextView(this).apply {
                text = "✕"; textSize = 13f; setTextColor(accentRed); setPaddingRelative(dp(8f), dp(2f), dp(4f), dp(2f))
                setOnClickListener { memory.deleteMacro(m.name); renderMemory() }
            })
            macrosContainer.addView(r)
        }

        notesContainer.removeAllViews()
        val notes = memory.allAppNotes()
        if (notes.isEmpty()) notesContainer.addView(mutedText(getString(R.string.empty_notes)))
        else notes.forEach { (k, v) ->
            val r = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL; setPadding(0, dp(4f), 0, dp(4f)) }
            r.addView(TextView(this).apply {
                text = "$k: $v"; textSize = 13f; setTextColor(textPrimary)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
            })
            r.addView(TextView(this).apply {
                text = "✕"; textSize = 13f; setTextColor(accentRed); setPaddingRelative(dp(8f), dp(2f), dp(4f), dp(2f))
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
        setTypeface(typeface, Typeface.BOLD); setPaddingRelative(dp(4f), 0, 0, 0)
    }

    /** Adaptive reasoning selector for turn-based models. */
    private fun addThinkingPicker() {
        providerConfig.addView(rowLabel(getString(R.string.label_thinking)), lp(top = 10, bottom = 6))
        val bar = segmentedContainer()
        val options = listOf(
            "auto" to getString(R.string.thinking_auto),
            "off" to getString(R.string.thinking_off),
            "low" to getString(R.string.thinking_low),
        )
        for ((value, label) in options) {
            bar.addView(segmentBtn(label, prefs.thinkingMode == value) {
                prefs.thinkingMode = value
                renderProviders()
            })
        }
        providerConfig.addView(bar, lp(bottom = 4))
        providerConfig.addView(mutedText(getString(when (prefs.thinkingMode) {
            "off" -> R.string.thinking_hint_off
            "low" -> R.string.thinking_hint_low
            else -> R.string.thinking_hint_auto
        })), lp(bottom = 6))
    }

    private fun addOpenRouterModelPickers() {
        val models = prefs.openrouterModels
        val mainId = prefs.openrouterModel
        val mainInfo = models.firstOrNull { it.id == mainId }
        val mainDisplay = buildString {
            append(mainInfo?.name ?: mainId)
            if (!mainInfo?.pricingLabel.isNullOrBlank()) append("  ·  ").append(mainInfo!!.pricingLabel)
        }

        providerConfig.addView(rowLabel(getString(R.string.label_main_model)), lp(top = 4, bottom = 6))
        providerConfig.addView(pickerField(mainDisplay) {
            showOpenRouterModelPicker(isBackup = false)
        }, lp(bottom = 8))

        val backupId = prefs.openrouterBackupModel
        val backupInfo = models.firstOrNull { it.id == backupId }
        val backupDisplay = if (backupId.isBlank()) {
            getString(R.string.option_none)
        } else {
            buildString {
                append(backupInfo?.name ?: backupId)
                if (!backupInfo?.pricingLabel.isNullOrBlank()) append("  ·  ").append(backupInfo!!.pricingLabel)
            }
        }
        providerConfig.addView(rowLabel(getString(R.string.label_backup_model)), lp(bottom = 6))
        providerConfig.addView(pickerField(backupDisplay) {
            showOpenRouterModelPicker(isBackup = true)
        }, lp(bottom = 6))

        providerConfig.addView(TextView(this).apply {
            text = getString(R.string.btn_refresh_list)
            textSize = 13f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(0xFF60A5FA.toInt())
            setPadding(0, dp(6f), 0, dp(6f))
            setOnClickListener {
                text = getString(R.string.btn_refreshing)
                isEnabled = false
                scope.launch {
                    runCatching { OpenRouterCatalog.fetchModels(prefs.openrouterKey) }
                        .onSuccess { fetched ->
                            prefs.openrouterModelsJson = OpenRouterModelInfo.listToJson(fetched)
                            Toast.makeText(this@MainActivity, getString(R.string.toast_models_count, fetched.size), Toast.LENGTH_SHORT).show()
                        }
                        .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                    renderProviders()
                }
            }
        }, lp(bottom = 4))
    }

    /** Searchable dark OpenRouter model picker with Vision filter, pricing tags, and Custom ID option. */
    private fun showOpenRouterModelPicker(isBackup: Boolean) {
        val allModels = prefs.openrouterModels
        val selectedId = if (isBackup) prefs.openrouterBackupModel else prefs.openrouterModel
        var visionOnly = true
        var query = ""

        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16f), dp(12f), dp(16f), dp(8f))
            setBackgroundColor(bgPage)
        }
        val searchField = cleanInput(getString(R.string.hint_search_models), "")
        container.addView(searchField, lp(bottom = 8))

        val filterBar = segmentedContainer()
        val listContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val scroll = ScrollView(this).apply {
            layoutParams = LinearLayout.LayoutParams(-1, dp(340f))
            addView(listContainer)
        }

        lateinit var dialog: AlertDialog

        fun renderFilterAndList() {
            filterBar.removeAllViews()
            filterBar.addView(segmentBtn(getString(R.string.filter_vision_only), visionOnly) {
                visionOnly = true
                renderFilterAndList()
            })
            filterBar.addView(segmentBtn(getString(R.string.filter_all_models), !visionOnly) {
                visionOnly = false
                renderFilterAndList()
            })

            listContainer.removeAllViews()
            if (isBackup && query.isBlank()) {
                val noneActive = selectedId.isBlank()
                listContainer.addView(openRouterRow(
                    title = getString(R.string.option_none),
                    subtitle = "",
                    badge = "",
                    active = noneActive
                ) {
                    prefs.openrouterBackupModel = ""
                    AgentService.instance?.applySettings()
                    dialog.dismiss()
                    renderProviders()
                }, lp(bottom = 4))
            }

            val q = query.trim().lowercase(Locale.US)
            val filtered = allModels.filter { m ->
                (!visionOnly || m.supportsVision) &&
                    (q.isEmpty() || m.id.lowercase(Locale.US).contains(q) || m.name.lowercase(Locale.US).contains(q))
            }.take(80)

            if (filtered.isEmpty()) {
                listContainer.addView(mutedText(getString(R.string.empty_model_search)), lp(top = 12, bottom = 12))
            } else {
                for (m in filtered) {
                    val active = m.id == selectedId
                    val badge = buildString {
                        if (m.supportsVision) append(getString(R.string.badge_vision))
                        if (m.pricingLabel.isNotBlank()) {
                            if (isNotEmpty()) append(" · ")
                            append(m.pricingLabel)
                        }
                    }
                    listContainer.addView(openRouterRow(m.name, m.id, badge, active) {
                        if (isBackup) prefs.openrouterBackupModel = m.id else prefs.openrouterModel = m.id
                        AgentService.instance?.applySettings()
                        dialog.dismiss()
                        renderProviders()
                    }, lp(bottom = 4))
                }
            }
        }

        container.addView(filterBar, lp(bottom = 10))
        container.addView(scroll, lp(bottom = 8))

        val customBtn = TextView(this).apply {
            text = getString(R.string.option_other_model)
            textSize = 13.5f
            setTypeface(typeface, Typeface.BOLD)
            setTextColor(0xFF38BDF8.toInt())
            gravity = Gravity.CENTER
            setPadding(dp(8f), dp(10f), dp(8f), dp(6f))
            setOnClickListener {
                dialog.dismiss()
                askCustomOpenRouterModel(isBackup)
            }
        }
        container.addView(customBtn)

        searchField.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                query = s?.toString().orEmpty()
                renderFilterAndList()
            }
            override fun afterTextChanged(s: Editable?) {}
        })

        dialog = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(getString(if (isBackup) R.string.label_backup_model else R.string.dialog_openrouter_model_title))
            .setView(container)
            .setNegativeButton(getString(R.string.btn_cancel), null)
            .create()
        renderFilterAndList()
        dialog.show()
    }

    private fun openRouterRow(title: String, subtitle: String, badge: String, active: Boolean, onClick: () -> Unit) =
        LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(11f), dp(9f), dp(11f), dp(9f))
            background = rounded(
                if (active) 0xFF172554.toInt() else bgCard,
                10f,
                if (active) accentBlue else strokeSubtle
            )
            setOnClickListener { onClick() }
            val topRow = LinearLayout(this@MainActivity).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            topRow.addView(TextView(this@MainActivity).apply {
                text = (if (active) "✓ " else "") + title
                textSize = 13.5f
                setTypeface(typeface, Typeface.BOLD)
                setTextColor(if (active) Color.WHITE else textPrimary)
                layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(6f) }
            })
            if (badge.isNotBlank()) {
                topRow.addView(TextView(this@MainActivity).apply {
                    text = badge
                    textSize = 11f
                    setTextColor(if (active) 0xFF93C5FD.toInt() else accentGreen)
                })
            }
            addView(topRow)
            if (subtitle.isNotBlank()) {
                addView(TextView(this@MainActivity).apply {
                    text = subtitle
                    textSize = 11.5f
                    setTextColor(textMuted)
                    setPadding(0, dp(2f), 0, 0)
                })
            }
        }

    private fun askCustomOpenRouterModel(isBackup: Boolean) {
        val current = if (isBackup) prefs.openrouterBackupModel else prefs.openrouterModel
        val field = cleanInput("provider/model-id", current)
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(getString(R.string.dialog_other_model_title))
            .setView(field)
            .setPositiveButton(getString(R.string.btn_use)) { _, _ ->
                val id = field.text.toString().trim()
                if (id.isNotEmpty() || isBackup) {
                    if (isBackup) prefs.openrouterBackupModel = id else prefs.openrouterModel = id
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
            }
            .setNegativeButton(getString(R.string.btn_cancel), null)
            .show()
    }

    private fun addBackupProviderPicker() {
        val options = listOf(
            "auto" to getString(R.string.backup_auto),
            "off" to getString(R.string.backup_off),
            "openrouter" to "OpenRouter",
            "gemini_flash" to "Gemini Flash",
            "deepseek" to "DeepSeek",
            "chatgpt" to "ChatGPT",
            "claude" to "Claude",
        )
        val currentLabel = options.firstOrNull { it.first == prefs.backupProvider }?.second ?: prefs.backupProvider
        providerConfig.addView(divider(), lp(top = 8, bottom = 10))
        providerConfig.addView(rowLabel(getString(R.string.label_backup_provider)), lp(bottom = 6))
        providerConfig.addView(pickerField(currentLabel) {
            val labels = options.map { it.second }.toTypedArray()
            val idx = options.indexOfFirst { it.first == prefs.backupProvider }
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(getString(R.string.dialog_backup_provider_title))
                .setSingleChoiceItems(labels, idx) { d, which ->
                    d.dismiss()
                    prefs.backupProvider = options[which].first
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show()
        }, lp(bottom = 4))
        providerConfig.addView(mutedText(getString(R.string.hint_backup_provider)), lp(bottom = 4))
    }

    private fun addChatGptModelPickers() {
        val models = prefs.chatGptModels
        val model = prefs.chatGptModel
        val info = models.firstOrNull { it.id == model }
        val efforts = info?.efforts?.ifEmpty { null } ?: ChatGptModelInfo.STANDARD_EFFORTS
        val effort = prefs.chatGptEffectiveEffort(model)

        providerConfig.addView(rowLabel(getString(R.string.label_model)), lp(top = 4, bottom = 6))
        providerConfig.addView(pickerField(info?.name ?: model) {
            val names = models.map { it.name } + getString(R.string.option_other_model)
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(getString(R.string.dialog_chatgpt_model_title))
                .setSingleChoiceItems(names.toTypedArray(), models.indexOfFirst { it.id == model }) { d, which ->
                    d.dismiss()
                    if (which < models.size) {
                        prefs.chatGptModel = models[which].id
                        AgentService.instance?.applySettings()
                        renderProviders()
                    } else askCustomChatGptModel()
                }
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show()
        }, lp(bottom = 4))
        val hint = when {
            models.isEmpty() && prefs.chatGptSignedIn -> getString(R.string.hint_no_model_list_refresh)
            models.isEmpty() -> getString(R.string.hint_signin_model_list)
            info == null -> getString(R.string.hint_model_not_in_list)
            else -> info.description
        }
        if (hint.isNotBlank()) providerConfig.addView(mutedText(hint), lp(bottom = 10))

        providerConfig.addView(rowLabel(getString(R.string.label_reasoning)), lp(bottom = 6))
        providerConfig.addView(pickerField(effortLabel(effort)) {
            AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
                .setTitle(getString(R.string.dialog_reasoning_title))
                .setSingleChoiceItems(efforts.map { effortLabel(it) }.toTypedArray(), efforts.indexOf(effort)) { d, which ->
                    d.dismiss()
                    prefs.setChatGptEffort(model, efforts[which])
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
                .setNegativeButton(getString(R.string.btn_cancel), null)
                .show()
        }, lp(bottom = 4))
        providerConfig.addView(mutedText(getString(R.string.hint_reasoning_slower)), lp(bottom = 8))

        if (prefs.chatGptSignedIn) {
            providerConfig.addView(TextView(this).apply {
                text = getString(R.string.btn_refresh_list); textSize = 13f; setTypeface(typeface, Typeface.BOLD)
                setTextColor(0xFF60A5FA.toInt()); setPadding(0, dp(6f), 0, dp(6f))
                setOnClickListener {
                    text = getString(R.string.btn_refreshing); isEnabled = false
                    scope.launch {
                        runCatching { chatGptAuth.refreshModels() }
                            .onSuccess { Toast.makeText(this@MainActivity, getString(R.string.toast_models_count, it.size), Toast.LENGTH_SHORT).show() }
                            .onFailure { Toast.makeText(this@MainActivity, it.message, Toast.LENGTH_LONG).show() }
                        renderProviders()
                    }
                }
            }, lp(bottom = 4))
        }
    }

    private fun askCustomVoiceLanguage() {
        val initial = if (prefs.languageMode == VoiceLanguages.AUTO_CODE) "" else prefs.languageMode
        val field = cleanInput(getString(R.string.hint_custom_language_code), initial)
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(getString(R.string.dialog_other_language_title))
            .setView(field)
            .setPositiveButton(getString(R.string.btn_use)) { _, _ ->
                val raw = field.text.toString().trim()
                if (raw.isNotEmpty()) {
                    prefs.languageMode = VoiceLanguages.normalize(raw)
                    AgentService.instance?.applySettings()
                    refresh()
                }
            }
            .setNegativeButton(getString(R.string.btn_cancel), null)
            .show()
    }

    private fun askCustomChatGptModel() {
        val field = cleanInput(getString(R.string.hint_custom_model_id), prefs.chatGptModel)
        AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle(getString(R.string.dialog_other_model_title))
            .setView(field)
            .setPositiveButton(getString(R.string.btn_use)) { _, _ ->
                val id = field.text.toString().trim()
                if (id.isNotEmpty()) {
                    prefs.chatGptModel = id
                    AgentService.instance?.applySettings()
                    renderProviders()
                }
            }
            .setNegativeButton(getString(R.string.btn_cancel), null)
            .show()
    }

    private fun effortLabel(e: String) = when (e.lowercase(Locale.US)) {
        "xhigh" -> getString(R.string.effort_xhigh)
        "high" -> getString(R.string.effort_high)
        "medium" -> getString(R.string.effort_medium)
        "low" -> getString(R.string.effort_low)
        "minimal" -> getString(R.string.effort_minimal)
        "none" -> getString(R.string.effort_none)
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
            text = getString(if (enabled) R.string.status_on else R.string.btn_enable)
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

    private var pendingProjectionVoice = false

    private companion object {
        const val REQ_MIC_AND_START = 101
        const val REQ_SETUP_MIC = 102
        const val REQ_MEDIA_PROJECTION = 103
        const val STATE_SHOWING_SETTINGS = "showing_settings"
    }
}
