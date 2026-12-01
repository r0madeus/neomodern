package io.github.r0madeus.neomodern.audio

import android.content.Context
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory

/**
 * The single ExoPlayer instance, shared by [AudioBridge] (which drives it on
 * behalf of Rust) and [PlaybackService] (which exposes it to the system as a
 * media session for the notification, lock screen and headset buttons).
 * Only touched on the main thread.
 */
object PlayerHolder {
    private var player: ExoPlayer? = null

    /** Called for "next" / "previous" from the notification or a headset. */
    var onRemoteCommand: ((String) -> Unit)? = null

    /** Called for custom notification buttons ("toggleShuffle", "toggleFavorite"). */
    var onNotificationAction: ((String) -> Unit)? = null

    /** Registered by [PlaybackService] to refresh Media3 custom button icons. */
    var onNotificationStateChanged: (() -> Unit)? = null

    var shuffleEnabled: Boolean = false
        private set

    var favoriteActive: Boolean = false
        private set

    fun updateNotificationState(shuffle: Boolean, favorite: Boolean) {
        if (shuffleEnabled == shuffle && favoriteActive == favorite) return
        shuffleEnabled = shuffle
        favoriteActive = favorite
        onNotificationStateChanged?.invoke()
    }

    fun get(context: Context): ExoPlayer {
        player?.let { return it }
        val appContext = context.applicationContext
        val attributes = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                /* minBufferMs = */ 15_000,
                /* maxBufferMs = */ 120_000,
                /* bufferForPlaybackMs = */ 1_500,
                /* bufferForPlaybackAfterRebufferMs = */ 2_500,
            )
            // Retain 2 minutes of already-played audio in RAM so seeking
            // backward/forward on HTTP streams is instant and never goes silent.
            .setBackBuffer(
                /* backBufferDurationMs = */ 120_000,
                /* retainBackBufferFromKeyframe = */ true,
            )
            .build()
        val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) " +
                    "AppleWebKit/605.1.15 (KHTML, like Gecko) " +
                    "Version/26.0 Safari/605.1.15",
            )
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(15_000)
        val mediaSourceFactory = DefaultMediaSourceFactory(
            DefaultDataSource.Factory(appContext, httpFactory),
        )
        val created = ExoPlayer.Builder(appContext)
            .setMediaSourceFactory(mediaSourceFactory)
            .setLoadControl(loadControl)
            .setAudioAttributes(attributes, /* handleAudioFocus = */ true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .build()
        player = created
        // Keep hardware DSP offload disabled by default: on many Android OEMs
        // switching apps or brief system sounds flush the offload DSP buffer
        // and cause audible crackles/stutters.
        setAudioOffloadEnabled(false)
        return created
    }

    /**
     * Enables hardware DSP audio offload when EQ is off so the CPU can enter
     * deep sleep during screen-off playback, while keeping gapless intact.
     */
    fun setAudioOffloadEnabled(enabled: Boolean) {
        val p = player ?: return
        val offloadPrefs = TrackSelectionParameters.AudioOffloadPreferences.Builder()
            .setAudioOffloadMode(
                if (enabled) {
                    TrackSelectionParameters.AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED
                } else {
                    TrackSelectionParameters.AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED
                }
            )
            .setIsGaplessSupportRequired(true)
            .build()
        p.trackSelectionParameters = p.trackSelectionParameters
            .buildUpon()
            .setAudioOffloadPreferences(offloadPrefs)
            .build()
    }

    /** Releases the shared ExoPlayer instance when completely idle. */
    fun release() {
        player?.release()
        player = null
    }
}
