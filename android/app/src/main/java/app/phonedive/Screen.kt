package app.phonedive

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.os.Build
import android.os.SystemClock
import android.util.Base64
import android.view.Display
import android.view.WindowManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.ByteArrayOutputStream
import kotlin.coroutines.resume
import kotlin.math.roundToInt

class Element(
    val id: Int,
    val node: AccessibilityNodeInfo,
    val bounds: Rect,
    val role: String,
    val label: String,
    val value: String,
    val viewId: String,
    val editable: Boolean,
    val scrollable: Boolean,
    val password: Boolean,
    val flags: List<String>,
)

/** One look at the screen: semantic element table, optional 960px (or Set-of-Marks) screenshot, and fingerprint. */
class Observation(
    val pkg: String,
    val app: String,
    val elements: List<Element>,
    val width: Int,
    val height: Int,
    val keyboard: Boolean,
    val windowSerial: Int,
    val windowId: Int = -1,
    val sensitiveSystemDialog: Boolean = false,
    val takenAt: Long = SystemClock.uptimeMillis(),
    val splitPanes: List<WindowBox> = emptyList(),
) {
    var image: String? = null
    var somAnnotated: Boolean = false

    val labelled get() = elements.count { it.label.isNotEmpty() }

    /** Fingerprint changes when package, labels, flags, or editor text lengths change (catches keypad progress!). */
    val fingerprint: Int by lazy {
        val sb = StringBuilder(pkg).append('|').append(keyboard).append('|')
        for (e in elements) {
            sb.append(e.label).append(':').append(e.value.length).append(':').append(e.flags).append(';')
        }
        sb.toString().hashCode()
    }

    val signature get() = fingerprint

    fun element(id: Int) = elements.getOrNull(id - 1)

    fun gridX(px: Int) = (px * 1000L / width).toInt().coerceIn(0, 1000)
    fun gridY(px: Int) = (px * 1000L / height).toInt().coerceIn(0, 1000)
    fun pxX(grid: Int) = (grid.coerceIn(0, 1000) * (width - 1) / 1000f)
    fun pxY(grid: Int) = (grid.coerceIn(0, 1000) * (height - 1) / 1000f)

    fun at(x: Float, y: Float) = elements.filter { it.bounds.contains(x.toInt(), y.toInt()) }
        .minByOrNull { it.bounds.width().toLong() * it.bounds.height() }

    /** Finds a clickable/tab element matching a requested label (for compound open + target). */
    fun findByLabel(query: String): Element? {
        val q = Words.norm(query)
        if (q.isEmpty()) return null
        elements.firstOrNull { Words.norm(it.label) == q && it.role != "text" }?.let { return it }
        elements.firstOrNull { Words.norm(it.label) == q }?.let { return it }
        elements.firstOrNull { Words.norm(it.label).contains(q) && it.role != "text" }?.let { return it }
        return elements.firstOrNull { Words.norm(it.label).contains(q) }
    }

    fun describe(): String = buildString {
        for (e in elements) {
            append('#').append(e.id).append(' ').append(e.role)
            if (e.label.isNotEmpty()) append(' ').append(quote(e.label))
            if (e.value.isNotEmpty()) append(" = ").append(quote(e.value))
            append(" (").append(gridX(e.bounds.centerX())).append(',').append(gridY(e.bounds.centerY())).append(')')
            SplitState.paneTagForPoint(e.bounds.centerX(), e.bounds.centerY(), splitPanes)?.let {
                append(" [").append(it).append(']')
            }
            for (f in e.flags) append(" [").append(f).append(']')
            append('\n')
        }
        if (elements.isEmpty()) append("(no readable elements: use the screenshot and coordinates)\n")
    }

    companion object {
        fun quote(s: String) = "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

        /** Compact structured diff telling the model exactly what changed after an action. */
        fun diff(before: Observation, after: Observation): String {
            if (before.pkg != after.pkg) return "app -> ${after.app} (${after.elements.size} items)"
            val notes = ArrayList<String>()
            if (before.keyboard != after.keyboard) notes += if (after.keyboard) "keyboard opened" else "keyboard closed"
            val oldLabels = before.elements.mapTo(HashSet()) { "${it.role}:${it.label}:${it.value}:${it.flags}" }
            val added = after.elements.filter { "${it.role}:${it.label}:${it.value}:${it.flags}" !in oldLabels }
            val selected = added.firstOrNull { "selected" in it.flags && it.label.isNotEmpty() }
            if (selected != null) notes += "selected \"${selected.label.take(30)}\""
            val field = added.firstOrNull { it.editable && ("focused" in it.flags || it.value.isNotEmpty()) }
            if (field != null) notes += "field \"${field.label.ifEmpty { "input" }.take(24)}\"=${quote(field.value.take(30))}"
            val newTexts = added.filter { it.label.isNotEmpty() && it != selected && it != field }
                .map { it.label.take(28) }.distinct().take(3)
            if (newTexts.isNotEmpty()) notes += "new: ${newTexts.joinToString(", ")}"
            return if (notes.isEmpty()) {
                if (before.fingerprint == after.fingerprint) "no UI tree change" else "screen updated"
            } else notes.joinToString("; ")
        }
    }
}

class Screen(private val svc: AgentService) {
    private val sensitivePackages = setOf(
        "com.android.permissioncontroller",
        "com.google.android.permissioncontroller",
        "com.android.packageinstaller",
        "com.google.android.packageinstaller",
    )

    fun size(): Pair<Int, Int> {
        val b = svc.getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
        return b.width() to b.height()
    }

    fun activeWindowId(): Int = runCatching {
        svc.windows.firstOrNull { it.isActive && it.type == AccessibilityWindowInfo.TYPE_APPLICATION }?.id
            ?: svc.rootInActiveWindow?.windowId ?: -1
    }.getOrDefault(-1)

    /** Reads the semantic element table fast (~20-60 ms). */
    fun tree(): Observation {
        val (w, h) = size()
        val screen = Rect(0, 0, w, h)
        val out = ArrayList<Element>()
        var visited = 0
        var keyboard = false
        var pkg = ""
        var winId = -1
        var sensitive = false

        val windows = runCatching { svc.windows }.getOrDefault(emptyList())
        val winBoxes = windows.mapNotNull { win ->
            val r = Rect().also(win::getBoundsInScreen)
            if (r.isEmpty) return@mapNotNull null
            val kind = when (win.type) {
                AccessibilityWindowInfo.TYPE_APPLICATION -> WindowBox.Kind.APP
                AccessibilityWindowInfo.TYPE_SPLIT_SCREEN_DIVIDER -> WindowBox.Kind.DIVIDER
                else -> WindowBox.Kind.OTHER
            }
            val rPkg = win.root?.packageName?.toString().orEmpty()
            if (kind == WindowBox.Kind.APP && rPkg == svc.packageName) return@mapNotNull null
            WindowBox(kind, rPkg, if (rPkg.isNotEmpty()) appLabel(rPkg) else "", r.left, r.top, r.right, r.bottom)
        }
        val splitPanes = SplitState.panes(winBoxes, w, h)
        val splitPkgs = splitPanes.mapTo(HashSet()) { it.pkg }

        val roots = ArrayList<AccessibilityNodeInfo>()
        val activeWin = windows.firstOrNull { it.isActive && it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
        val activePkg = activeWin?.root?.packageName?.toString()
        if (activeWin != null) winId = activeWin.id

        for (win in windows.sortedByDescending { it.layer }) {
            when (win.type) {
                AccessibilityWindowInfo.TYPE_INPUT_METHOD -> { keyboard = true; continue }
                AccessibilityWindowInfo.TYPE_APPLICATION -> {}
                AccessibilityWindowInfo.TYPE_SYSTEM -> {
                    val r = Rect().also(win::getBoundsInScreen)
                    if (r.height() < h / 5) continue
                }
                else -> continue
            }
            val root = win.root ?: continue
            val rPkg = root.packageName?.toString().orEmpty()
            if (rPkg == svc.packageName) continue
            if (rPkg in sensitivePackages) sensitive = true
            if (win.type == AccessibilityWindowInfo.TYPE_APPLICATION && activePkg != null && rPkg != activePkg && rPkg !in splitPkgs) continue
            if (pkg.isEmpty() && win.type == AccessibilityWindowInfo.TYPE_APPLICATION) {
                pkg = rPkg
                if (winId < 0) winId = win.id
            }
            roots += root
        }
        if (roots.isEmpty()) {
            svc.rootInActiveWindow?.let {
                val rPkg = it.packageName?.toString().orEmpty()
                if (rPkg != svc.packageName) {
                    roots += it
                    pkg = rPkg
                    winId = it.windowId
                    if (rPkg in sensitivePackages) sensitive = true
                }
            }
        }

        val seen = HashSet<String>()
        fun add(node: AccessibilityNodeInfo, r: Rect, role: String, label: String, value: String, flags: List<String>) {
            if (label.isNotEmpty() && !seen.add(label + "@" + r.centerX() / 12 + "," + r.centerY() / 12)) return
            val vid = node.viewIdResourceName.orEmpty()
            out += Element(out.size + 1, node, r, role, label, value, vid, node.isEditable, node.isScrollable, node.isPassword, flags)
        }

        fun walk(node: AccessibilityNodeInfo, insideAction: Boolean, depth: Int) {
            if (++visited > 2500 || out.size >= MAX_ELEMENTS || depth > 60) return
            if (!node.isVisibleToUser) return
            val r = Rect().also(node::getBoundsInScreen)
            if (!r.intersect(screen) || r.width() < 2 || r.height() < 2) return
            val own = ownLabel(node)
            val actionable = node.isClickable || node.isLongClickable || node.isEditable || node.isCheckable || node.isScrollable
            if (actionable) {
                val label = when {
                    node.isEditable -> clean(node.hintText ?: node.contentDescription ?: idName(node))
                    own.isNotEmpty() -> own
                    else -> childText(node).ifEmpty { idName(node) }
                }
                val value = if (node.isEditable && !node.isPassword && !node.isShowingHintText && node.text != null && node.text?.toString() != node.hintText?.toString())
                    clean(node.text) else if (node.isPassword && !node.text.isNullOrEmpty()) "•••" else ""
                add(node, r, role(node), label, value, flags(node))
                for (i in 0 until node.childCount) node.getChild(i)?.let { walk(it, !node.isScrollable, depth + 1) }
            } else {
                if (own.isNotEmpty() && !insideAction) add(node, r, "text", own, "", flags(node))
                for (i in 0 until node.childCount) node.getChild(i)?.let { walk(it, insideAction, depth + 1) }
            }
        }
        for (root in roots) walk(root, false, 0)
        return Observation(pkg, appLabel(pkg), out, w, h, keyboard, svc.windowSerial, winId, sensitive, splitPanes = splitPanes)
    }

    /**
     * Captures a crisp 960px Q78 screenshot without PhoneDive's own overlays.
     * On API 34+, takeScreenshotOfWindow shoots ONLY the active app window (zero blink, zero MediaProjection prompt),
     * unless split-screen is active (in which case full-display capture shows both panes).
     * When [somFor] is provided, draws compact Set-of-Marks (#N) badges on the image sent to the VLM.
     */
    suspend fun captureClean(maxDim: Int = 960, quality: Int = 78, somFor: Observation? = null): String? {
        var bmp: Bitmap? = null
        val isSplit = somFor?.splitPanes?.size?.let { it >= 2 } == true
        if (Build.VERSION.SDK_INT >= 34 && !isSplit) {
            val win = runCatching { svc.windows }.getOrDefault(emptyList())
                .firstOrNull { it.isActive && it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            val r = Rect().also { win?.getBoundsInScreen(it) }
            val (w, h) = size()
            if (win != null && r.left <= 0 && r.top <= 0 && r.right >= w && r.bottom >= h) {
                bmp = withTimeoutOrNull(1500) { shotWindow(win.id) }
            }
        }
        if (bmp == null) {
            bmp = svc.overlay.hiddenWhile {
                withTimeoutOrNull(1500) { shot() } ?: run { delay(340); withTimeoutOrNull(1500) { shot() } }
            }
        }
        bmp ?: return null
        return withContext(Dispatchers.Default) { encode(bmp, maxDim, quality, somFor) }
    }

    @android.annotation.TargetApi(34)
    private suspend fun shotWindow(id: Int): Bitmap? = suspendCancellableCoroutine { cont ->
        svc.takeScreenshotOfWindow(id, svc.mainExecutor, object : AccessibilityService.TakeScreenshotCallback {
            override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                val buffer = result.hardwareBuffer
                val bitmap = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)?.copy(Bitmap.Config.ARGB_8888, false)
                buffer.close()
                if (cont.isActive) cont.resume(bitmap)
            }
            override fun onFailure(errorCode: Int) { if (cont.isActive) cont.resume(null) }
        })
    }

    private suspend fun shot(): Bitmap? = suspendCancellableCoroutine { cont ->
        svc.takeScreenshot(Display.DEFAULT_DISPLAY, svc.mainExecutor, object : AccessibilityService.TakeScreenshotCallback {
            override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                val buffer = result.hardwareBuffer
                val bitmap = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)?.copy(Bitmap.Config.ARGB_8888, false)
                buffer.close()
                if (cont.isActive) cont.resume(bitmap)
            }
            override fun onFailure(errorCode: Int) { if (cont.isActive) cont.resume(null) }
        })
    }

    private fun encode(bitmap: Bitmap, maxDim: Int, quality: Int, somFor: Observation?): String {
        val ratio = minOf(1f, maxDim.toFloat() / maxOf(bitmap.width, bitmap.height))
        val tw = (bitmap.width * ratio).roundToInt().coerceAtLeast(1)
        val th = (bitmap.height * ratio).roundToInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(bitmap, tw, th, true)
        val outBmp = if (somFor != null && somFor.elements.isNotEmpty()) {
            val mut = scaled.copy(Bitmap.Config.ARGB_8888, true)
            drawSetOfMarks(mut, somFor)
            if (scaled !== bitmap) scaled.recycle()
            mut
        } else scaled
        val bytes = ByteArrayOutputStream().also { outBmp.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()
        if (outBmp !== bitmap) outBmp.recycle()
        bitmap.recycle()
        return Base64.encodeToString(bytes, Base64.NO_WRAP)
    }

    /** Draws high-contrast Set-of-Marks (#N) badges directly onto the JPEG sent to the VLM (invisible to user). */
    private fun drawSetOfMarks(bmp: Bitmap, obs: Observation) {
        val canvas = Canvas(bmp)
        val sx = bmp.width.toFloat() / obs.width
        val sy = bmp.height.toFloat() / obs.height
        val box = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 1.6f; color = 0xCCFF3B30.toInt() }
        val bg = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL; color = 0xE6111827.toInt() }
        val txt = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE; textSize = 13f; isFakeBoldText = true }
        var drawn = 0
        for (e in obs.elements) {
            if (e.role == "text" || e.role == "list") continue
            if (++drawn > 55) break
            val l = e.bounds.left * sx; val t = e.bounds.top * sy; val r = e.bounds.right * sx; val b = e.bounds.bottom * sy
            canvas.drawRect(l, t, r, b, box)
            val tag = "#${e.id}"
            val tw = txt.measureText(tag)
            val tx = l.coerceIn(0f, bmp.width - tw - 6f)
            val ty = t.coerceIn(0f, bmp.height - 16f)
            canvas.drawRoundRect(RectF(tx, ty, tx + tw + 6f, ty + 16f), 4f, 4f, bg)
            canvas.drawText(tag, tx + 3f, ty + 12f, txt)
        }
    }

    private fun appLabel(pkg: String): String = runCatching {
        val pm = svc.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
    }.getOrDefault(pkg)

    private fun clean(text: CharSequence?): String =
        (text?.toString() ?: "").replace(Regex("\\s+"), " ").trim().take(80)

    private fun ownLabel(node: AccessibilityNodeInfo): String {
        val base = clean(node.text).ifEmpty { clean(node.contentDescription) }
        val state = clean(node.stateDescription)
        return if (state.isNotEmpty() && base.isNotEmpty() && !base.contains(state)) "$base, $state" else base.ifEmpty { state }
    }

    private fun childText(node: AccessibilityNodeInfo): String {
        val parts = ArrayList<String>()
        fun collect(n: AccessibilityNodeInfo, depth: Int) {
            if (parts.size >= 3 || depth > 6) return
            val own = ownLabel(n)
            if (own.isNotEmpty() && n != node) parts += own
            for (i in 0 until n.childCount) n.getChild(i)?.let { collect(it, depth + 1) }
        }
        collect(node, 0)
        return parts.joinToString(" · ").take(80)
    }

    private fun idName(node: AccessibilityNodeInfo) =
        node.viewIdResourceName?.substringAfterLast('/')?.replace('_', ' ')?.take(40) ?: ""

    private fun role(node: AccessibilityNodeInfo): String {
        val c = node.className?.toString()?.substringAfterLast('.') ?: ""
        return when {
            node.isEditable -> "field"
            c.contains("Switch") -> "switch"
            c.contains("CheckBox") -> "checkbox"
            c.contains("RadioButton") -> "radio"
            c.contains("Button") -> "button"
            c.contains("Image") -> "icon"
            node.isScrollable -> "list"
            c.contains("Tab") -> "tab"
            else -> "item"
        }
    }

    private fun flags(node: AccessibilityNodeInfo) = buildList {
        if (node.isCheckable) add(if (node.isChecked) "on" else "off")
        if (node.isSelected) add("selected")
        if (node.isFocused && node.isEditable) add("focused")
        if (node.isScrollable) add("scrolls")
        if (!node.isEnabled) add("disabled")
        if (node.isPassword) add("password")
    }

    companion object { const val MAX_ELEMENTS = 180 }
}
