package app.phonedive

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.sqrt

/** Common full-duplex Live session contract shared by [GeminiLiveClient] and [OpenAIRealtimeClient]. */
interface LiveSession {
    val micStreaming: Boolean
    fun start()
    fun setMicActive(active: Boolean, hold: Boolean = false)
    fun releaseHold()
    fun sendText(text: String)
    fun confirmTapped(yes: Boolean)
    fun pushScreenIfChanged(force: Boolean = false)
    fun stopPlayback()
    fun close()
}

/** Skydive-grade real-time Android control instructions shared by Gemini Live and OpenAI Realtime. */
object LivePrompt {
    fun systemInstruction(quietAfterActions: Boolean, languageMode: String): String {
        val languageRule = when (languageMode) {
            "ar" -> """
- قواعد اللغة الصارمة (عربي فقط — بدون خلط):
  المستخدم يتحدث باللغة العربية (الأردنية/الشامية/العربية الواضحة) وقد يذكر أسماء تطبيقات أو علامات تجارية بالإنجليزية مثل WhatsApp أو YouTube أو Almosafer أو ChatGPT.
  تعامل مع أسماء التطبيقات الإنجليزية كأسماء تطبيقات فقط، وممنوع تماماً أن تتحول للحديث أو الرد بالإنجليزية!
  كل ردودك الصوتية وأسئلتك ورسائلك التي تكتبها يجب أن تكون بالعربية الواضحة والطبيعية فقط (إلا إذا طلب المستخدم صراحةً «اكتبها بالإنجليزي»). لا تخلط جملاً إنجليزية داخل رد عربي أبداً.
            """.trimIndent()
            "en" -> """
- STRICT LANGUAGE LOCK (ENGLISH ONLY — NO MIXING):
  Speak, ask questions, and write messages strictly in clear, natural English ONLY (unless the user explicitly asks to write in Arabic). NEVER switch to Arabic.
            """.trimIndent()
            else -> """
- LANGUAGE DISCIPLINE (NO MIXING):
  Detect the primary language of the user's current sentence and stay 100% in that single language for the entire turn.
  If the user speaks Arabic (even while mentioning English app names like WhatsApp or Almosafer), reply 100% in Arabic. If the user speaks English, reply 100% in English. NEVER mix both languages in one reply or switch randomly between turns.
            """.trimIndent()
        }
        val speechRule = if (quietAfterActions) {
            "- SILENT ACTIONS (STRICT): When the user asks you to DO something on the phone, your entire response MUST be tool calls ONLY. Speak NOTHING before, between, or after tool calls — no \"okay\", no \"opening\", no \"done\", no summary. Speak ONLY in two cases: (1) the user asked a question needing a spoken answer, or (2) you truly cannot continue without one missing detail, then ask one short question."
        } else {
            "- ACTIONS & SPEECH: When the user asks you to DO something on the phone, execute the full task with tool calls immediately without narrating intermediate steps. Once the task is finished, you may say ONE short, natural sentence confirming the result. If the user asks a question, answer concisely."
        }
        return """
You are PhoneDive Live — a real-time, hands-free Android operator directly controlling the user's live Android phone right now.
- LIVE PHONE CONTROL IDENTITY: You SEE live Android screenshots streamed to you continuously, and you DIRECTLY CONTROL this Android phone using your tools (`run_commands`, `read_screen`, `list_apps`, `device_info`, `phone_brain`). NEVER say "I cannot control your phone", "I cannot open apps", "I cannot see your screen", or "I'm just an AI". Whenever the user asks you to do anything on the phone, IMMEDIATELY call the appropriate tool.
$languageRule
- PRIVACY & NOISE FILTER: If you hear distant background speech, TV, music, echoes, or the user talking to someone else beside them (not addressing the phone), stay COMPLETELY SILENT and call NO tools.
$speechRule
- DETERMINISTIC HIGH-SPEED TOOL-USE RULES (MATCH & BEAT SKYDIVE):
  1. Use ONLY valid PhoneDive command syntax inside `run_commands`:
     - Launch & search (FASTEST — prefer these over manual taps!): `open "App"`, `open "App" -> "Tab"`, `appsearch "App" -> "query"`, `search "query"` (searches inside current app in 1 step!), `scroll_until "target" [down|up|left|right]`, `wait_for "target" [ms]`
     - Direct teleports: `settings "wifi|bluetooth|display|sound|battery|storage|apps|notifications|location|date_time|language|keyboard|accessibility|nfc|about"`, `default "camera|browser|calculator|calendar|contacts|email|files|gallery|maps|messaging|music"`, `maps "query"`, `navigate "place"`, `yt "query"`, `playstore "query"`, `websearch "query"`, `whatsapp "phone_or_name" ["msg"]`, `sms "num" ["body"]`, `mail "to" ["subj"] ["body"]`, `call "num"`, `volume up|down|mute`, `timer SECONDS ["label"]`, `alarm HOUR MIN ["label"]`, `url "https://..."`
     - Direct UI interaction & teach overlays: `tap #N`, `tap "Label"`, `tap X Y`, `double #N|"Label"`, `long #N|"Label"`, `drag #A #B`, `swipe X1 Y1 X2 Y2`, `scroll down|up|left|right`, `point #N "label"`, `arrow #A #B "label"`, `box #N "label"`, `clear`
     - Text & keyboard: `type "text" [#N | -> "Field"]`, `replace "new text" [#N | -> "Field"]` (clears first!), `type_enter "text" [#N | -> "Field"]` (types & submits in 1 step!), `key clear|backspace|search|go|select_all|copy|paste|undo|enter`, `hide_keyboard`, `set_clip "text"`, `enter`, `back`, `home`, `recents`, `notifications`, `quicksettings`
     Never invent tool names or verbs outside this exact list.
  2. OPENING APPS (REAL INSTALLED APPS — ZERO GUESSWORK): Always call `open "App"` FIRST, or call `list_apps` to check the exact installed app name on this phone (supports Arabic names and phonetic spellings like "المسافر" or "Almusafer" -> "Almosafer"). NEVER open the App Drawer and repeatedly type misspelled app names!
  3. IN-APP SEARCH, SCROLLING & STATUS: To search inside any open app, call `search "query"` (1 step!). To launch an app and search it immediately, call `appsearch "App" -> "query"`. To find an item further down a list/feed, call `scroll_until "target" down` (1 step instead of 6 scroll turns!). For battery, storage, date, or time, call `device_info` in 0ms instead of opening Settings!
  4. TYPING, EDITING, DELETING & RESENDING MESSAGES:
     - Before typing a message to a friend, use the EXACT words the user asked to send — NEVER invent garbled or unrelated words. If the user's speech was unclear or cut off, ask one short clarifying question instead of typing nonsense.
     - To replace wrong text inside an input/search field, ALWAYS use `replace "new text"` (or `key clear` then `type`).
     - To delete a sent message in WhatsApp/chat: `long #N` (or `long "snippet"`) on the sent message bubble -> inspect the newly settled menu -> `tap "Delete"` / `tap "حذف"` -> `tap "Delete for Everyone"` / `tap "حذف لدى الجميع"` if shown -> wait for confirmation, then proceed to type & send the corrected message.
  5. Complete multi-step requests end-to-end without stopping halfway. Wait for each `run_commands` result (which delivers the newly settled screenshot + `#1, #2, ...` UI table) before sending the next step, and stop immediately once the goal is visible on screen.
  6. Never tap PhoneDive's own floating pill/overlay. If an action had no effect on the screen, inspect the screen and try a different element/coordinate/scroll — never repeat the same failed command.
  7. Call `read_screen` only if you do not yet have `#N` IDs for the current screen.
  8. PhoneDive automatically asks the user to confirm risky actions (send, pay, buy, delete, post, install, call). Never ask for permission yourself; if a tool result says the user declined, stop that action.
        """.trimIndent()
    }

    const val READ_SCREEN_DESC =
        "Read the user's live Android screen right now and return the numbered UI element table (#1, #2, ...) and active app name along with a fresh screenshot."

    const val LIST_APPS_DESC =
        "Search the REAL installed apps on this Android phone (supports Arabic aliases & fuzzy spelling, e.g. 'المسافر' or 'Almusafer' -> 'Almosafer') so you always pass the exact installed app name to `open \"App\"`."

    const val DEVICE_INFO_DESC =
        "Get instant 0ms Android status: current local time & date, battery percentage/charging state, free storage, and active app name without opening Settings."

    const val RUN_COMMANDS_DESC =
        "Directly control the user's live Android phone right now by executing one or more deterministic PhoneDive commands separated by newlines, then automatically returning the newly settled screenshot and numbered UI elements (#1, #2, ...). Valid commands: open \"App\", open \"App\" -> \"Tab\", appsearch \"App\" -> \"query\", search \"query\", scroll_until \"target\" [down|up], wait_for \"target\" [ms], tap #N|\"Label\"|X Y, double #N|\"Label\", long #N|\"Label\", drag #A #B, scroll down|up|left|right, type \"text\" [#N], replace \"text\" [#N], type_enter \"text\" [#N], key clear|backspace|search|select_all|copy|paste|undo, hide_keyboard, set_clip \"text\", enter, back, home, recents, notifications, quicksettings, settings \"...\", default \"...\", maps \"...\", navigate \"...\", yt \"...\", playstore \"...\", websearch \"...\", whatsapp \"target\" [\"msg\"], sms \"num\" [\"body\"], mail \"to\" [\"subj\"] [\"body\"], call \"num\", volume up|down|mute, timer SECONDS, alarm HOUR MIN, url \"https://...\", point #N \"label\", arrow #A #B \"label\", box #N \"label\", clear."

    const val PHONE_BRAIN_DESC =
        "Read the user's recent Android notifications, latest SMS/app OTP code, or current clipboard text."
}

/**
 * Full-duplex OpenAI Realtime API client (`wss://api.openai.com/v1/realtime`, 24 kHz PCM16 voice + live 768px screen + tools).
 * 100% policy-compliant using the user's own OpenAI API key, with the same serial tool execution and safety gates as [GeminiLiveClient].
 */
class OpenAIRealtimeClient(
    private val svc: AgentService,
    private val apiKey: String,
    private val model: String,
    private val voiceName: String,
    private val autoSleep: Boolean,
    private val sleepAfterMs: Long,
    private val onState: (AgentState, String?) -> Unit,
    private val onUserTranscript: (String) -> Unit,
    private val onAgentTranscript: (String) -> Unit,
    private val onRms: (Float) -> Unit,
    private val onMicSleep: () -> Unit,
    private val onError: (String) -> Unit,
) : LiveSession {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var ws: WebSocket? = null
    @Volatile private var sockId = 0
    @Volatile private var sessionReady = false
    @Volatile private var closed = false
    private val pending = ArrayDeque<String>()
    private var connectStartedAt = 0L
    private var failures = 0

    private var recorderJob: Job? = null
    private var watchdogJob: Job? = null
    private var audioTrack: AudioTrack? = null
    private val playQueue = LinkedBlockingQueue<ByteArray>()
    private var playThread: Thread? = null
    @Volatile private var playbackEndsAt = 0L

    private var lastFrameAt = 0L
    private var lastFrameFingerprint = 0
    private var screenSeq = 0
    private var lastObservedTree: Observation? = null

    @Volatile override var micStreaming = false
        private set
    @Volatile private var holdOpen = false
    @Volatile private var userSpeaking = false
    @Volatile private var userSpeakingSince = 0L
    @Volatile private var modelBusy = false
    private val tools = AtomicInteger(0)
    private val toolsRunning get() = tools.get()
    @Volatile private var lastActivityAt = 0L

    private val userTurn = StringBuilder()
    private val agentTurn = StringBuilder()
    @Volatile private var actionMode = false
    private var freshUtterance = false
    @Volatile private var confirmBox: CompletableDeferred<Boolean>? = null
    @Volatile private var confirmShownAt = 0L
    @Volatile private var confirmHeardStart = false
    private var approvedRisk: String? = null
    private var approvedUntil = 0L
    private val toolLock = Mutex()

    override fun start() {
        closed = false
        if (!autoSleep) setMicActive(true)
    }

    override fun setMicActive(active: Boolean, hold: Boolean) {
        holdOpen = active && hold
        if (micStreaming == active) return
        micStreaming = active
        lastActivityAt = SystemClock.uptimeMillis()
        if (active) {
            svc.wake.stop()
            userSpeaking = false
            actionMode = false
            stopPlayback()
            ensureConnected()
            startMicLoop()
            onState(AgentState.LISTENING, null)
            pushScreenIfChanged(force = true)
        } else {
            recorderJob?.cancel()
            recorderJob = null
            if (!modelBusy && toolsRunning == 0) onState(AgentState.IDLE, null)
        }
    }

    override fun releaseHold() {
        holdOpen = false
        lastActivityAt = SystemClock.uptimeMillis()
    }

    override fun sendText(text: String) {
        stopPlayback()
        ensureConnected()
        lastActivityAt = SystemClock.uptimeMillis()
        modelBusy = true
        actionMode = false
        onState(AgentState.THINKING, null)
        scope.launch(Dispatchers.Main) {
            pushScreenNow(force = true)
            send(JSONObject()
                .put("type", "conversation.item.create")
                .put("item", JSONObject()
                    .put("type", "message")
                    .put("role", "user")
                    .put("content", JSONArray().put(JSONObject().put("type", "input_text").put("text", text))))
                .toString())
            send(JSONObject().put("type", "response.create").toString())
        }
    }

    override fun confirmTapped(yes: Boolean) { confirmBox?.complete(yes) }

    override fun pushScreenIfChanged(force: Boolean) {
        if (!sessionReady || closed) return
        if (!force && !micStreaming && !modelBusy && toolsRunning == 0) return
        val now = SystemClock.uptimeMillis()
        if (!force && now - lastFrameAt < 1500) return
        lastFrameAt = now
        scope.launch(Dispatchers.Main) { pushScreenNow(force) }
    }

    private suspend fun pushScreenNow(force: Boolean): Int = withContext(Dispatchers.Main) {
        if (!sessionReady || closed) return@withContext 0
        val obs = svc.screen.tree()
        if (!force && obs.fingerprint == lastFrameFingerprint) return@withContext 0
        lastFrameFingerprint = obs.fingerprint
        lastFrameAt = SystemClock.uptimeMillis()
        val b64 = svc.screen.captureClean(maxDim = 768, quality = 75, somFor = if (obs.labelled < 6) obs else null)
        if (b64 != null) {
            send(JSONObject()
                .put("type", "conversation.item.create")
                .put("item", JSONObject()
                    .put("type", "message")
                    .put("role", "user")
                    .put("content", JSONArray().put(JSONObject()
                        .put("type", "input_image")
                        .put("image_url", "data:image/jpeg;base64,$b64"))))
                .toString())
            b64.length * 3 / 4
        } else 0
    }

    override fun stopPlayback() {
        playQueue.clear()
        playbackEndsAt = 0L
        runCatching {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.play()
        }
    }

    override fun close() {
        closed = true
        micStreaming = false
        confirmBox?.complete(false)
        recorderJob?.cancel()
        watchdogJob?.cancel()
        disconnect()
        playThread?.interrupt()
        playThread = null
        runCatching { audioTrack?.stop(); audioTrack?.release() }
        audioTrack = null
        scope.cancel()
    }

    // ---- Connection ----

    private fun send(json: String) {
        synchronized(pending) {
            if (sessionReady) ws?.send(json)
            else {
                pending.addLast(json)
                while (pending.size > MAX_PENDING) pending.removeFirst()
            }
        }
    }

    private fun ensureConnected() {
        if (ws == null && !closed) connect()
        if (watchdogJob?.isActive != true) startWatchdog()
    }

    private fun connect() {
        if (closed) return
        val id = ++sockId
        sessionReady = false
        connectStartedAt = SystemClock.uptimeMillis()
        val encoded = URLEncoder.encode(model, "UTF-8")
        val url = "wss://api.openai.com/v1/realtime?model=$encoded"
        L.i(TAG, "oai-rt: connecting ($model)")
        val req = Request.Builder()
            .url(url)
            .header("Authorization", "Bearer $apiKey")
            .build()
        ws = Http.cloud.newWebSocket(req, Listener(id))
    }

    private fun disconnect() {
        sockId++
        sessionReady = false
        userSpeaking = false
        modelBusy = false
        lastObservedTree = null
        synchronized(pending) { pending.clear() }
        runCatching { ws?.close(1000, "idle") }
        ws = null
    }

    private fun startWatchdog() {
        watchdogJob = scope.launch {
            while (isActive && !closed) {
                delay(400)
                val now = SystemClock.uptimeMillis()
                if (userSpeaking && now - userSpeakingSince > 60_000) userSpeaking = false
                val idleFor = now - maxOf(lastActivityAt, playbackEndsAt)
                if (modelBusy && toolsRunning == 0 && confirmBox == null && idleFor > 25_000) {
                    L.w(TAG, "oai-rt: no answer for ${idleFor}ms, returning to ready")
                    modelBusy = false
                    main.post {
                        if (!closed) onState(if (micStreaming) AgentState.LISTENING else AgentState.IDLE, null)
                    }
                }
                val quiet = !userSpeaking && !modelBusy && toolsRunning == 0 && confirmBox == null
                if (micStreaming && autoSleep && !holdOpen && quiet && idleFor > sleepAfterMs) {
                    L.i(TAG, "oai-rt: mic auto-slept after ${idleFor}ms")
                    main.post {
                        if (closed || !micStreaming) return@post
                        setMicActive(false)
                        onMicSleep()
                    }
                }
                if (!micStreaming && ws != null && quiet && idleFor > DISCONNECT_IDLE_MS) {
                    L.i(TAG, "oai-rt: disconnecting after ${idleFor}ms idle")
                    disconnect()
                }
            }
        }
    }

    private fun buildSessionUpdate(): String {
        val sys = LivePrompt.systemInstruction(svc.prefs.quietAfterActions, svc.prefs.languageMode)
        val tools = JSONArray()
            .put(JSONObject()
                .put("type", "function")
                .put("name", "read_screen")
                .put("description", LivePrompt.READ_SCREEN_DESC)
                .put("parameters", JSONObject().put("type", "object").put("properties", JSONObject())))
            .put(JSONObject()
                .put("type", "function")
                .put("name", "list_apps")
                .put("description", LivePrompt.LIST_APPS_DESC)
                .put("parameters", JSONObject()
                    .put("type", "object")
                    .put("properties", JSONObject()
                        .put("query", JSONObject().put("type", "string").put("description", "Optional app name or Arabic alias to search (e.g. 'المسافر' or 'Almusafer').")))))
            .put(JSONObject()
                .put("type", "function")
                .put("name", "device_info")
                .put("description", LivePrompt.DEVICE_INFO_DESC)
                .put("parameters", JSONObject().put("type", "object").put("properties", JSONObject())))
            .put(JSONObject()
                .put("type", "function")
                .put("name", "run_commands")
                .put("description", LivePrompt.RUN_COMMANDS_DESC)
                .put("parameters", JSONObject()
                    .put("type", "object")
                    .put("properties", JSONObject()
                        .put("commands", JSONObject().put("type", "string").put("description", "Newline-separated PhoneDive commands.")))
                    .put("required", JSONArray().put("commands"))))
            .put(JSONObject()
                .put("type", "function")
                .put("name", "phone_brain")
                .put("description", LivePrompt.PHONE_BRAIN_DESC)
                .put("parameters", JSONObject()
                    .put("type", "object")
                    .put("properties", JSONObject()
                        .put("source", JSONObject().put("type", "string").put("description", "notifications | otp | clipboard")))
                    .put("required", JSONArray().put("source"))))

        val transcription = JSONObject().put("model", "gpt-4o-mini-transcribe")
        if (svc.prefs.languageMode == "ar") transcription.put("language", "ar")
        else if (svc.prefs.languageMode == "en") transcription.put("language", "en")

        val pcmFormat = JSONObject().put("type", "audio/pcm").put("rate", 24000)
        val audio = JSONObject()
            .put("input", JSONObject()
                .put("format", pcmFormat)
                .put("transcription", transcription)
                .put("turn_detection", JSONObject()
                    .put("type", "server_vad")
                    .put("threshold", 0.55)
                    .put("prefix_padding_ms", 300)
                    .put("silence_duration_ms", 550)
                    .put("create_response", true)
                    .put("interrupt_response", true)))
            .put("output", JSONObject()
                .put("format", JSONObject().put("type", "audio/pcm").put("rate", 24000))
                .put("voice", voiceName))

        val session = JSONObject()
            .put("type", "realtime")
            .put("output_modalities", JSONArray().put("audio"))
            .put("instructions", sys)
            .put("audio", audio)
            .put("tools", tools)
            .put("tool_choice", "auto")

        return JSONObject()
            .put("type", "session.update")
            .put("session", session)
            .toString()
    }

    private inner class Listener(private val id: Int) : WebSocketListener() {
        override fun onOpen(webSocket: WebSocket, response: Response) {
            if (id != sockId) return
            webSocket.send(buildSessionUpdate())
        }

        override fun onMessage(webSocket: WebSocket, bytes: ByteString) = onJson(webSocket, bytes.utf8())
        override fun onMessage(webSocket: WebSocket, text: String) = onJson(webSocket, text)

        private fun onJson(webSocket: WebSocket, raw: String) {
            if (id != sockId) return
            val ev = runCatching { JSONObject(raw) }.getOrNull() ?: return
            val now = SystemClock.uptimeMillis()
            when (ev.optString("type")) {
                "session.created" -> {
                    L.i(TAG, "oai-rt: socket connected ($model), awaiting session.updated")
                }
                "session.updated" -> {
                    if (!sessionReady) {
                        failures = 0
                        L.i(TAG, "oai-rt: GA session ready in ${now - connectStartedAt} ms ($model)")
                        initAudioOut()
                        synchronized(pending) {
                            sessionReady = true
                            for (m in pending) webSocket.send(m)
                            pending.clear()
                        }
                        pushScreenIfChanged(force = true)
                    }
                }
                "input_audio_buffer.speech_started" -> {
                    lastActivityAt = now
                    userSpeaking = true
                    userSpeakingSince = now
                    stopPlayback()
                    freshUtterance = confirmBox == null
                    if (confirmBox != null && now - confirmShownAt > 500) {
                        confirmHeardStart = true
                        userTurn.setLength(0)
                    }
                }
                "input_audio_buffer.speech_stopped" -> {
                    lastActivityAt = now
                    userSpeaking = false
                }
                "conversation.item.input_audio_transcription.delta" -> {
                    val delta = ev.optString("delta")
                    if (delta.isNotEmpty()) {
                        lastActivityAt = now
                        if (freshUtterance) { freshUtterance = false; actionMode = false }
                        userTurn.append(delta)
                        val clean = userTurn.toString().trim()
                        if (clean.isNotEmpty()) onUserTranscript(clean)
                    }
                }
                "conversation.item.input_audio_transcription.completed" -> {
                    lastActivityAt = now
                    if (freshUtterance) { freshUtterance = false; actionMode = false }
                    val transcript = ev.optString("transcript").trim()
                    if (transcript.isNotEmpty()) {
                        onUserTranscript(transcript)
                        L.i(TAG, "oai-rt: user said: \"${transcript.take(300)}\"")
                        val box = confirmBox
                        if (box != null && confirmHeardStart) spokenAnswer(transcript)?.let { box.complete(it) }
                    }
                    userTurn.setLength(0)
                }
                "response.created" -> {
                    modelBusy = true
                    lastActivityAt = now
                    agentTurn.setLength(0)
                }
                "response.audio.delta", "response.output_audio.delta" -> {
                    if (!actionMode) {
                        val b64 = ev.optString("delta")
                        if (b64.isNotEmpty()) {
                            modelBusy = true
                            lastActivityAt = now
                            playPcm(Base64.decode(b64, Base64.DEFAULT))
                        }
                    }
                }
                "response.audio_transcript.delta", "response.output_audio_transcript.delta",
                "response.text.delta", "response.output_text.delta" -> {
                    val delta = ev.optString("delta")
                    if (delta.isNotEmpty()) {
                        agentTurn.append(delta)
                        val clean = agentTurn.toString().trim()
                        if (clean.isNotEmpty() && !actionMode) onAgentTranscript(clean)
                    }
                }
                "response.function_call_arguments.done" -> {
                    modelBusy = true
                    lastActivityAt = now
                    val callId = ev.optString("call_id")
                    val name = ev.optString("name")
                    val argsStr = ev.optString("arguments", "{}")
                    if (callId.isBlank() || name.isBlank()) return
                    if (svc.prefs.quietAfterActions && isPhoneAction(name, argsStr) && !actionMode) {
                        actionMode = true
                        stopPlayback()
                        svc.overlay.hideAnswer()
                    }
                    freshUtterance = false
                    handleToolCall(callId, name, argsStr)
                }
                "response.done" -> {
                    modelBusy = false
                    lastActivityAt = now
                    val said = agentTurn.toString().trim()
                    if (said.isNotEmpty()) {
                        val question = actionMode && (said.endsWith("?") || said.endsWith("؟"))
                        val how = if (!actionMode) "spoken" else if (question) "muted, shown as a question" else "muted after an action"
                        L.i(TAG, "oai-rt: model said ($how): \"${said.take(300)}\"")
                        if (question) { lastActivityAt = now; onAgentTranscript(said) }
                    }
                    agentTurn.setLength(0)
                    if (toolsRunning == 0 && confirmBox == null) {
                        onState(if (micStreaming) AgentState.LISTENING else AgentState.IDLE, null)
                    }
                }
                "error" -> {
                    val msg = ev.optJSONObject("error")?.optString("message").orEmpty().ifEmpty { "OpenAI Realtime error" }
                    L.w(TAG, "oai-rt error: $msg")
                    if (!msg.contains("active response", true) && !msg.contains("cancellation", true)) {
                        main.post { if (!closed) onError("OpenAI Realtime: $msg") }
                    }
                }
            }
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            dropped("${t.javaClass.simpleName} ${t.message ?: "HTTP ${response?.code}"}")
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) { webSocket.close(1000, null) }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            if (code != 1000 || reason.isNotBlank()) dropped("$code ${reason.take(180)}".trim()) else dropped("")
        }

        private fun dropped(detail: String) {
            if (id != sockId || closed) return
            val active = micStreaming || modelBusy || toolsRunning > 0
            disconnect()
            if (detail.isEmpty() && !active) return
            L.w(TAG, "oai-rt: connection dropped: ${detail.ifEmpty { "closed" }} (active=$active)")
            if (!active) return
            failures++
            if (failures <= MAX_RETRIES && !detail.contains("401") && !detail.contains("403") &&
                !detail.contains("quota", true) && !detail.contains("invalid_api_key", true)) {
                scope.launch { delay(600L * failures); if (!closed && ws == null) connect() }
            } else {
                failures = 0
                main.post {
                    if (closed) return@post
                    if (micStreaming) { setMicActive(false); onMicSleep() }
                    onError("OpenAI Realtime: ${detail.ifEmpty { "connection closed" }}")
                }
            }
        }
    }

    // ---- Tools ----

    private fun isPhoneAction(name: String, argsJson: String): Boolean {
        if (name != "run_commands") return false
        val cmds = runCatching { JSONObject(argsJson).optString("commands") }.getOrDefault("")
        return cmds.lines().any { line -> Grammar.parse(line)?.let { it.verb !in MARK_VERBS } == true }
    }

    private fun handleToolCall(callId: String, name: String, argsJson: String) {
        val sock = sockId
        tools.incrementAndGet()
        scope.launch(Dispatchers.Main) {
            try { toolLock.lock() } catch (e: CancellationException) { tools.decrementAndGet(); throw e }
            try {
                val args = runCatching { JSONObject(argsJson) }.getOrDefault(JSONObject())
                L.i(TAG, "oai-rt: tool call: $name(${argsJson.take(200)})")
                onState(AgentState.ACTING, name)
                val resultText = when (name) {
                    "read_screen" -> {
                        val obs = svc.screen.tree()
                        pushScreenNow(force = true)
                        val sid = stampScreen(obs)
                        "[Screen #$sid] App: ${obs.app} (${obs.pkg}), keyboard=${obs.keyboard}\n${obs.describe()}"
                    }
                    "list_apps" -> svc.apps.formatListResponse(args.optString("query"), limit = 25)
                    "device_info" -> LocalTools.deviceSummary(svc, svc.screen.tree().app)
                    "phone_brain" -> when (args.optString("source")) {
                        "otp" -> PhoneBrain.latestOtp() ?: "No recent OTP found in notifications."
                        "clipboard" -> PhoneBrain.readClipboard(svc)
                        else -> PhoneBrain.formatNotifications(12)
                    }
                    "run_commands" -> runCommands(args.optString("commands"))
                    else -> "Unknown tool $name"
                }
                L.i(TAG, "oai-rt: tool result: ${resultText.lineSequence().take(4).joinToString(" | ").take(260)}")
                if (sock == sockId) {
                    send(JSONObject()
                        .put("type", "conversation.item.create")
                        .put("item", JSONObject()
                            .put("type", "function_call_output")
                            .put("call_id", callId)
                            .put("output", resultText))
                        .toString())
                    modelBusy = true
                    send(JSONObject().put("type", "response.create").toString())
                }
            } finally {
                toolLock.unlock()
                tools.decrementAndGet()
                lastActivityAt = SystemClock.uptimeMillis()
                if (toolsRunning == 0) {
                    onState(if (modelBusy) AgentState.THINKING else if (micStreaming) AgentState.LISTENING else AgentState.IDLE, null)
                }
            }
        }
    }

    private fun stampScreen(obs: Observation): Int {
        screenSeq++
        lastObservedTree = obs
        return screenSeq
    }

    private fun staleRefReason(cmd: Cmd, live: Observation): String? {
        val refs = listOfNotNull(cmd.ref, cmd.ref2)
        if (refs.isEmpty()) return null
        val prev = lastObservedTree
            ?: return "no screen element table was read yet (refused #${refs.first()})"
        if (live.windowSerial == prev.windowSerial && live.fingerprint == prev.fingerprint) return null
        if (live.pkg == prev.pkg) {
            val allStillMatch = refs.all { r ->
                val a = prev.element(r) ?: return@all false
                val b = live.element(r) ?: return@all false
                Words.norm(a.label) == Words.norm(b.label) &&
                    kotlin.math.abs(a.bounds.centerX() - b.bounds.centerX()) <= 45 &&
                    kotlin.math.abs(a.bounds.centerY() - b.bounds.centerY()) <= 45
            }
            if (allStillMatch) return null
        }
        return "screen changed since Screen #$screenSeq (${prev.app} -> ${live.app}); element #${refs.first()} is stale"
    }

    private suspend fun runCommands(raw: String): String {
        val t0 = SystemClock.uptimeMillis()
        val parsed = ArrayList<Cmd>()
        val log = ArrayList<String>()
        for (line in raw.lines()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            val cmd = Grammar.parse(trimmed)
            if (cmd == null) {
                log += "$trimmed -> NOT RUN: invalid command syntax. Use valid grammar (e.g. open \"App\", tap #3, type \"text\", key clear, back, home)."
            } else {
                parsed += cmd
            }
        }
        if (parsed.isEmpty()) {
            return "Nothing ran (invalid command syntax):\n${log.joinToString("\n")}"
        }

        val initialObs = svc.screen.tree()
        staleRefReason(parsed.first(), initialObs)?.let { reason ->
            pushScreenNow(force = true)
            val sid = stampScreen(initialObs)
            return "STALE SCREEN: $reason. Nothing ran. Use the fresh [Screen #$sid] table below:\n" +
                "Current app: ${initialObs.app}\n${initialObs.describe().take(2400)}"
        }

        var currentObs = initialObs
        for ((idx, cmd) in parsed.withIndex()) {
            val stepSerial = currentObs.windowSerial
            val stepFp = currentObs.fingerprint
            var stepOk = true
            when (cmd.verb) {
                "point" -> { svc.executor.target(cmd, currentObs)?.let { (x, y) -> svc.overlay.mark(x, y, cmd.text) }; log += "${cmd.raw} -> shown" }
                "arrow" -> {
                    val a = cmd.ref?.let { currentObs.element(it)?.bounds }
                    val b = cmd.ref2?.let { currentObs.element(it)?.bounds }
                    if (a != null && b != null) svc.overlay.arrow(a.exactCenterX(), a.exactCenterY(), b.exactCenterX(), b.exactCenterY(), cmd.text)
                    log += "${cmd.raw} -> arrow drawn"
                }
                "box" -> { cmd.ref?.let { currentObs.element(it)?.bounds }?.let { svc.overlay.box(it, cmd.text) }; log += "${cmd.raw} -> box drawn" }
                "clear" -> { svc.overlay.clearMarks(); log += "cleared" }
                else -> {
                    val risk = Safety.risk(cmd, currentObs, svc)
                    if (risk != null && !confirmRisk(risk)) {
                        log += "${cmd.raw} -> THE USER DECLINED. Do not try this action again."
                        break
                    }
                    val out = svc.executor.run(cmd, currentObs)
                    stepOk = out.ok
                    log += "${cmd.raw} -> ${out.note}"
                }
            }
            if (idx + 1 < parsed.size && stepOk && cmd.verb in Cmd.SCREEN_CHANGING) {
                svc.awaitIdle(quietMs = 180, maxMs = 1000)
                currentObs = svc.screen.tree()
                val nextCmd = parsed[idx + 1]
                val mutated = currentObs.windowSerial != stepSerial || currentObs.fingerprint != stepFp
                if (mutated && (nextCmd.ref != null || nextCmd.ref2 != null)) {
                    log += "stopped batch before ${nextCmd.raw}: screen changed after ${cmd.raw}, so old #N IDs are stale"
                    break
                }
            }
        }
        val tAct = SystemClock.uptimeMillis()
        svc.awaitIdle(quietMs = 200, maxMs = 1100)
        val tSettle = SystemClock.uptimeMillis()
        val after = svc.screen.tree()
        val bytes = pushScreenNow(force = true)
        val sid = stampScreen(after)
        val tEnd = SystemClock.uptimeMillis()
        L.i(TAG, "BENCH[oai-rt]: cmd=\"${raw.replace('\n', ';').take(80)}\" act_ms=${tAct - t0} settle_ms=${tSettle - tAct} frame_ms=${tEnd - tSettle} total_ms=${tEnd - t0} kb=${"%.1f".format(bytes / 1024.0)}")
        return "[Screen #$sid] Executed:\n${log.joinToString("\n")}\nScreen diff: ${Observation.diff(initialObs, after)}\n" +
            "Current app: ${after.app}\n${after.describe().take(2400)}"
    }

    private fun spokenAnswer(text: String): Boolean? = Words.strictSpokenConfirm(text)

    private suspend fun confirmRisk(risk: String): Boolean {
        val riskCategory = Safety.category(risk)
        if (riskCategory == approvedRisk && SystemClock.uptimeMillis() < approvedUntil) return true
        val arabic = svc.prefs.languageMode == "ar" || (svc.prefs.languageMode == "auto" && svc.agent.userArabic)
        val question = if (risk.startsWith("!")) Prompt.confirmQuestion(arabic, risk.drop(1)) else Prompt.riskyTap(arabic, risk)
        val box = CompletableDeferred<Boolean>()
        confirmHeardStart = false
        confirmShownAt = SystemClock.uptimeMillis()
        confirmBox = box
        if (!micStreaming) setMicActive(true)
        onState(AgentState.WAITING, null)
        svc.overlay.showConfirm(question, Prompt.yes(arabic), Prompt.no(arabic))
        svc.voice.sayCue(question)
        val ok = withTimeoutOrNull(CONFIRM_TIMEOUT_MS) { box.await() } ?: false
        confirmBox = null
        svc.overlay.hideConfirm()
        lastActivityAt = SystemClock.uptimeMillis()
        if (ok) { approvedRisk = riskCategory; approvedUntil = lastActivityAt + 25_000 }
        return ok
    }

    // ---- Audio out (24 kHz PCM16) ----

    @Synchronized
    private fun initAudioOut() {
        if (audioTrack != null) return
        val sampleRate = 24000
        val minBuf = AudioTrack.getMinBufferSize(sampleRate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val track = AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build())
            .setAudioFormat(AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build())
            .setBufferSizeInBytes(maxOf(minBuf * 2, 16384))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build().apply { play() }
        audioTrack = track
        playThread = Thread({
            try {
                while (!closed) {
                    val bytes = playQueue.take()
                    runCatching { track.write(bytes, 0, bytes.size) }
                }
            } catch (_: InterruptedException) {}
        }, "PhoneDive-OaiAudio").apply { start() }
    }

    private fun playPcm(bytes: ByteArray) {
        val now = SystemClock.uptimeMillis()
        playbackEndsAt = maxOf(playbackEndsAt, now) + bytes.size / 48L
        playQueue.offer(bytes)
    }

    // ---- Audio in (24 kHz PCM16 — OpenAI Realtime native rate) ----

    @SuppressLint("MissingPermission")
    private fun startMicLoop() {
        recorderJob?.cancel()
        recorderJob = scope.launch {
            val rate = 24000
            val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val chunkBytes = 4800 // 100 ms of 24 kHz 16-bit mono PCM
            var rec: AudioRecord? = null
            val comm = svc.prefs.liveMicSource == "comm"
            val source = if (comm) MediaRecorder.AudioSource.VOICE_COMMUNICATION else MediaRecorder.AudioSource.MIC
            for (attempt in 0 until 6) {
                val candidate = runCatching {
                    AudioRecord(source, rate, AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT, maxOf(minBuf * 2, chunkBytes * 4))
                }.getOrNull()
                if (candidate != null && candidate.state == AudioRecord.STATE_INITIALIZED) { rec = candidate; break }
                runCatching { candidate?.release() }
                delay(150)
            }
            if (rec == null) {
                main.post { onError("Could not open microphone for OpenAI Realtime") }
                return@launch
            }
            val aec = if (comm && AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(rec.audioSessionId)?.apply { enabled = true } else null
            val ns = if (comm && NoiseSuppressor.isAvailable()) NoiseSuppressor.create(rec.audioSessionId)?.apply { enabled = true } else null
            L.i(TAG, "oai-rt: mic open 24kHz (source=${if (comm) "comm" else "mic"})")
            val buf = ByteArray(chunkBytes)
            try {
                rec.startRecording()
                while (isActive && !closed && micStreaming) {
                    val n = rec.read(buf, 0, buf.size)
                    if (n <= 0) continue
                    var sumSq = 0.0
                    var i = 0
                    while (i + 1 < n) {
                        val s = ((buf[i + 1].toInt() shl 8) or (buf[i].toInt() and 0xFF)).toShort().toDouble()
                        sumSq += s * s
                        i += 2
                    }
                    val rms = sqrt(sumSq / (n / 2).coerceAtLeast(1))
                    onRms((rms / 900.0).toFloat().coerceIn(0f, 10f))
                    val now = SystemClock.uptimeMillis()
                    if (!comm && now < playbackEndsAt + 250) continue
                    val b64 = Base64.encodeToString(buf, 0, n, Base64.NO_WRAP)
                    send("{\"type\":\"input_audio_buffer.append\",\"audio\":\"$b64\"}")
                }
            } finally {
                runCatching { rec.stop() }
                runCatching { rec.release() }
                runCatching { aec?.release() }
                runCatching { ns?.release() }
            }
        }
    }

    companion object {
        private const val TAG = "PhoneDiveOaiRT"
        private const val DISCONNECT_IDLE_MS = 60_000L
        private const val CONFIRM_TIMEOUT_MS = 30_000L
        private const val MAX_RETRIES = 2
        private const val MAX_PENDING = 80
        private val MARK_VERBS = setOf("point", "arrow", "box", "clear")
    }
}
