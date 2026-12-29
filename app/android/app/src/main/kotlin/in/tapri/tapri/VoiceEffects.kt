package `in`.tapri.tapri

import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.audio.AudioProcessingAdapter
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.sin

/**
 * Voice filters, applied to the microphone after WebRTC captures it and
 * before it's sent. This mirrors lib/services/voice_fx.dart, which the app's
 * tests check. Nothing is recorded or stored.
 *
 * Not yet run on a phone: the build machine for this code had no Android SDK.
 */
object VoiceEffects : AudioProcessingAdapter.ExternalAudioFrameProcessing {
    @Volatile private var effect: String? = null
    private var rate = 48000
    private var ring = FloatArray(rate)
    private var write = 0
    private var read = 0.0
    private var phase = 0.0
    private var registered = false

    val effects = setOf("robot", "high", "low", "echo")

    /** Returns false when WebRTC isn't ready, so the app can say so. */
    @Synchronized
    fun set(name: String?): Boolean {
        if (name != null && name !in effects) return false
        if (!registered) {
            val controller = FlutterWebRTCPlugin.sharedSingleton?.audioProcessingController ?: return false
            controller.capturePostProcessing.addProcessor(this)
            registered = true
        }
        effect = name
        write = 0
        read = 0.0
        phase = 0.0
        ring.fill(0f)
        return true
    }

    override fun initialize(sampleRateHz: Int, numChannels: Int) {
        reset(sampleRateHz)
    }

    @Synchronized
    override fun reset(newRate: Int) {
        rate = newRate
        ring = FloatArray(newRate)
        write = 0
        read = 0.0
    }

    @Synchronized
    override fun process(numBands: Int, numFrames: Int, buffer: ByteBuffer) {
        val fx = effect ?: return
        val floats = buffer.order(ByteOrder.nativeOrder()).asFloatBuffer()
        val n = minOf(floats.remaining(), numFrames * numBands)
        val samples = FloatArray(n)
        floats.get(samples)
        apply(fx, samples)
        floats.rewind()
        floats.put(samples)
    }

    private fun tap(pos: Double): Float {
        val p = (pos + ring.size) % ring.size
        val i = floor(p).toInt()
        val f = (p - i).toFloat()
        return ring[i % ring.size] * (1 - f) + ring[(i + 1) % ring.size] * f
    }

    private fun apply(fx: String, s: FloatArray) {
        when (fx) {
            "robot" -> {
                val step = 2 * PI * 60 / rate
                for (i in s.indices) {
                    s[i] = (s[i] * sin(phase)).toFloat()
                    phase += step
                    if (phase > 2 * PI) phase -= 2 * PI
                }
            }
            "echo" -> {
                val delay = rate / 4
                for (i in s.indices) {
                    val past = ring[(write - delay + ring.size) % ring.size]
                    val out = (s[i] + 0.45f * past).coerceIn(-32768f, 32767f)
                    ring[write] = out
                    write = (write + 1) % ring.size
                    s[i] = out
                }
            }
            "high", "low" -> {
                val ratio = if (fx == "high") 1.5 else 0.75
                val window = rate * 0.04
                for (i in s.indices) {
                    ring[write] = s[i]
                    val d1 = (write - read + ring.size) % ring.size
                    val d2 = (d1 + window / 2) % window
                    val a = tap(write - d1 % window)
                    val b = tap(write - d2)
                    val fade = (1 - abs((d1 % window) / (window / 2) - 1)).toFloat()
                    s[i] = a * fade + b * (1 - fade)
                    read = (read + ratio) % ring.size
                    write = (write + 1) % ring.size
                    val lag = (write - read + ring.size) % ring.size
                    if (lag > window || lag < 1) read = (write - window / 2 + ring.size) % ring.size
                }
            }
        }
    }
}
