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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.sqrt

/**
 * Live voice agent on the Gemini Live API (`gemini-live-1` or `gemini-4-live`, `BidiGenerateContent`).
 * One model hears the audio, sees the screen, speaks, and calls the phone tools. It can act on the first part
 * of a sentence while the user still speaks.
 *
 * - The server finds the end of speech (automatic activity detection).
 * - The connection opens when the microphone opens, and it closes after [DISCONNECT_IDLE_MS] with no activity.
 *   Each connection counts as one request against the daily limit of the Free Tier.
 * - With [autoSleep] the microphone closes after [sleepAfterMs] with no speech and no model activity.
 * - Screen frames go to the model only while a conversation is active.
 * - A risky action (send, pay, delete, install) waits for a "yes" from the user: a tap or a spoken answer.
 */
class GeminiLiveClient(
    private val svc: AgentService,
    private val apiKey: String,
    private val model: String,
    private val voiceName: String,
    /** true in Smart and Hey Jarvis modes. false in Live mode: the microphone stays open. */
    private val autoSleep: Boolean,
    private val sleepAfterMs: Long,
    private val onState: (AgentState, String?) -> Unit,
    private val onUserTranscript: (String) -> Unit,
    private val onAgentTranscript: (String) -> Unit,
    private val onRms: (Float) -> Unit,
    private val onMicSleep: () -> Unit,
    private val onError: (String) -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var ws: WebSocket? = null
    @Volatile private var sockId = 0
    @Volatile private var setupReady = false
    @Volatile private var closed = false
    private val pending = ArrayDeque<String>() // Messages that wait for the connection. Guarded by itself.
    private var connectStartedAt = 0L
    private var failures = 0
    private var resumptionHandle: String? = null
    private var handleAt = 0L

    private var recorderJob: Job? = null
    private var watchdogJob: Job? = null
    private var audioTrack: AudioTrack? = null
    private val playQueue = LinkedBlockingQueue<ByteArray>()
    private var playThread: Thread? = null
    @Volatile private var playbackEndsAt = 0L

    private var lastFrameAt = 0L
    private var lastFrameFingerprint = 0

    @Volatile var micStreaming = false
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
    private var turnEnded = true
    private var userLogged = ""
    // True from a phone action until the next sentence of the user. The app then plays no voice and shows no answer card.
    @Volatile private var actionMode = false
    private var freshUtterance = false
    @Volatile private var confirmBox: CompletableDeferred<Boolean>? = null
    @Volatile private var confirmShownAt = 0L
    @Volatile private var confirmHeardStart = false
    private var approvedRisk: String? = null
    private var approvedUntil = 0L

    fun start() {
        closed = false
        if (!autoSleep) setMicActive(true)
    }

    /** Opens or closes the microphone. [hold] keeps it open until [releaseHold] (push-to-talk). */
    fun setMicActive(active: Boolean, hold: Boolean = false) {
        holdOpen = active && hold
        if (micStreaming == active) return
        micStreaming = active
        lastActivityAt = SystemClock.uptimeMillis()
        if (active) {
            svc.wake.stop() // The wake word must release the microphone first.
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
            send("{\"realtimeInput\":{\"audioStreamEnd\":true}}")
            if (!modelBusy && toolsRunning == 0) onState(AgentState.IDLE, null)
        }
    }

    /** Push-to-talk released. The microphone stays open for a follow-up, then sleeps by itself. */
    fun releaseHold() {
        holdOpen = false
        lastActivityAt = SystemClock.uptimeMillis()
    }

    /** Sends a typed message into the live session. */
    fun sendText(text: String) {
        stopPlayback()
        ensureConnected()
        lastActivityAt = SystemClock.uptimeMillis()
        modelBusy = true
        actionMode = false
        pushScreenIfChanged(force = true)
        send(JSONObject().put("clientContent", JSONObject()
            .put("turns", JSONArray().put(JSONObject()
                .put("role", "user")
                .put("parts", JSONArray().put(JSONObject().put("text", text)))))
            .put("turnComplete", true)).toString())
        onState(AgentState.THINKING, null)
    }

    fun confirmTapped(yes: Boolean) { confirmBox?.complete(yes) }

    /** Sends a screen frame when the screen changed. Only while a conversation is active (maximum 1 frame a second). */
    fun pushScreenIfChanged(force: Boolean = false) {
        if (!setupReady || closed) return
        if (!micStreaming && !modelBusy && toolsRunning == 0) return
        val now = SystemClock.uptimeMillis()
        if (!force && now - lastFrameAt < 1100) return
        lastFrameAt = now
        // The capture hides the overlay for a moment, so it must run on the main thread.
        scope.launch(Dispatchers.Main) { pushScreenNow(force) }
    }

    /**
     * Captures and sends one frame, and returns after the send. A tool result must come after the
     * frame of the new screen: when the frame came later, the model read the old screen and retried.
     * 768 px at quality 75 gave the best tap accuracy in the iPhone vision test.
     */
    private suspend fun pushScreenNow(force: Boolean) = withContext(Dispatchers.Main) {
        if (!setupReady || closed) return@withContext
        val obs = svc.screen.tree()
        if (!force && obs.fingerprint == lastFrameFingerprint) return@withContext
        lastFrameFingerprint = obs.fingerprint
        lastFrameAt = SystemClock.uptimeMillis()
        val b64 = svc.screen.captureClean(maxDim = 768, quality = 75, somFor = if (obs.labelled < 6) obs else null)
        if (b64 != null) {
            send("{\"realtimeInput\":{\"video\":{\"mimeType\":\"image/jpeg\",\"data\":\"$b64\"}}}")
        }
    }

    fun stopPlayback() {
        playQueue.clear()
        playbackEndsAt = 0L
        runCatching {
            audioTrack?.pause()
            audioTrack?.flush()
            audioTrack?.play()
        }
    }

    fun close() {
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
            if (setupReady) ws?.send(json)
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
        setupReady = false
        connectStartedAt = SystemClock.uptimeMillis()
        val url = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta." +
            "GenerativeService.BidiGenerateContent?key=$apiKey"
        L.i(TAG, "live: connecting ($model)")
        ws = Http.cloud.newWebSocket(Request.Builder().url(url).build(), Listener(id))
    }

    private fun disconnect() {
        sockId++ // Events of the old socket are ignored from now.
        setupReady = false
        userSpeaking = false
        modelBusy = false
        synchronized(pending) { pending.clear() }
        runCatching { ws?.close(1000, "idle") }
        ws = null
    }

    private fun startWatchdog() {
        watchdogJob = scope.launch {
            while (isActive && !closed) {
                delay(400)
                val now = SystemClock.uptimeMillis()
                // A lost "end of activity" message must not keep the microphone open for all time.
                if (userSpeaking && now - userSpeakingSince > 60_000) userSpeaking = false
                val quiet = !userSpeaking && !modelBusy && toolsRunning == 0 && confirmBox == null
                val idleFor = now - maxOf(lastActivityAt, playbackEndsAt)
                if (micStreaming && autoSleep && !holdOpen && quiet && idleFor > sleepAfterMs) {
                    L.i(TAG, "live: microphone sleeps after ${idleFor} ms with no activity")
                    main.post {
                        if (closed || !micStreaming) return@post
                        setMicActive(false)
                        onMicSleep()
                    }
                }
                if (!micStreaming && ws != null && quiet && idleFor > DISCONNECT_IDLE_MS) {
                    L.i(TAG, "live: disconnecting after ${idleFor} ms idle")
                    disconnect()
                }
            }
        }
    }

    private fun buildSetupFrame(): String {
        val sys = """
You are PhoneDive Live, an ultra-fast real-time Android voice & screen agent (better than Skydive).
- Understand Arabic (all dialects), English, and mixed Arabic+English seamlessly.
- CRITICAL PRIVACY & NOISE RULE: If you hear distant background speech, TV, or the user talking to someone else beside them (not addressing the phone), stay COMPLETELY SILENT and call NO tools.
${actionRule()}
- Speak only in two cases: (1) the user asked a question that needs a spoken answer; (2) you cannot continue without one missing detail, then ask one short question.
- Act on each finished part of a request at once. If the user continues the sentence, continue from the current screen.
- Use Android Intent Teleportation commands (`maps`, `navigate`, `yt`, `playstore`, `websearch`, `settings`, `default`, `timer`, `alarm`) whenever possible. To open an app use `open "App"`.
- Call `read_screen` first whenever you need exact element `#N` IDs before tapping/typing.
- The phone asks the user to confirm each risky action (send, pay, buy, delete, post, install, call). Do not ask again yourself. If a tool result says the user declined, stop that action.
- Keep spoken answers direct and concise in clear, normal Arabic (no forced dialect slang) or English matching the user.
        """.trimIndent()

        val tools = JSONArray().put(JSONObject().put("functionDeclarations", JSONArray()
            .put(JSONObject()
                .put("name", "read_screen")
                .put("description", "Read the current Android app's numbered UI element table (#1, #2, ...) and active app name.")
                .put("parameters", JSONObject().put("type", "OBJECT").put("properties", JSONObject())))
            .put(JSONObject()
                .put("name", "run_commands")
                .put("description", "Execute one or more PhoneDive Android commands separated by newlines: tap #N, tap X Y, long #N, drag #A #B, scroll down|up, type \"text\" [#N], key backspace|search|select_all, enter, back, home, open \"App\", open \"App\" -> \"Tab\", settings \"wifi|bluetooth|display|sound|battery|storage|apps\", default \"camera|browser|maps|calculator\", maps \"query\", navigate \"place\", yt \"query\", playstore \"app\", websearch \"query\", timer SECONDS, alarm HOUR MIN, point #N \"label\", arrow #A #B \"label\", box #N \"label\", clear.")
                .put("parameters", JSONObject()
                    .put("type", "OBJECT")
                    .put("properties", JSONObject()
                        .put("commands", JSONObject().put("type", "STRING").put("description", "Newline-separated PhoneDive commands.")))
                    .put("required", JSONArray().put("commands"))))
            .put(JSONObject()
                .put("name", "phone_brain")
                .put("description", "Read recent notifications, latest SMS/app OTP code, or current clipboard text.")
                .put("parameters", JSONObject()
                    .put("type", "OBJECT")
                    .put("properties", JSONObject()
                        .put("source", JSONObject().put("type", "STRING").put("description", "notifications | otp | clipboard")))
                    .put("required", JSONArray().put("source"))))
        ))

        val vad = JSONObject()
            .put("disabled", false)
            .put("startOfSpeechSensitivity", "START_SENSITIVITY_LOW") // Fewer starts from distant speech.
            .put("endOfSpeechSensitivity", "END_SENSITIVITY_HIGH")
            .put("silenceDurationMs", SILENCE_MS)

        val handle = resumptionHandle?.takeIf { SystemClock.uptimeMillis() - handleAt < HANDLE_MAX_AGE_MS }
        val setup = JSONObject()
            .put("model", "models/$model")
            .put("generationConfig", JSONObject()
                .put("responseModalities", JSONArray().put("AUDIO"))
                .put("speechConfig", JSONObject()
                    .put("voiceConfig", JSONObject()
                        .put("prebuiltVoiceConfig", JSONObject().put("voiceName", voiceName)))))
            .put("systemInstruction", JSONObject().put("parts", JSONArray().put(JSONObject().put("text", sys))))
            .put("tools", tools)
            .put("realtimeInputConfig", JSONObject()
                .put("automaticActivityDetection", vad)
                .put("activityHandling", "START_OF_ACTIVITY_INTERRUPTS"))
            .put("inputAudioTranscription", JSONObject())
            .put("outputAudioTranscription", JSONObject())
            .put("contextWindowCompression", JSONObject().put("slidingWindow", JSONObject()))
            .put("sessionResumption", JSONObject().apply { handle?.let { put("handle", it) } })

        return JSONObject().put("setup", setup).toString()
    }

    private inner class Listener(private val id: Int) : WebSocketListener() {
        private var sawGoAway = false

        override fun onOpen(webSocket: WebSocket, response: Response) {
            if (id != sockId) return
            webSocket.send(buildSetupFrame())
        }

        // The Live API sends its JSON messages as binary frames.
        override fun onMessage(webSocket: WebSocket, bytes: ByteString) = onJson(webSocket, bytes.utf8())
        override fun onMessage(webSocket: WebSocket, text: String) = onJson(webSocket, text)

        private fun onJson(webSocket: WebSocket, raw: String) {
            if (id != sockId) return
            val msg = runCatching { JSONObject(raw) }.getOrNull() ?: return
            val now = SystemClock.uptimeMillis()
            if (msg.has("setupComplete")) {
                failures = 0
                L.i(TAG, "live: connected in ${now - connectStartedAt} ms ($model)")
                initAudioOut()
                synchronized(pending) {
                    setupReady = true
                    for (m in pending) webSocket.send(m)
                    pending.clear()
                }
                if (micStreaming) pushScreenIfChanged(force = true)
                return
            }
            msg.optJSONObject("sessionResumptionUpdate")?.let { upd ->
                val h = upd.optString("newHandle")
                if (h.isNotBlank() && upd.optBoolean("resumable", true)) { resumptionHandle = h; handleAt = now }
            }
            if (msg.has("goAway")) {
                L.i(TAG, "live: server asked to reconnect (goAway)")
                sawGoAway = true
                val active = micStreaming || modelBusy || toolsRunning > 0
                disconnect()
                if (active) scope.launch { delay(200); if (!closed && ws == null) connect() }
                return
            }
            msg.optJSONObject("voiceActivity")?.optString("type")?.let { type ->
                lastActivityAt = now
                if (type == "ACTIVITY_START") {
                    userSpeaking = true
                    userSpeakingSince = now
                    // An answer to the confirm card is not a new request.
                    freshUtterance = confirmBox == null
                    // A spoken answer counts only when the user starts to speak after the question is on the screen.
                    if (confirmBox != null && now - confirmShownAt > 500) {
                        confirmHeardStart = true
                        userTurn.setLength(0)
                        turnEnded = false
                    }
                } else if (type == "ACTIVITY_END") userSpeaking = false
            }
            msg.optJSONObject("toolCall")?.let { tc ->
                modelBusy = true
                lastActivityAt = now
                if (svc.prefs.quietAfterActions && isPhoneAction(tc) && !actionMode) {
                    // The rule of the app: an action gets no spoken reply. The model does not obey this rule by itself.
                    actionMode = true
                    stopPlayback()
                    svc.overlay.hideAnswer()
                }
                freshUtterance = false
                handleToolCalls(tc)
            }
            val sc = msg.optJSONObject("serverContent") ?: return
            if (sc.optBoolean("interrupted", false)) stopPlayback()
            sc.optJSONObject("inputTranscription")?.optString("text")?.takeIf { it.isNotEmpty() }?.let { piece ->
                lastActivityAt = now
                if (freshUtterance) { freshUtterance = false; actionMode = false }
                if (turnEnded) { userTurn.setLength(0); turnEnded = false }
                userTurn.append(piece)
                val text = userTurn.toString().trim()
                if (text.isNotEmpty()) {
                    onUserTranscript(text)
                    val box = confirmBox
                    if (box != null && confirmHeardStart) spokenAnswer(text)?.let { box.complete(it) }
                }
            }
            sc.optJSONObject("outputTranscription")?.optString("text")?.takeIf { it.isNotEmpty() }?.let { piece ->
                agentTurn.append(piece)
                val text = agentTurn.toString().trim()
                if (text.isNotEmpty() && !actionMode) onAgentTranscript(text)
            }
            val parts = sc.optJSONObject("modelTurn")?.optJSONArray("parts")
            if (parts != null && !actionMode) {
                modelBusy = true
                lastActivityAt = now
                for (i in 0 until parts.length()) {
                    val inline = parts.getJSONObject(i).optJSONObject("inlineData") ?: continue
                    if (inline.optString("mimeType").startsWith("audio/pcm")) {
                        playPcm(Base64.decode(inline.getString("data"), Base64.DEFAULT))
                    }
                }
            }
            if (sc.optBoolean("turnComplete", false)) {
                modelBusy = false
                lastActivityAt = now
                turnEnded = true
                val heard = userTurn.toString().trim()
                if (heard.isNotEmpty() && heard != userLogged) {
                    userLogged = heard
                    L.i(TAG, "live: user said: \"${heard.take(300)}\"")
                }
                val said = agentTurn.toString().trim()
                if (said.isNotEmpty()) {
                    // The model needs an answer from the user. The app shows the question but does not speak it.
                    val question = actionMode && (said.endsWith("?") || said.endsWith("؟"))
                    val how = if (!actionMode) "spoken" else if (question) "muted, shown as a question" else "muted after an action"
                    L.i(TAG, "live: model said ($how): \"${said.take(300)}\"")
                    if (question) { lastActivityAt = now; onAgentTranscript(said) }
                }
                agentTurn.setLength(0)
                if (toolsRunning == 0 && confirmBox == null) {
                    onState(if (micStreaming) AgentState.LISTENING else AgentState.IDLE, null)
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
            if (id != sockId || closed || sawGoAway) return
            val active = micStreaming || modelBusy || toolsRunning > 0
            disconnect()
            if (detail.isEmpty() && !active) return
            L.w(TAG, "live: connection dropped: ${detail.ifEmpty { "closed by the server" }} (active=$active)")
            if (!active) return
            failures++
            if (failures <= MAX_RETRIES && !detail.contains("quota", true) && !detail.contains("credits", true) &&
                !detail.contains("API key", true) && !detail.contains("not found", true)) {
                scope.launch { delay(600L * failures); if (!closed && ws == null) connect() }
            } else {
                failures = 0
                resumptionHandle = null
                main.post {
                    if (closed) return@post
                    if (micStreaming) { setMicActive(false); onMicSleep() }
                    onError("Gemini Live: ${detail.ifEmpty { "connection closed" }}")
                }
            }
        }
    }

    // ---- Tools ----

    /** True when the model changes something on the phone. A mark on the screen (point, arrow, box) is part of an answer. */
    private fun actionRule(): String = if (svc.prefs.quietAfterActions)
        "- SILENT ACTIONS: when the user asks you to DO something on the phone, your whole reply is tool calls. Say nothing before, between, or after the tool calls. No \"okay\", no \"done\", no summary, no offer of more help. When the task is finished, end your turn with no speech."
    else
        "- ACTIONS: when the user asks you to DO something on the phone, use the tools. When the task is finished, you may say one short sentence about the result. Do not narrate each step."

    private fun isPhoneAction(tc: JSONObject): Boolean {
        val calls = tc.optJSONArray("functionCalls") ?: return false
        for (i in 0 until calls.length()) {
            val c = calls.getJSONObject(i)
            if (c.optString("name") != "run_commands") continue
            val lines = c.optJSONObject("args")?.optString("commands").orEmpty().lines()
            if (lines.any { line -> Grammar.parse(line)?.let { it.verb !in MARK_VERBS } == true }) return true
        }
        return false
    }

    private val toolLock = Mutex()

    private fun handleToolCalls(tc: JSONObject) {
        val calls = tc.optJSONArray("functionCalls") ?: return
        val sock = sockId
        tools.incrementAndGet()
        scope.launch(Dispatchers.Main) {
            // One tool call at a time: two calls that ran together sent colliding gestures.
            try { toolLock.lock() } catch (e: kotlinx.coroutines.CancellationException) { tools.decrementAndGet(); throw e }
            try {
                val responses = JSONArray()
                for (i in 0 until calls.length()) {
                    val c = calls.getJSONObject(i)
                    val id = c.optString("id")
                    val name = c.optString("name")
                    val args = c.optJSONObject("args") ?: JSONObject()
                    L.i(TAG, "live: tool call: $name($args)")
                    onState(AgentState.ACTING, name)
                    val resultText = when (name) {
                        "read_screen" -> {
                            val obs = svc.screen.tree()
                            "App: ${obs.app} (${obs.pkg}), keyboard=${obs.keyboard}\n${obs.describe()}"
                        }
                        "phone_brain" -> when (args.optString("source")) {
                            "otp" -> PhoneBrain.latestOtp() ?: "No recent OTP found in notifications."
                            "clipboard" -> PhoneBrain.readClipboard(svc)
                            else -> PhoneBrain.formatNotifications(12)
                        }
                        "run_commands" -> runCommands(args.optString("commands"))
                        else -> "Unknown tool $name"
                    }
                    L.i(TAG, "live: tool result: ${resultText.lineSequence().take(4).joinToString(" | ").take(260)}")
                    responses.put(JSONObject()
                        .put("id", id)
                        .put("name", name)
                        .put("response", JSONObject().put("result", resultText)))
                }
                if (sock == sockId) {
                    send(JSONObject().put("toolResponse", JSONObject().put("functionResponses", responses)).toString())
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

    private suspend fun runCommands(raw: String): String {
        val before = svc.screen.tree()
        val log = ArrayList<String>()
        for (line in raw.lines()) {
            val cmd = Grammar.parse(line) ?: continue
            when (cmd.verb) {
                "point" -> {
                    svc.executor.target(cmd, before)?.let { (x, y) -> svc.overlay.mark(x, y, cmd.text) }
                    log += "${cmd.raw} -> shown"
                }
                "arrow" -> {
                    val a = cmd.ref?.let { before.element(it)?.bounds }
                    val b = cmd.ref2?.let { before.element(it)?.bounds }
                    if (a != null && b != null) svc.overlay.arrow(a.exactCenterX(), a.exactCenterY(), b.exactCenterX(), b.exactCenterY(), cmd.text)
                    log += "${cmd.raw} -> arrow drawn"
                }
                "box" -> {
                    cmd.ref?.let { before.element(it)?.bounds }?.let { svc.overlay.box(it, cmd.text) }
                    log += "${cmd.raw} -> box drawn"
                }
                "clear" -> { svc.overlay.clearMarks(); log += "cleared" }
                else -> {
                    val risk = Safety.risk(cmd, before, svc)
                    if (risk != null && !confirmRisk(risk)) {
                        log += "${cmd.raw} -> THE USER DECLINED. Do not try this action again."
                        break
                    }
                    val out = svc.executor.run(cmd, before)
                    log += "${cmd.raw} -> ${out.note}"
                }
            }
        }
        svc.awaitIdle(quietMs = 200, maxMs = 1100)
        val after = svc.screen.tree()
        pushScreenNow(force = true)
        return "Executed:\n${log.joinToString("\n")}\nScreen diff: ${Observation.diff(before, after)}\n" +
            "Current app: ${after.app}\n${after.describe().take(2400)}"
    }

    /**
     * A spoken "no" in any form declines. A spoken "yes" must be the full utterance and a clear yes word.
     * Words such as "install" or "send" do not count, because they are also in the request.
     */
    private fun spokenAnswer(text: String): Boolean? {
        if (Words.yesNo(text) == false) return false
        return if (Words.norm(text) in STRICT_YES) true else null
    }

    /** The phone asks the user. The answer is a tap on the card or a spoken yes or no. No answer means no. */
    private suspend fun confirmRisk(risk: String): Boolean {
        val arabic = svc.agent.userArabic
        // The model can send the same action again after the user said yes. Do not ask two times.
        if (risk == approvedRisk && SystemClock.uptimeMillis() < approvedUntil) return true
        val question = if (risk.startsWith("!")) Prompt.confirmQuestion(arabic, risk.drop(1)) else Prompt.riskyTap(arabic, risk)
        L.i(TAG, "live: waiting for user: $question")
        val box = CompletableDeferred<Boolean>()
        confirmHeardStart = false
        confirmShownAt = SystemClock.uptimeMillis()
        confirmBox = box
        if (!micStreaming) setMicActive(true)
        onState(AgentState.WAITING, null)
        svc.overlay.showConfirm(question, Prompt.yes(arabic), Prompt.no(arabic))
        val ok = withTimeoutOrNull(CONFIRM_TIMEOUT_MS) { box.await() } ?: false
        confirmBox = null
        svc.overlay.hideConfirm()
        lastActivityAt = SystemClock.uptimeMillis()
        if (ok) { approvedRisk = risk; approvedUntil = lastActivityAt + 20_000 }
        L.i(TAG, "live: user answered: ${if (ok) "yes" else "no"}")
        return ok
    }

    // ---- Audio out ----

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
        // A separate thread writes the audio, so a "stop" message from the server is never behind queued audio.
        playThread = Thread({
            try {
                while (!closed) {
                    val bytes = playQueue.take()
                    runCatching { track.write(bytes, 0, bytes.size) }
                }
            } catch (_: InterruptedException) {
            }
        }, "PhoneDive-LiveAudio").apply { start() }
    }

    private fun playPcm(bytes: ByteArray) {
        val now = SystemClock.uptimeMillis()
        playbackEndsAt = maxOf(playbackEndsAt, now) + bytes.size / 48L // 24 kHz, 16 bit: 48 bytes for each ms
        playQueue.offer(bytes)
    }

    // ---- Audio in ----

    @SuppressLint("MissingPermission")
    private fun startMicLoop() {
        recorderJob?.cancel()
        recorderJob = scope.launch {
            val rate = 16000
            val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val chunkBytes = 3200 // 100 ms of 16 kHz 16-bit mono PCM
            var rec: AudioRecord? = null
            // "comm": VOICE_COMMUNICATION, with echo cancellation from the phone, but a low level for far speech.
            // "mic": the plain microphone at full level. The app then mutes the stream while the model speaks.
            val comm = svc.prefs.liveMicSource == "comm"
            val source = if (comm) MediaRecorder.AudioSource.VOICE_COMMUNICATION else MediaRecorder.AudioSource.MIC
            // The wake word can hold the microphone for a moment. Try again a few times.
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
                main.post { onError("Could not open microphone for Live mode") }
                return@launch
            }
            val aec = if (comm && AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(rec.audioSessionId)?.apply { enabled = true } else null
            val ns = if (comm && NoiseSuppressor.isAvailable()) NoiseSuppressor.create(rec.audioSessionId)?.apply { enabled = true } else null
            L.i(TAG, "live: microphone open (source=${if (comm) "comm" else "mic"})")
            val buf = ByteArray(chunkBytes)
            var peak = 0.0
            var lastLogAt = SystemClock.uptimeMillis()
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
                    if (rms > peak) peak = rms
                    onRms((rms / 900.0).toFloat().coerceIn(0f, 10f))
                    val now = SystemClock.uptimeMillis()
                    if (now - lastLogAt > 5000) {
                        L.d(TAG, "live: mic peak rms ${peak.toInt()} in the last 5 s (speaking=$userSpeaking, model busy=$modelBusy)")
                        peak = 0.0
                        lastLogAt = now
                    }
                    // With no echo cancellation, the model must not hear its own voice from the speaker.
                    if (!comm && now < playbackEndsAt + 250) continue
                    val b64 = Base64.encodeToString(buf, 0, n, Base64.NO_WRAP)
                    send("{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\"$b64\"}}}")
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
        private const val TAG = "PhoneDiveLive"
        /** Silence that makes the model answer. Short, so it acts on each part of a sentence. */
        private const val SILENCE_MS = 550
        private const val DISCONNECT_IDLE_MS = 45_000L
        private const val HANDLE_MAX_AGE_MS = 30 * 60_000L
        private const val CONFIRM_TIMEOUT_MS = 30_000L
        private const val MAX_RETRIES = 2
        private const val MAX_PENDING = 80
        private val MARK_VERBS = setOf("point", "arrow", "box", "clear")
        private val STRICT_YES = setOf("yes", "yeah", "yep", "ok", "okay", "sure", "confirm", "go ahead", "do it",
            "yes please", "نعم", "اه", "ايوه", "ايوا", "اكيد", "تمام", "ماشي", "موافق", "اوكي", "يلا", "نعم نعم", "اه اه")
    }
}
