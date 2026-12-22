package app.phonedive

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.graphics.Region
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.InputType
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import android.view.accessibility.AccessibilityWindowInfo
import android.view.inputmethod.EditorInfo
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume

class Outcome(val ok: Boolean, val note: String)

/**
 * Turns device commands into Android input with:
 * - Android 13+ AccessibilityInputConnection (commitText, IME_ACTION_SEARCH/GO/NEXT, key chords)
 * - Region-aware safe swipe routing (avoids keyboard, overlays, SeekBars)
 * - Continuous drag gestures & pre-dispatch target recheck
 * - Compound "open App -> tap/point Label" verified locally without a 2nd LLM turn
 * - Direct Android Intent Teleportation
 */
class Executor(private val svc: AgentService) {
    private var lastGestureEnd = 0L

    fun isPasswordInput(type: Int): Boolean = when (type and (InputType.TYPE_MASK_CLASS or InputType.TYPE_MASK_VARIATION)) {
        0x81, 0x91, 0xe1, 0x12 -> true // textPassword, visiblePassword, webPassword, numberPassword
        else -> false
    }

    suspend fun run(cmd: Cmd, obs: Observation): Outcome = when (cmd.verb) {
        "tap", "long", "double" -> pointer(cmd, obs)
        "drag" -> drag(cmd, obs)
        "swipe" -> {
            val n = cmd.nums
            val ok = swipe(obs.pxX(n[0]), obs.pxY(n[1]), obs.pxX(n[2]), obs.pxY(n[3]), (n.getOrNull(4) ?: 320).toLong().coerceIn(80, 3000))
            Outcome(ok, if (ok) "swiped" else "swipe failed")
        }
        "scroll" -> scroll(cmd, obs)
        "scroll_until" -> scrollUntil(cmd.text ?: "", cmd.word ?: "down", obs)
        "wait_for" -> waitFor(cmd.text ?: "", (cmd.nums.firstOrNull() ?: 6000).toLong().coerceIn(500, 10_000))
        "type", "replace", "type_enter" -> type(cmd, obs)
        "search" -> inAppSearch(cmd.text ?: "", obs)
        "appsearch" -> appSearch(cmd.text ?: "", cmd.word ?: "")
        "key" -> sendKey(cmd.text ?: cmd.word ?: "")
        "enter" -> enter()
        "hide_keyboard" -> hideKeyboard(obs)
        "back" -> global(AccessibilityService.GLOBAL_ACTION_BACK, "went back")
        "home" -> global(AccessibilityService.GLOBAL_ACTION_HOME, "went home")
        "recents" -> global(AccessibilityService.GLOBAL_ACTION_RECENTS, "opened recent apps")
        "notifications" -> global(AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS, "opened notifications")
        "quicksettings" -> global(AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS, "opened quick settings")
        "open" -> open(cmd.text ?: "", cmd.word)
        "settings" -> Teleport.openSettings(svc, cmd.text ?: cmd.word ?: "")
        "default" -> Teleport.openDefaultApp(svc, cmd.text ?: cmd.word ?: "")
        "maps" -> Teleport.mapsSearch(svc, cmd.text ?: "", navigate = false)
        "navigate" -> Teleport.mapsSearch(svc, cmd.text ?: "", navigate = true)
        "yt" -> Teleport.youtubeSearch(svc, cmd.text ?: "")
        "playstore" -> Teleport.playStoreSearch(svc, cmd.text ?: "")
        "websearch" -> Teleport.webSearch(svc, cmd.text ?: "")
        "whatsapp" -> whatsapp(cmd.text ?: "", cmd.word ?: "")
        "sms" -> Teleport.smsDraft(svc, cmd.text ?: "", cmd.word ?: "")
        "mail" -> Teleport.emailDraft(svc, cmd.text ?: "", cmd.word ?: "", cmd.extra ?: "")
        "call" -> Teleport.dialNumber(svc, cmd.text ?: "")
        "set_clip" -> setClipboard(cmd.text ?: "")
        "volume" -> Teleport.adjustVolume(svc, cmd.text ?: cmd.word ?: "")
        "device_info" -> Outcome(true, LocalTools.deviceSummary(svc, obs.app))
        "list_apps" -> Outcome(true, svc.apps.formatListResponse(cmd.text.orEmpty(), limit = 25))
        "timer" -> Teleport.setTimer(svc, cmd.nums.firstOrNull() ?: 60, cmd.text)
        "alarm" -> Teleport.setAlarm(svc, cmd.nums.getOrNull(0) ?: 7, cmd.nums.getOrNull(1) ?: 0, cmd.text)
        "url" -> runCatching {
            svc.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(cmd.text)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            Outcome(true, "opened link")
        }.getOrElse { Outcome(false, "could not open the link") }
        else -> Outcome(false, "unknown command")
    }

    /** Screen point for a command: element #N, 0-1000 grid point, or named label ("Search", "Send"). */
    fun target(cmd: Cmd, obs: Observation): Pair<Float, Float>? {
        cmd.ref?.let { id ->
            val e = obs.element(id) ?: return null
            return e.bounds.exactCenterX() to e.bounds.exactCenterY()
        }
        if (cmd.nums.size >= 2) return obs.pxX(cmd.nums[0]) to obs.pxY(cmd.nums[1])
        cmd.text?.takeIf { it.isNotBlank() }?.let { label ->
            val e = findElementByLabel(label, obs) ?: return null
            return e.bounds.exactCenterX() to e.bounds.exactCenterY()
        }
        return null
    }

    private fun findElementByLabel(query: String, obs: Observation): Element? {
        obs.findByLabel(query)?.let { return it }
        val pq = svc.apps.phoneticKey(query)
        if (pq.length >= 4) {
            val maxDist = if (pq.length >= 7) 2 else 1
            obs.elements.firstOrNull { el ->
                val pe = svc.apps.phoneticKey(el.label)
                pe.length >= 4 && svc.apps.editDistance(pq, pe) <= maxDist
            }?.let { return it }
        }
        return null
    }

    /** Rechecks a node right before tapping so stale actions never misfire after a sudden popup or layout shift. */
    private fun refreshPoint(cmd: Cmd, obs: Observation): Pair<Float, Float>? {
        val el = cmd.ref?.let { obs.element(it) }
            ?: cmd.text?.takeIf { cmd.nums.size < 2 && it.isNotBlank() }?.let { findElementByLabel(it, obs) }
        if (el != null) {
            if (el.node.refresh()) {
                val r = Rect().also(el.node::getBoundsInScreen)
                if (!r.isEmpty && el.node.isVisibleToUser) return r.exactCenterX() to r.exactCenterY()
            }
            return el.bounds.exactCenterX() to el.bounds.exactCenterY()
        }
        if (cmd.nums.size >= 2) return obs.pxX(cmd.nums[0]) to obs.pxY(cmd.nums[1])
        return null
    }

    private suspend fun pointer(cmd: Cmd, obs: Observation): Outcome {
        if (obs.sensitiveSystemDialog) return Outcome(false, "blocked over system permission/install dialog")
        val (x, y) = refreshPoint(cmd, obs) ?: return Outcome(false, "element #${cmd.ref} is no longer visible")
        svc.overlay.cursorTo(x, y, press = true)
        val gap = MIN_TAP_GAP_MS - (SystemClock.uptimeMillis() - lastGestureEnd)
        delay(maxOf(60L, gap))
        val ok = when (cmd.verb) {
            "long" -> stroke(x, y, x, y, 620)
            "double" -> doubleTap(x, y)
            else -> stroke(x, y, x, y, 42)
        }
        if (!ok && cmd.ref != null) {
            val node = obs.element(cmd.ref)?.node
            val action = if (cmd.verb == "long") AccessibilityNodeInfo.ACTION_LONG_CLICK else AccessibilityNodeInfo.ACTION_CLICK
            if (node != null && clickable(node)?.performAction(action) == true) return Outcome(true, "${cmd.verb} done by element action")
        }
        if (ok) svc.overlay.ripple(x, y)
        return Outcome(ok, if (ok) "${cmd.verb} done" else "${cmd.verb} failed")
    }

    private suspend fun drag(cmd: Cmd, obs: Observation): Outcome {
        val (x1, y1, x2, y2) = if (cmd.ref != null && cmd.ref2 != null) {
            val a = obs.element(cmd.ref) ?: return Outcome(false, "element #${cmd.ref} not found")
            val b = obs.element(cmd.ref2) ?: return Outcome(false, "element #${cmd.ref2} not found")
            floatArrayOf(a.bounds.exactCenterX(), a.bounds.exactCenterY(), b.bounds.exactCenterX(), b.bounds.exactCenterY())
        } else if (cmd.nums.size >= 4) {
            floatArrayOf(obs.pxX(cmd.nums[0]), obs.pxY(cmd.nums[1]), obs.pxX(cmd.nums[2]), obs.pxY(cmd.nums[3]))
        } else return Outcome(false, "drag needs two targets or 4 coordinates")

        svc.overlay.cursorTo(x1, y1, press = true)
        delay(60)
        // Use Android's two-phase hold-then-slide gesture (like Joyride's continued stroke) so drag-and-drop engages reliably.
        val hold = GestureDescription.StrokeDescription(Path().apply { moveTo(x1, y1) }, 0, 260, true)
        val okHold = dispatch(GestureDescription.Builder().addStroke(hold).build(), 260, x1, y1)
        if (!okHold) return Outcome(false, "drag hold failed")
        svc.overlay.cursorTo(x2, y2, press = false)
        val move = hold.continueStroke(Path().apply { moveTo(x1, y1); lineTo(x2, y2) }, 0, 380, false)
        val okMove = dispatch(GestureDescription.Builder().addStroke(move).build(), 380, x2, y2)
        return Outcome(okMove, if (okMove) "dragged" else "drag failed")
    }

    private fun clickable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        var n: AccessibilityNodeInfo? = node
        var depth = 0
        while (n != null && depth < 8) {
            if (n.isClickable) return n
            n = n.parent; depth++
        }
        return null
    }

    /** Region-aware safe scroll (subtracts keyboard, higher system layers, and SeekBars like Freedive's AgentGesture). */
    private suspend fun scroll(cmd: Cmd, obs: Observation): Outcome {
        val baseArea: Rect = cmd.ref?.let { obs.element(it)?.bounds }
            ?: obs.elements.filter { it.scrollable }.maxByOrNull { it.bounds.width().toLong() * it.bounds.height() }?.bounds
            ?: Rect(0, obs.height / 5, obs.width, obs.height * 4 / 5)

        val safe = Region(baseArea)
        // Subtract keyboard & system overlays above the app window.
        runCatching {
            val wins = svc.windows
            val appLayer = wins.firstOrNull { it.id == obs.windowId }?.layer ?: 0
            for (w in wins) {
                if (w.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD ||
                    (w.id != obs.windowId && w.layer > appLayer && w.root?.packageName != svc.packageName)) {
                    val r = Rect().also(w::getBoundsInScreen)
                    safe.op(r, Region.Op.DIFFERENCE)
                }
            }
        }
        val area = safe.bounds.takeIf { !it.isEmpty && it.width() > 60 && it.height() > 100 } ?: baseArea
        val cx = area.exactCenterX(); val cy = area.exactCenterY()
        val dy = area.height() * 0.34f; val dx = area.width() * 0.34f
        val ok = when (cmd.word) {
            "up" -> swipe(cx, cy - dy, cx, cy + dy, 300)
            "left" -> swipe(cx - dx, cy, cx + dx, cy, 300)
            "right" -> swipe(cx + dx, cy, cx - dx, cy, 300)
            else -> swipe(cx, cy + dy, cx, cy - dy, 300)
        }
        return Outcome(ok, if (ok) "scrolled ${cmd.word}" else "scroll failed")
    }

    /**
     * Hybrid text entry:
     * 1. Focuses target field (waiting up to 900ms after a prior tap).
     * 2. Uses Android 13+ AccessibilityInputConnection.commitText when available (works in WebViews/Flutter/Compose!).
     * 3. Falls back to ACTION_SET_TEXT + caret placement.
     */
    private suspend fun type(cmd: Cmd, obs: Observation): Outcome {
        val text = cmd.text ?: return Outcome(false, "nothing to type")
        val targetEl: Element? = when {
            cmd.ref != null -> obs.element(cmd.ref)
                ?: return Outcome(false, "target field #${cmd.ref} not found on current screen; nothing was typed. Tap the field first.")
            !cmd.word.isNullOrBlank() -> findElementByLabel(cmd.word, obs)
                ?: return Outcome(false, "target field \"${cmd.word}\" not found on current screen; nothing was typed. Tap the field first.")
            else -> null
        }
        var node: AccessibilityNodeInfo? = targetEl?.node ?: focusedField()
        if (node != null) {
            node.refresh()
            if (!node.isEditable) node = editableInside(node)
        }
        // Focus target field first if needed.
        if (node != null && !node.isFocused) {
            node.performAction(AccessibilityNodeInfo.ACTION_CLICK) || node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
            delay(140)
            node.refresh()
        }
        val shouldReplace = cmd.verb == "replace"
        val shouldSubmit = cmd.verb == "type_enter"
        // Check Android 13+ IME InputConnection (handles custom editors/WebViews even without a focusable AccessibilityNode!).
        if (Build.VERSION.SDK_INT >= 33) {
            val ime = svc.inputMethod
            val info = ime?.currentInputEditorInfo
            val conn = if (ime != null && ime.currentInputStarted) ime.currentInputConnection else null
            if (conn != null && info != null && !isPasswordInput(info.inputType)) {
                val existing = node?.let { if (it.isShowingHintText) "" else it.text?.toString().orEmpty() } ?: ""
                if (shouldReplace || existing.isNotEmpty()) {
                    conn.performContextMenuAction(android.R.id.selectAll)
                }
                conn.commitText(text, 1, null)
                node?.let {
                    val r = Rect().also(it::getBoundsInScreen)
                    if (!r.isEmpty) svc.overlay.cursorTo(r.exactCenterX(), r.exactCenterY(), press = false)
                }
                if (shouldSubmit) {
                    delay(100)
                    val sub = enter()
                    return Outcome(true, "typed via IME and ${sub.note}")
                }
                return Outcome(true, if (shouldReplace) "replaced via IME" else "typed via IME")
            }
        }
        node ?: return Outcome(false, "no text field is focused; tap a field first")
        val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
        val ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
        if (ok) {
            val end = Bundle().apply {
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, text.length)
                putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, text.length)
            }
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, end)
            val r = Rect().also(node::getBoundsInScreen)
            svc.overlay.cursorTo(r.exactCenterX(), r.exactCenterY(), press = false)
            if (shouldSubmit) {
                delay(100)
                val sub = enter()
                return Outcome(true, "typed and ${sub.note}")
            }
        }
        return Outcome(ok, if (ok) (if (shouldReplace) "replaced" else "typed") else "the field refused the text")
    }

    /** Keyboard chords & editor navigation via Android 13+ AccessibilityInputConnection (ported from Joyride SkydiveEditor). */
    private suspend fun sendKey(raw: String): Outcome {
        val k = raw.trim().lowercase()
        if (Build.VERSION.SDK_INT >= 33) {
            val ime = svc.inputMethod
            val info = ime?.currentInputEditorInfo
            val conn = if (ime != null && ime.currentInputStarted) ime.currentInputConnection else null
            if (conn != null) {
                when (k) {
                    "clear", "clear_all" -> {
                        conn.performContextMenuAction(android.R.id.selectAll)
                        val now = SystemClock.uptimeMillis()
                        conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_DEL, 0))
                        conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_DEL, 0))
                        return Outcome(true, "cleared field")
                    }
                    "select_all", "ctrl+a" -> { conn.performContextMenuAction(android.R.id.selectAll); return Outcome(true, "selected all") }
                    "copy", "ctrl+c" -> { conn.performContextMenuAction(android.R.id.copy); return Outcome(true, "copied") }
                    "paste", "ctrl+v" -> { conn.performContextMenuAction(android.R.id.paste); return Outcome(true, "pasted") }
                    "cut", "ctrl+x" -> { conn.performContextMenuAction(android.R.id.cut); return Outcome(true, "cut") }
                    "undo", "ctrl+z" -> { conn.performContextMenuAction(android.R.id.undo); return Outcome(true, "undid") }
                    "tab" -> {
                        val action = info?.imeOptions?.and(EditorInfo.IME_MASK_ACTION) ?: 0
                        if (action == EditorInfo.IME_ACTION_NEXT) {
                            conn.performEditorAction(EditorInfo.IME_ACTION_NEXT); return Outcome(true, "next field")
                        }
                    }
                    "search" -> { conn.performEditorAction(EditorInfo.IME_ACTION_SEARCH); return Outcome(true, "submitted search") }
                    "go" -> { conn.performEditorAction(EditorInfo.IME_ACTION_GO); return Outcome(true, "pressed go") }
                    "next" -> { conn.performEditorAction(EditorInfo.IME_ACTION_NEXT); return Outcome(true, "pressed next") }
                    "done" -> { conn.performEditorAction(EditorInfo.IME_ACTION_DONE); return Outcome(true, "pressed done") }
                }
                val keyCode = when (k) {
                    "backspace", "del" -> KeyEvent.KEYCODE_DEL
                    "delete", "forward_delete" -> KeyEvent.KEYCODE_FORWARD_DEL
                    "left" -> KeyEvent.KEYCODE_DPAD_LEFT
                    "right" -> KeyEvent.KEYCODE_DPAD_RIGHT
                    "up" -> KeyEvent.KEYCODE_DPAD_UP
                    "down" -> KeyEvent.KEYCODE_DPAD_DOWN
                    "home" -> KeyEvent.KEYCODE_MOVE_HOME
                    "end" -> KeyEvent.KEYCODE_MOVE_END
                    "enter", "return" -> KeyEvent.KEYCODE_ENTER
                    else -> -1
                }
                if (keyCode > 0) {
                    val now = SystemClock.uptimeMillis()
                    conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0))
                    conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, keyCode, 0))
                    return Outcome(true, "pressed $k")
                }
            }
        }
        if (k == "clear" || k == "clear_all") {
            val node = focusedField()
            if (node != null) {
                val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, "") }
                if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) return Outcome(true, "cleared field")
            }
        }
        if (k == "enter" || k == "search" || k == "go") return enter()
        return Outcome(false, "no active keyboard connection for key \"$k\"")
    }

    private fun editableInside(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (node.isEditable) return node
        for (i in 0 until node.childCount) node.getChild(i)?.let { c -> editableInside(c)?.let { return it } }
        return null
    }

    private suspend fun focusedField(): AccessibilityNodeInfo? {
        val until = SystemClock.uptimeMillis() + 900
        while (true) {
            svc.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.let { if (it.isEditable) return it }
            if (SystemClock.uptimeMillis() > until) break
            delay(50)
        }
        val fields = ArrayList<AccessibilityNodeInfo>()
        fun walk(n: AccessibilityNodeInfo?, depth: Int) {
            if (n == null || depth > 40 || fields.size > 1) return
            if (n.isEditable && n.isVisibleToUser) fields += n
            for (i in 0 until n.childCount) walk(n.getChild(i), depth + 1)
        }
        walk(svc.rootInActiveWindow, 0)
        return fields.singleOrNull()
    }

    /** Submits search/go/next/enter using Android 13+ InputConnection first, then ACTION_IME_ENTER fallback. */
    private suspend fun enter(): Outcome {
        if (Build.VERSION.SDK_INT >= 33) {
            val ime = svc.inputMethod
            val info = ime?.currentInputEditorInfo
            val conn = if (ime != null && ime.currentInputStarted) ime.currentInputConnection else null
            if (conn != null && info != null) {
                val action = info.imeOptions and EditorInfo.IME_MASK_ACTION
                if (action in EditorInfo.IME_ACTION_GO..EditorInfo.IME_ACTION_PREVIOUS) {
                    conn.performEditorAction(action)
                    return Outcome(true, "submitted IME action")
                }
                val now = SystemClock.uptimeMillis()
                conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_ENTER, 0))
                conn.sendKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, KeyEvent.KEYCODE_ENTER, 0))
                return Outcome(true, "pressed enter")
            }
        }
        val node = focusedField() ?: return Outcome(false, "no focused field for enter")
        val ok = node.performAction(AccessibilityAction.ACTION_IME_ENTER.id)
        return Outcome(ok, if (ok) "pressed enter" else "enter failed")
    }

    private fun global(action: Int, note: String): Outcome {
        val ok = svc.performGlobalAction(action)
        return Outcome(ok, if (ok) note else "$note failed")
    }

    /**
     * Opens an app. If [thenTapLabel] is given (compound "open App -> Tab"), waits for the app to settle
     * and taps the matching visible tab/button locally without burning a second LLM turn!
     */
    private fun setClipboard(text: String): Outcome = runCatching {
        val cm = svc.getSystemService(ClipboardManager::class.java) ?: return Outcome(false, "clipboard unavailable")
        cm.setPrimaryClip(ClipData.newPlainText("PhoneDive", text))
        Outcome(true, "copied \"${text.take(40)}\" to clipboard")
    }.getOrElse { Outcome(false, "clipboard write failed") }

    private fun hideKeyboard(obs: Observation): Outcome {
        if (!obs.keyboard) return Outcome(true, "keyboard already closed")
        return global(AccessibilityService.GLOBAL_ACTION_BACK, "hid keyboard")
    }

    /** Deterministic in-app search: finds search box/button, opens if needed, clears, types, and submits! */
    private suspend fun inAppSearch(query: String, obs: Observation): Outcome {
        if (query.isBlank()) return Outcome(false, "search requires a query")
        val hints = listOf("search", "find", "بحث", "ابحث", "البحث", "explore", "استكشف")
        fun isSearchLabel(lbl: String): Boolean {
            val n = Words.norm(lbl)
            return hints.any { n == it || n.startsWith("$it ") || n.contains("search") || n.contains("بحث") }
        }
        // 1. If an editable search field is already visible, replace & submit right away!
        val existingField = obs.elements.firstOrNull { it.editable && (isSearchLabel(it.label) || obs.elements.count { e -> e.editable } == 1) }
        if (existingField != null) {
            return type(Cmd("type_enter", ref = existingField.id, text = query, raw = "type_enter \"$query\" #${existingField.id}"), obs)
        }
        // 2. Otherwise tap the Search icon/button/bar, wait for the search field to appear, then type & submit!
        val searchBtn = obs.elements.firstOrNull { isSearchLabel(it.label) || it.viewId.contains("search", true) }
            ?: return Outcome(false, "no Search button or search box found on current screen")
        val tapRes = pointer(Cmd("tap", ref = searchBtn.id, raw = "tap #${searchBtn.id}"), obs)
        if (!tapRes.ok) return tapRes
        svc.awaitIdle(quietMs = 180, maxMs = 1000)
        val fresh = svc.screen.tree()
        val field = fresh.elements.firstOrNull { it.editable }
            ?: return Outcome(false, "tapped \"${searchBtn.label}\" but no search input opened yet")
        return type(Cmd("type_enter", ref = field.id, text = query, raw = "type_enter \"$query\" #${field.id}"), fresh)
    }

    /** Opens an app and searches inside it in ONE deterministic command (native ACTION_SEARCH or in-app search). */
    private suspend fun appSearch(appName: String, query: String): Outcome {
        val comp = svc.apps.find(appName) ?: run {
            val suggestions = svc.apps.search(appName, limit = 6)
            return Outcome(false, "no installed app matched \"$appName\". Closest: ${suggestions.joinToString(", ")}")
        }
        if (Teleport.nativeAppSearch(svc, comp, query)) {
            return Outcome(true, "searched \"$query\" in ${comp.packageName}")
        }
        if (!svc.apps.launch(comp)) return Outcome(false, "could not open \"$appName\"")
        val until = SystemClock.uptimeMillis() + 2600
        while (svc.rootInActiveWindow?.packageName?.toString() != comp.packageName && SystemClock.uptimeMillis() < until) delay(50)
        svc.awaitIdle(quietMs = 200, maxMs = 1200)
        val fresh = svc.screen.tree()
        val res = inAppSearch(query, fresh)
        return Outcome(res.ok, "opened ${comp.packageName} -> ${res.note}")
    }

    /** Scrolls deterministically up to 6 times until [target] appears on screen, returning its exact #N ID! */
    private suspend fun scrollUntil(target: String, direction: String, initialObs: Observation): Outcome {
        if (target.isBlank()) return Outcome(false, "scroll_until requires target text")
        findElementByLabel(target, initialObs)?.let {
            return Outcome(true, "\"${it.label}\" is already visible at #${it.id} (${initialObs.gridX(it.bounds.centerX())},${initialObs.gridY(it.bounds.centerY())})")
        }
        var obs = initialObs
        for (step in 1..6) {
            val beforeFp = obs.fingerprint
            val out = scroll(Cmd("scroll", word = direction, raw = "scroll $direction"), obs)
            if (!out.ok) return out
            svc.awaitIdle(quietMs = 180, maxMs = 1000)
            obs = svc.screen.tree()
            findElementByLabel(target, obs)?.let {
                return Outcome(true, "found \"${it.label}\" at #${it.id} (${obs.gridX(it.bounds.centerX())},${obs.gridY(it.bounds.centerY())}) after $step scroll(s)")
            }
            if (obs.fingerprint == beforeFp) {
                return Outcome(false, "reached end of list after $step scroll(s); \"$target\" not found")
            }
        }
        return Outcome(false, "\"$target\" not visible after 6 scrolls $direction")
    }

    /** Waits deterministically up to [timeoutMs] for [target] text/element to appear on screen. */
    private suspend fun waitFor(target: String, timeoutMs: Long): Outcome {
        if (target.isBlank()) return Outcome(false, "wait_for requires target text")
        val until = SystemClock.uptimeMillis() + timeoutMs
        while (SystemClock.uptimeMillis() < until) {
            val obs = svc.screen.tree()
            findElementByLabel(target, obs)?.let {
                return Outcome(true, "\"${it.label}\" appeared at #${it.id} (${obs.gridX(it.bounds.centerX())},${obs.gridY(it.bounds.centerY())})")
            }
            delay(250)
        }
        return Outcome(false, "timed out waiting ${timeoutMs}ms for \"$target\"")
    }

    /** Direct WhatsApp chat by number (wa.me draft) or by contact name (open WhatsApp + search + draft without sending). */
    private suspend fun whatsapp(target: String, message: String): Outcome {
        val digits = target.filter { it.isDigit() }
        if (digits.length >= 7) return Teleport.whatsappNumber(svc, digits, message)
        val searchRes = appSearch("WhatsApp", target)
        if (!searchRes.ok || message.isBlank()) return searchRes
        // Do not silently drop `message`: wait for search results, open the matching contact row, and type draft without sending.
        svc.awaitIdle(quietMs = 200, maxMs = 1100)
        val resultsObs = svc.screen.tree()
        val normTarget = Words.norm(target)
        val contactRow = resultsObs.elements.firstOrNull { el ->
            !el.editable && resultsObs.gridY(el.bounds.centerY()) in 160..820 && run {
                val l = Words.norm(el.label)
                l == normTarget || l.startsWith(normTarget) || (normTarget.length >= 3 && l.contains(normTarget))
            }
        }
        if (contactRow != null) {
            val tapOut = pointer(Cmd("tap", ref = contactRow.id, raw = "tap #${contactRow.id}"), resultsObs)
            if (tapOut.ok) {
                svc.awaitIdle(quietMs = 200, maxMs = 1100)
                val chatObs = svc.screen.tree()
                val compose = chatObs.elements.firstOrNull { it.editable }
                if (compose != null) {
                    val typed = type(Cmd("type", ref = compose.id, text = message, raw = "type \"$message\" #${compose.id}"), chatObs)
                    if (typed.ok) {
                        return Outcome(true, "opened WhatsApp chat with \"${contactRow.label}\" and typed draft \"${message.take(40)}\" (not sent yet)")
                    }
                }
                return Outcome(false, "opened WhatsApp chat with \"${contactRow.label}\", but could not type \"${message.take(40)}\" — tap the message input and call `type`")
            }
        }
        return Outcome(false, "searched WhatsApp for \"$target\", but message \"${message.take(40)}\" was NOT typed yet — tap the matching contact on screen, then run `type`")
    }

    private suspend fun open(name: String, thenTapLabel: String? = null): Outcome {
        val component = svc.apps.find(name) ?: run {
            val suggestions = svc.apps.search(name, limit = 6)
            val hint = if (suggestions.isNotEmpty())
                " Closest installed apps: ${suggestions.joinToString(", ")}. Call open with one of those exact names or use list_apps."
            else " Use list_apps to see installed app names."
            return Outcome(false, "no installed app matched \"$name\".$hint")
        }
        if (!svc.apps.launch(component)) return Outcome(false, "could not open \"$name\"")
        // Wait briefly for the launched app window to actually move to the foreground so the model sees it immediately.
        val until = SystemClock.uptimeMillis() + if (thenTapLabel.isNullOrBlank()) 1600 else 2600
        while (svc.rootInActiveWindow?.packageName?.toString() != component.packageName && SystemClock.uptimeMillis() < until) {
            delay(50)
        }
        if (thenTapLabel.isNullOrBlank()) return Outcome(true, "opened ${component.packageName}")

        // Wait for the target package to settle, then tap the requested tab/control.
        svc.awaitIdle(quietMs = 200, maxMs = 1200)
        val fresh = svc.screen.tree()
        val match = fresh.findByLabel(thenTapLabel)
            ?: return Outcome(true, "opened ${component.packageName} (\"$thenTapLabel\" not visible yet)")
        val tapRes = pointer(Cmd("tap", ref = match.id, raw = "tap #${match.id}"), fresh)
        return Outcome(tapRes.ok, "opened ${component.packageName} and tapped \"${match.label}\"")
    }

    /** Closes the foreground app via Recents swipe-up, then returns home. */
    suspend fun closeCurrentApp(): Outcome {
        if (!svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS)) {
            return Outcome(false, "could not open recent apps")
        }
        delay(440)
        val (w, h) = svc.screen.size()
        swipe(w * 0.50f, h * 0.62f, w * 0.50f, h * 0.14f, 220)
        delay(280)
        svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
        return Outcome(true, "closed foreground app")
    }

    /** Closes all recent apps via the OEM Clear All button (or swipes up cards), then returns home. */
    suspend fun closeAllApps(): Outcome {
        if (!svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS)) {
            return Outcome(false, "could not open recent apps")
        }
        delay(480)
        val obs = svc.screen.tree()
        val clearHints = listOf("clear all", "close all", "dismiss all", "مسح الكل", "إغلاق الكل", "اغلاق الكل")
        val clearBtn = obs.elements.firstOrNull { el ->
            val n = Words.norm(el.label)
            clearHints.any { n == it || n.contains(it) }
        }
        if (clearBtn != null) {
            pointer(Cmd("tap", ref = clearBtn.id, raw = "tap #${clearBtn.id}"), obs)
            delay(320)
        } else {
            val (w, h) = svc.screen.size()
            repeat(4) {
                swipe(w * 0.50f, h * 0.62f, w * 0.50f, h * 0.14f, 200)
                delay(240)
            }
        }
        svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
        return Outcome(true, "closed recent apps")
    }

    /** Opens two installed apps side-by-side in Android split-screen mode. */
    suspend fun splitApps(firstApp: String, secondApp: String): Outcome {
        val c1 = svc.apps.find(firstApp) ?: return Outcome(false, "could not find \"$firstApp\"")
        val c2 = svc.apps.find(secondApp) ?: return Outcome(false, "could not find \"$secondApp\"")
        if (!svc.apps.launch(c1)) return Outcome(false, "could not open \"$firstApp\"")
        val until = SystemClock.uptimeMillis() + 2200
        while (svc.rootInActiveWindow?.packageName?.toString() != c1.packageName && SystemClock.uptimeMillis() < until) {
            delay(50)
        }
        delay(220)
        val toggled = svc.performGlobalAction(AccessibilityService.GLOBAL_ACTION_TOGGLE_SPLIT_SCREEN)
        delay(550)
        val ok2 = runCatching {
            val intent = Intent(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .setComponent(c2)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT or Intent.FLAG_ACTIVITY_MULTIPLE_TASK)
            svc.startActivity(intent)
            true
        }.getOrDefault(false)
        if (!ok2) svc.apps.launch(c2)
        return Outcome(toggled || ok2, "split ${c1.packageName} with ${c2.packageName}")
    }

    private suspend fun doubleTap(x: Float, y: Float): Boolean {
        val p = Path().apply { moveTo(x, y) }
        val d = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(p, 0, 40))
            .addStroke(GestureDescription.StrokeDescription(Path().apply { moveTo(x, y) }, 120, 40))
            .build()
        return dispatch(d, 220, x, y)
    }

    private suspend fun stroke(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long): Boolean {
        val path = Path().apply { moveTo(x1, y1); if (x1 != x2 || y1 != y2) lineTo(x2, y2) }
        return dispatch(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, ms)).build(), ms, x1, y1)
    }

    suspend fun swipe(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long): Boolean {
        val (w, h) = svc.screen.size()
        fun cx(v: Float) = v.coerceIn(1f, w - 2f)
        fun cy(v: Float) = v.coerceIn(1f, h - 2f)
        svc.overlay.cursorTo(cx(x1), cy(y1), press = false)
        return stroke(cx(x1), cy(y1), cx(x2), cy(y2), ms)
    }

    private suspend fun dispatch(gesture: GestureDescription, ms: Long, x: Float, y: Float): Boolean {
        svc.ownTouchUntil = SystemClock.uptimeMillis() + ms + 400
        svc.overlay.passThrough(true, x, y)
        try { return send(gesture) } finally {
            lastGestureEnd = SystemClock.uptimeMillis()
            withContext(NonCancellable) { svc.overlay.passThrough(false) }
        }
    }

    private suspend fun send(gesture: GestureDescription): Boolean = suspendCancellableCoroutine { cont ->
        val sent = svc.dispatchGesture(gesture, object : AccessibilityService.GestureResultCallback() {
            override fun onCompleted(g: GestureDescription) { if (cont.isActive) cont.resume(true) }
            override fun onCancelled(g: GestureDescription) { if (cont.isActive) cont.resume(false) }
        }, null)
        if (!sent && cont.isActive) cont.resume(false)
    }

    private companion object { const val MIN_TAP_GAP_MS = 160L }
}
