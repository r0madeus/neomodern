package io.github.r0madeus.neomodern.audio

import android.content.Context
import android.media.audiofx.Equalizer
import android.os.Handler
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln

/**
 * Equalizer and crossfade tail for the shared ExoPlayer (decision K16).
 * Main thread only, like the player.
 *
 * The equalizer settings are NeoModern's ten octave bands (same as mpv on
 * desktop); the system equalizer has its own bands (often five), so each
 * of its bands gets our curve at its center frequency.
 */
class SoundEffects(private val context: Context, private val handler: Handler) {
    private var equalizer: Equalizer? = null
    private var equalizerSession = C.AUDIO_SESSION_ID_UNSET
    private var enabled = false
    private var preampDb = 0.0
    private var gainsDb = DoubleArray(10)

    fun setEqualizer(sessionId: Int, enabled: Boolean, preampDb: Double, gainsDb: DoubleArray) {
        this.enabled = enabled
        this.preampDb = preampDb
        this.gainsDb = if (gainsDb.size == 10) gainsDb else DoubleArray(10)
        apply(sessionId)
    }

    /** (Re)applies the settings; also called when the audio session changes. */
    fun apply(sessionId: Int) {
        if (sessionId == C.AUDIO_SESSION_ID_UNSET) return
        try {
            if (!enabled) {
                equalizer?.enabled = false
                return
            }
            if (equalizer == null || equalizerSession != sessionId) {
                equalizer?.release()
                equalizer = Equalizer(0, sessionId)
                equalizerSession = sessionId
            }
            val eq = equalizer ?: return
            val range = eq.bandLevelRange
            for (band in 0 until eq.numberOfBands) {
                val hz = eq.getCenterFreq(band.toShort()) / 1000.0
                val millibels = ((curve(hz) + preampDb) * 100).toInt()
                    .coerceIn(range[0].toInt(), range[1].toInt())
                eq.setBandLevel(band.toShort(), millibels.toShort())
            }
            eq.enabled = true
        } catch (e: Exception) {
            Log.w(TAG, "equalizer unavailable: ${e.message}")
            equalizer = null
        }
    }

    /** Our ten-band curve at `hz`, interpolated on a log-frequency scale. */
    private fun curve(hz: Double): Double {
        if (hz <= BANDS[0]) return gainsDb[0]
        for (i in 0 until BANDS.size - 1) {
            if (hz < BANDS[i + 1]) {
                val k = ln(hz / BANDS[i]) / ln(BANDS[i + 1] / BANDS[i])
                return gainsDb[i] + (gainsDb[i + 1] - gainsDb[i]) * k
            }
        }
        return gainsDb[BANDS.size - 1]
    }

    private var tail: ExoPlayer? = null
    private var tailToken = 0
    private var tailReadyListener: Player.Listener? = null

    private fun ensureTail(): ExoPlayer {
        tail?.let { return it }
        val attributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                /* minBufferMs = */ 5_000,
                /* maxBufferMs = */ 15_000,
                /* bufferForPlaybackMs = */ 250,
                /* bufferForPlaybackAfterRebufferMs = */ 500,
            )
            .build()
        val created = ExoPlayer.Builder(context.applicationContext)
            .setLoadControl(loadControl)
            // Never request audio focus on the tail player so it never ducks
            // or pauses the main MediaSession player.
            .setAudioAttributes(attributes, /* handleAudioFocus = */ false)
            .build()
        tail = created
        return created
    }

    /**
     * Prepares and starts the outgoing track on the warm tail player, invoking
     * `onReady` once the tail actually reaches `STATE_READY` (or after a short
     * safety timeout) so the main player does not cut out prematurely.
     */
    fun prepareAndStartTail(
        item: MediaItem,
        positionMs: Long,
        volume: Float,
        onReady: () -> Unit,
    ) {
        stopTail()
        val player = ensureTail()
        val token = ++tailToken
        var delivered = false
        fun finishReady() {
            if (delivered || token != tailToken) return
            delivered = true
            tailReadyListener?.let { player.removeListener(it) }
            tailReadyListener = null
            onReady()
        }

        val listener = object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY || state == Player.STATE_ENDED) {
                    finishReady()
                }
            }
        }
        tailReadyListener = listener
        player.addListener(listener)

        player.setMediaItem(item)
        player.seekTo((positionMs + HANDOFF_LEAD_MS).coerceAtLeast(0L))
        player.volume = volume.coerceIn(0f, 1f)
        player.prepare()
        player.play()
        handler.postDelayed({ finishReady() }, TAIL_READY_TIMEOUT_MS)
    }

    /**
     * Fades the active tail player out using an equal-power cosine curve
     * (`cos(k * pi/2)`) at ~60 Hz, then stops and clears it while keeping the
     * ExoPlayer instance warm for future crossfades.
     */
    fun fadeTailOut(startVolume: Float, seconds: Double) {
        val player = tail ?: return
        val token = tailToken
        val base = startVolume.coerceIn(0f, 1f)
        ramp(seconds, { token == tailToken }, { k ->
            val gain = cos(k.toDouble() * (PI / 2.0)).toFloat().coerceIn(0f, 1f)
            player.volume = (base * gain).coerceIn(0f, 1f)
        }) {
            stopTail()
        }
    }

    fun stopTail() {
        tailToken++
        val p = tail ?: return
        tailReadyListener?.let { p.removeListener(it) }
        tailReadyListener = null
        p.stop()
        p.clearMediaItems()
    }

    fun release() {
        stopTail()
        tail?.release()
        tail = null
        equalizer?.release()
        equalizer = null
        equalizerSession = C.AUDIO_SESSION_ID_UNSET
    }

    /**
     * Calls `step` with 0..1 over `seconds` (every 16 ms / ~60 Hz) while
     * `alive`, then `done`.
     */
    fun ramp(seconds: Double, alive: () -> Boolean, step: (Float) -> Unit, done: () -> Unit) {
        val start = SystemClock.uptimeMillis()
        val total = (seconds * 1000).toLong().coerceAtLeast(100)
        handler.post(object : Runnable {
            override fun run() {
                if (!alive()) return
                val k = ((SystemClock.uptimeMillis() - start).toFloat() / total).coerceIn(0f, 1f)
                step(k)
                if (k >= 1f) done() else handler.postDelayed(this, RAMP_STEP_MS)
            }
        })
    }

    companion object {
        private const val TAG = "NeoModernFx"
        private const val RAMP_STEP_MS = 16L
        private const val HANDOFF_LEAD_MS = 45L
        private const val TAIL_READY_TIMEOUT_MS = 300L
        private val BANDS = doubleArrayOf(31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0)
    }
}
