package app.phonedive

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import kotlin.math.sqrt

/**
 * 100% On-Device, Offline "Hey Jarvis" Wake-Word Engine powered by official openWakeWord ONNX models
 * + Microsoft ONNX Runtime 1.32.0 (~3.5 MB bundled assets, <1% CPU, zero cloud audio until triggered).
 *
 * Signal pipeline (exact match to dscripka/openWakeWord):
 *   16kHz PCM16 (80ms = 1280 samples, int16 values cast directly to float32)
 *     -> melspectrogram.onnx on [1, 1760] (1280 new + 480 overlap) -> transform (x / 10 + 2) -> 8x32 frames
 *     -> embedding_model.onnx on [1, 76, 32, 1] -> 96-dim speech embedding
 *     -> hey_jarvis_v0.1.onnx on [1, 16, 96] -> probability [0..1]
 */
class WakeWord(private val context: Context, private val onWake: () -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private var env: OrtEnvironment? = null
    private var melSession: OrtSession? = null
    private var embSession: OrtSession? = null
    private var kwSession: OrtSession? = null
    private var melInputName = ""
    private var embInputName = ""
    private var kwInputName = ""
    private var kwFrames = 16

    @Volatile private var running = false
    @Volatile private var released = false
    private var worker: Thread? = null
    private var lastTriggerAt = 0L

    val active get() = running

    @Synchronized
    private fun ensureModelsLoaded(): Boolean {
        if (kwSession != null) return true
        return runCatching {
            val t0 = SystemClock.uptimeMillis()
            val e = OrtEnvironment.getEnvironment()
            env = e
            val opts = OrtSession.SessionOptions().apply {
                setIntraOpNumThreads(2)
                setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            }
            fun load(asset: String): OrtSession {
                val bytes = context.assets.open("wakeword/$asset").use { it.readBytes() }
                return e.createSession(bytes, opts)
            }
            melSession = load("melspectrogram.onnx")
            embSession = load("embedding_model.onnx")
            kwSession = load("hey_jarvis_v0.1.onnx")
            melInputName = melSession!!.inputNames.first()
            embInputName = embSession!!.inputNames.first()
            kwInputName = kwSession!!.inputNames.first()
            val shape = (kwSession!!.inputInfo[kwInputName]?.info as? TensorInfo)?.shape
            if (shape != null && shape.size >= 2 && shape[1] > 0) kwFrames = shape[1].toInt()
            L.i(TAG, "Hey Jarvis ONNX loaded in ${SystemClock.uptimeMillis() - t0} ms (kwFrames=$kwFrames)")
            true
        }.getOrElse {
            L.w(TAG, "WakeWord model load failed: ${it.message}")
            false
        }
    }

    @Synchronized
    fun start() {
        if (running || released) return
        running = true
        worker = Thread({ loop() }, "PhoneDive-WakeWord").apply {
            priority = Thread.NORM_PRIORITY
            start()
        }
    }

    @Synchronized
    fun stop() {
        if (!running) return
        running = false
        val t = worker
        worker = null
        if (t != null && t !== Thread.currentThread()) {
            runCatching { t.join(450) }
        }
    }

    @Synchronized
    fun release() {
        released = true
        stop()
        runCatching { kwSession?.close() }; kwSession = null
        runCatching { embSession?.close() }; embSession = null
        runCatching { melSession?.close() }; melSession = null
    }

    fun chime() {
        runCatching {
            val tg = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 65)
            tg.startTone(ToneGenerator.TONE_PROP_BEEP, 95)
            main.postDelayed({ runCatching { tg.release() } }, 240)
        }
    }

    /** Tests a 16kHz mono s16le PCM file through the exact streaming pipeline (both int16 and normalized scale). */
    fun testPcmFile(path: String): String {
        if (!ensureModelsLoaded()) return "model load failed"
        val file = File(path)
        if (!file.exists()) return "file missing: $path"
        val bytes = file.readBytes()
        val shorts = ShortArray(bytes.size / 2)
        ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(shorts)

        fun runScale(div: Float): Pair<Float, Int> {
            val step = 1280; val overlap = 480
            val rawWin = FloatArray(step + overlap)
            val melBuf = ArrayDeque<FloatArray>(96).apply { repeat(76) { addLast(FloatArray(32) { 1.0f }) } }
            val featBuf = ArrayDeque<FloatArray>(kwFrames + 8)
            var peak = 0f; var peakIdx = -1; var chunk = 0
            var pos = 0
            while (pos + step <= shorts.size) {
                System.arraycopy(rawWin, step, rawWin, 0, overlap)
                for (i in 0 until step) rawWin[overlap + i] = shorts[pos + i].toFloat() / div
                pos += step; chunk++
                val mels = runMel(rawWin) ?: continue
                for (row in mels) { melBuf.addLast(row); if (melBuf.size > 76) melBuf.removeFirst() }
                val emb = runEmbedding(melBuf) ?: continue
                featBuf.addLast(emb); if (featBuf.size > kwFrames) featBuf.removeFirst()
                if (featBuf.size < kwFrames) continue
                val sc = runClassifier(featBuf) ?: continue
                if (sc > peak) { peak = sc; peakIdx = chunk }
            }
            return peak to peakIdx
        }
        val (pInt16, idx1) = runScale(1f)
        val (pNorm, idx2) = runScale(32768f)
        return "samples=${shorts.size} int16_peak=${"%.4f".format(pInt16)}@chunk$idx1 norm_peak=${"%.4f".format(pNorm)}@chunk$idx2"
    }

    @SuppressLint("MissingPermission")
    private fun loop() {
        if (!ensureModelsLoaded()) { running = false; return }
        val rate = 16000
        val step = 1280 // 80ms
        val overlap = 480 // 3 * 160
        val minBuf = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        var rec: AudioRecord? = null
        // Retry briefly in case SpeechRecognizer is still releasing the mic HAL right after a task/cancel.
        for (attempt in 0 until 4) {
            if (!running || released) return
            val candidate = runCatching {
                AudioRecord(
                    MediaRecorder.AudioSource.MIC,
                    rate,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    maxOf(minBuf * 2, step * 8)
                )
            }.getOrNull()
            if (candidate != null && candidate.state == AudioRecord.STATE_INITIALIZED) {
                rec = candidate
                break
            }
            runCatching { candidate?.release() }
            runCatching { Thread.sleep(220) }
        }
        if (rec == null) {
            L.w(TAG, "WakeWord AudioRecord init failed after retries")
            running = false
            return
        }

        val pcm = ShortArray(step)
        val rawWindow = FloatArray(step + overlap)
        // Pre-seed mel buffer with 1.0f exactly like dscripka/openWakeWord!
        val melBuf = ArrayDeque<FloatArray>(96).apply { repeat(76) { addLast(FloatArray(32) { 1.0f }) } }
        val featBuf = ArrayDeque<FloatArray>(kwFrames + 8)
        var framesSeen = 0
        var activeHangover = 0 // Keeps classifier running 2.5s AFTER speech stops (critical: wake peak arrives post-word!).
        var lastLogAt = 0L
        var logPeakScore = 0f
        var logPeakRms = 0.0
        var triggered = false

        rec.startRecording()
        L.i(TAG, "WakeWord armed ('Hey Jarvis', src=MIC, threshold=$THRESHOLD)")
        try {
            while (running && !released) {
                var read = 0
                while (read < step && running && !released) {
                    val n = rec.read(pcm, read, step - read)
                    if (n <= 0) break
                    read += n
                }
                if (!running || released || read < step) break

                System.arraycopy(rawWindow, step, rawWindow, 0, overlap)
                var sumSq = 0.0
                for (i in 0 until step) {
                    val v = pcm[i].toFloat()
                    rawWindow[overlap + i] = v
                    sumSq += v * v
                }
                val rms = sqrt(sumSq / step)
                if (rms > logPeakRms) logPeakRms = rms
                if (rms >= 90.0) activeHangover = 32 // 32 * 80ms = ~2.5s hangover after voice activity!
                else if (activeHangover > 0) activeHangover--

                val mels = runMel(rawWindow) ?: continue
                for (row in mels) {
                    melBuf.addLast(row)
                    if (melBuf.size > 76) melBuf.removeFirst()
                }
                val emb = runEmbedding(melBuf) ?: continue
                featBuf.addLast(emb)
                if (featBuf.size > kwFrames) featBuf.removeFirst()
                framesSeen++

                if (featBuf.size < kwFrames || framesSeen < 16 || activeHangover <= 0) continue

                val score = runClassifier(featBuf) ?: continue
                if (score > logPeakScore) logPeakScore = score

                val now = SystemClock.uptimeMillis()
                if (now - lastLogAt > 2500 && logPeakRms > 150.0) {
                    L.d(TAG, "WakeWord peak score=${"%.3f".format(logPeakScore)} rms=${logPeakRms.toInt()}")
                    lastLogAt = now; logPeakScore = 0f; logPeakRms = 0.0
                }

                if (score >= THRESHOLD && now - lastTriggerAt > COOLDOWN_MS) {
                    lastTriggerAt = now
                    L.i(TAG, "WakeWord TRIGGERED! ('Hey Jarvis' score=${"%.3f".format(score)}, rms=${rms.toInt()})")
                    triggered = true
                    running = false
                    break
                }
            }
        } catch (e: Exception) {
            L.w(TAG, "WakeWord loop error: ${e.message}")
        } finally {
            runCatching { rec.stop(); rec.release() }
            L.i(TAG, "WakeWord mic released (triggered=$triggered)")
        }
        if (triggered && !released) {
            chime()
            main.post { onWake() }
        }
    }

    private fun runMel(window1760: FloatArray): List<FloatArray>? {
        val e = env ?: return null
        val s = melSession ?: return null
        return runCatching {
            OnnxTensor.createTensor(e, FloatBuffer.wrap(window1760), longArrayOf(1L, window1760.size.toLong())).use { input ->
                s.run(mapOf(melInputName to input)).use { res ->
                    val flat = flattenFloats(res[0].value)
                    val frames = flat.size / 32
                    if (frames <= 0) return null
                    val keep = minOf(8, frames)
                    val start = frames - keep
                    List(keep) { f ->
                        val base = (start + f) * 32
                        FloatArray(32) { b -> flat[base + b] / 10f + 2f }
                    }
                }
            }
        }.getOrNull()
    }

    private fun runEmbedding(mel76: ArrayDeque<FloatArray>): FloatArray? {
        val e = env ?: return null
        val s = embSession ?: return null
        val flat = FloatArray(76 * 32)
        var p = 0
        for (row in mel76) {
            System.arraycopy(row, 0, flat, p, 32)
            p += 32
        }
        return runCatching {
            OnnxTensor.createTensor(e, FloatBuffer.wrap(flat), longArrayOf(1L, 76L, 32L, 1L)).use { input ->
                s.run(mapOf(embInputName to input)).use { res ->
                    val out = flattenFloats(res[0].value)
                    if (out.size >= 96) out.copyOfRange(out.size - 96, out.size) else null
                }
            }
        }.getOrNull()
    }

    private fun runClassifier(feats: ArrayDeque<FloatArray>): Float? {
        val e = env ?: return null
        val s = kwSession ?: return null
        val flat = FloatArray(kwFrames * 96)
        var p = 0
        for (f in feats) {
            System.arraycopy(f, 0, flat, p, 96)
            p += 96
        }
        return runCatching {
            OnnxTensor.createTensor(e, FloatBuffer.wrap(flat), longArrayOf(1L, kwFrames.toLong(), 96L)).use { input ->
                s.run(mapOf(kwInputName to input)).use { res ->
                    flattenFloats(res[0].value).firstOrNull()
                }
            }
        }.getOrNull()
    }

    private fun flattenFloats(value: Any?): FloatArray {
        val out = ArrayList<Float>(256)
        fun walk(v: Any?) {
            when (v) {
                is FloatArray -> for (x in v) out += x
                is Array<*> -> for (x in v) walk(x)
            }
        }
        walk(value)
        return out.toFloatArray()
    }

    companion object {
        private const val TAG = "PhoneDive"
        private const val THRESHOLD = 0.35f
        private const val COOLDOWN_MS = 2200L
    }
}
