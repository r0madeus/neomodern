package io.github.r0madeus.neomodern.audio

import android.content.ComponentName
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.google.common.util.concurrent.ListenableFuture
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.PI
import kotlin.math.sin

/**
 * Flutter platform bridge for Android Media3/ExoPlayer playback.
 *
 * ExoPlayer holds at most two items: the current track and the next one.
 * The queue stays in Rust (`neomodern-core`), and items are identified by
 * their path or stream URL (`MediaItem.mediaId`).
 */
class AudioBridge(private val context: Context) :
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private val appContext = context.applicationContext
    private val player by lazy { PlayerHolder.get(appContext) }
    private val handler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var controller: ListenableFuture<MediaController>? = null

    /** Path of the item that is playing (or loaded), as last reported to Rust. */
    private var currentPath: String? = null
    private var durationSentFor: String? = null

    /** Volume chosen by the user (already cubic), before ReplayGain. */
    private var userVolume = 1f
    /** ReplayGain factor per file path. */
    private val gains = HashMap<String, Float>()

    /** Equalizer and crossfade tail. */
    private val fx by lazy { SoundEffects(appContext, handler) }
    /** Crossfade fade-in factor for the main player (1 = full volume). */
    private var fadeFactor = 1f
    private var fadeToken = 0
    /** Fade-in length for the next `loadTrack`, armed by `beginCrossfade`. */
    private var pendingFadeIn: Double? = null
    /** Outgoing volume of the tail player waiting for the incoming track to reach STATE_READY. */
    private var pendingTailVolume: Float = 1f
    /** Active crossfade duration waiting for incoming track STATE_READY. */
    private var armedFadeIn: Double? = null

    /** Whether the Flutter UI is currently in the foreground. */
    private var inForeground = true

    private val positionTick = object : Runnable {
        override fun run() {
            if (player.isPlaying) {
                emitPosition(force = false)
                val duration = player.duration
                val remaining = if (duration != C.TIME_UNSET) duration - player.currentPosition else Long.MAX_VALUE
                // Tighten background polling near the end of a track so crossfade
                // never overshoots its trigger window while the screen is off.
                val interval = if (inForeground || remaining in 0..CROSSFADE_POLL_WINDOW_MS) {
                    POSITION_INTERVAL_MS
                } else {
                    BACKGROUND_POSITION_INTERVAL_MS
                }
                handler.postDelayed(this, interval)
            }
        }
    }

    private fun startArmedCrossfadeIfNeeded() {
        val seconds = armedFadeIn ?: return
        armedFadeIn = null
        val tailVol = pendingTailVolume
        val token = fadeToken
        fx.fadeTailOut(tailVol, seconds)
        fx.ramp(seconds, { token == fadeToken }, { k ->
            fadeFactor = sin(k.toDouble() * (PI / 2.0)).toFloat().coerceIn(0f, 1f)
            applyVolume()
        }) {
            fadeFactor = 1f
            applyVolume()
        }
    }

    private val listener = object : Player.Listener {
        override fun onMediaItemTransition(item: MediaItem?, reason: Int) {
            val path = item?.mediaId ?: return
            if (reason != Player.MEDIA_ITEM_TRANSITION_REASON_AUTO &&
                reason != Player.MEDIA_ITEM_TRANSITION_REASON_SEEK
            ) {
                return // `loadTrack` reports its own start
            }
            currentPath?.let { emitEnded(it, "eof") }
            currentPath = path
            durationSentFor = null
            applyVolume()
            emit(mapOf("type" to "started", "path" to path, "auto" to true))
            // Keep [current, next]: drop the finished item in front.
            handler.post {
                while (player.currentMediaItemIndex > 0) player.removeMediaItem(0)
            }
        }

        override fun onPlaybackStateChanged(state: Int) {
            when (state) {
                Player.STATE_READY -> {
                    emitDurationIfKnown()
                    if (player.playWhenReady) {
                        startArmedCrossfadeIfNeeded()
                    }
                }
                Player.STATE_ENDED -> {
                    currentPath?.let { emitEnded(it, "eof") }
                    currentPath = null
                    emit(mapOf("type" to "idle"))
                }
                else -> {}
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            emit(mapOf("type" to "paused", "paused" to !playWhenReady))
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            handler.removeCallbacks(positionTick)
            if (isPlaying) {
                handler.post(positionTick)
            } else {
                emitPosition(force = false)
            }
        }

        override fun onAudioSessionIdChanged(audioSessionId: Int) {
            fx.apply(audioSessionId)
        }

        override fun onPlayerError(error: PlaybackException) {
            val failed = currentPath
            emit(mapOf("type" to "error", "message" to "${error.errorCodeName}: ${error.message}"))
            failed?.let { emitEnded(it, "error") }
            currentPath = null
            if (player.hasNextMediaItem()) {
                player.seekToNextMediaItem()
                player.prepare()
            } else {
                emit(mapOf("type" to "idle"))
            }
        }
    }

    fun attach() {
        player.removeListener(listener)
        player.addListener(listener)
        PlayerHolder.onRemoteCommand = { action ->
            emit(mapOf("type" to "media", "action" to action))
        }
        PlayerHolder.onNotificationAction = { action ->
            emit(mapOf("type" to "notificationAction", "action" to action))
        }
        if (controller == null) {
            // Binding a controller creates PlaybackService; Media3 promotes it to
            // a foreground service with a media notification during playback.
            val token = SessionToken(appContext, ComponentName(appContext, PlaybackService::class.java))
            controller = MediaController.Builder(appContext, token).buildAsync()
        }
    }

    fun detach() {
        handler.removeCallbacks(positionTick)
        player.removeListener(listener)
        fx.release()
        if (PlayerHolder.onRemoteCommand != null) {
            PlayerHolder.onRemoteCommand = null
        }
        if (PlayerHolder.onNotificationAction != null) {
            PlayerHolder.onNotificationAction = null
        }
        eventSink = null
        controller?.let { MediaController.releaseFuture(it) }
        controller = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        attach()
        if (player.isPlaying) {
            handler.removeCallbacks(positionTick)
            handler.post(positionTick)
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "loadTrack" -> {
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("INVALID_ARGS", "path is required", null)
                    return
                }
                val gain = call.argument<Number>("gain")?.toDouble()
                currentPath?.let { emitEnded(it, "stopped") }
                currentPath = path
                gains.clear()
                gain?.let { gains[path] = it.toFloat() }
                durationSentFor = null
                fadeToken++
                armedFadeIn = null
                val fadeIn = pendingFadeIn
                pendingFadeIn = null
                if (fadeIn == null) {
                    fx.stopTail()
                    fadeFactor = 1f
                } else {
                    fadeFactor = 0f
                    armedFadeIn = fadeIn
                    val token = fadeToken
                    // Safety fallback so fade-in starts even if STATE_READY is delayed.
                    handler.postDelayed({
                        if (token == fadeToken) startArmedCrossfadeIfNeeded()
                    }, FADE_IN_READY_TIMEOUT_MS)
                }
                applyVolume()
                // `load` keeps a paused engine paused; Rust calls `play`.
                player.setMediaItem(item(path))
                player.prepare()
                emit(mapOf("type" to "started", "path" to path, "auto" to false))
                result.success(null)
            }

            "setNextTrack" -> {
                val path = call.argument<String>("path")
                val gain = call.argument<Number>("gain")?.toDouble()
                if (path != null) gain?.let { gains[path] = it.toFloat() }
                val keep = player.currentMediaItemIndex + 1
                if (player.mediaItemCount > keep) {
                    player.removeMediaItems(keep, player.mediaItemCount)
                }
                if (path != null && player.mediaItemCount > 0) {
                    player.addMediaItem(item(path))
                }
                result.success(null)
            }

            "play" -> {
                if (player.playbackState == Player.STATE_ENDED && player.mediaItemCount > 0) {
                    player.seekTo(0)
                }
                if (player.playbackState == Player.STATE_IDLE && player.mediaItemCount > 0) {
                    player.prepare()
                }
                val doMicroFade = !player.isPlaying && armedFadeIn == null && pendingFadeIn == null
                if (doMicroFade) {
                    val token = ++fadeToken
                    fadeFactor = 0f
                    applyVolume()
                    player.play()
                    fx.ramp(MICRO_FADE_SECS, { token == fadeToken }, { k ->
                        fadeFactor = k
                        applyVolume()
                    }) {
                        fadeFactor = 1f
                        applyVolume()
                    }
                } else {
                    player.play()
                    if (player.playbackState == Player.STATE_READY) {
                        startArmedCrossfadeIfNeeded()
                    }
                }
                result.success(null)
            }

            "pause" -> {
                val token = ++fadeToken
                armedFadeIn = null
                pendingFadeIn = null
                fx.stopTail()
                if (player.isPlaying) {
                    val startFactor = fadeFactor
                    fx.ramp(MICRO_FADE_SECS, { token == fadeToken }, { k ->
                        fadeFactor = startFactor * (1f - k)
                        applyVolume()
                    }) {
                        player.pause()
                        fadeFactor = 1f
                        applyVolume()
                    }
                } else {
                    fadeFactor = 1f
                    applyVolume()
                    player.pause()
                }
                result.success(null)
            }

            "stop" -> {
                fadeToken++
                armedFadeIn = null
                pendingFadeIn = null
                fadeFactor = 1f
                fx.stopTail()
                applyVolume()
                val was = currentPath
                currentPath = null
                player.stop()
                player.clearMediaItems()
                if (was != null) {
                    emitEnded(was, "stopped")
                    emit(mapOf("type" to "idle"))
                }
                result.success(null)
            }

            "seek" -> {
                val seconds = call.argument<Number>("seconds")?.toDouble() ?: 0.0
                val targetMs = (seconds * 1000.0).toLong().coerceAtLeast(0L)
                if (player.playbackState == Player.STATE_IDLE ||
                    player.playbackState == Player.STATE_ENDED
                ) {
                    player.prepare()
                }
                player.seekTo(targetMs)
                emitPosition(force = true)
                result.success(null)
            }

            "setVolume" -> {
                val percent = (call.argument<Number>("percent")?.toDouble() ?: 100.0).coerceIn(0.0, 100.0)
                // mpv maps its 0..100 volume cubically; match it so saved volume
                // feels consistent across desktop and Android.
                val linear = percent / 100.0
                userVolume = (linear * linear * linear).toFloat()
                applyVolume()
                result.success(null)
            }

            "setGain" -> {
                val path = call.argument<String>("path")
                val gain = call.argument<Number>("gain")?.toDouble()
                if (path != null && gain != null) {
                    gains[path] = gain.toFloat()
                    if (path == currentPath) applyVolume()
                }
                result.success(null)
            }

            "setGapless" -> {
                result.success(null)
            }

            "setEqualizer" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                val preampDb = call.argument<Number>("preampDb")?.toDouble() ?: 0.0
                val gainsDb = parseGainsDb(call.argument<Any>("gainsDb"))
                fx.setEqualizer(player.audioSessionId, enabled, preampDb, gainsDb)
                result.success(null)
            }

            "setPlaybackSpeed" -> {
                val speed = (call.argument<Number>("speed")?.toDouble() ?: 1.0)
                    .coerceIn(0.5, 2.0)
                    .toFloat()
                player.setPlaybackSpeed(speed)
                result.success(null)
            }

            "setForeground" -> {
                val next = call.argument<Boolean>("inForeground") ?: true
                if (inForeground != next) {
                    inForeground = next
                    if (player.isPlaying) {
                        handler.removeCallbacks(positionTick)
                        if (inForeground) {
                            handler.post(positionTick)
                        } else {
                            handler.postDelayed(positionTick, BACKGROUND_POSITION_INTERVAL_MS)
                        }
                    }
                }
                result.success(null)
            }

            "updateNotificationState" -> {
                val shuffle = call.argument<Boolean>("shuffle") ?: false
                val favorite = call.argument<Boolean>("isFavorite") ?: false
                PlayerHolder.updateNotificationState(shuffle = shuffle, favorite = favorite)
                result.success(null)
            }

            "beginCrossfade" -> {
                val seconds = call.argument<Number>("seconds")?.toDouble() ?: 0.0
                val path = currentPath
                if (path == null || seconds <= 0.0) {
                    result.success(false)
                    return
                }
                val startVol = player.volume
                pendingTailVolume = startVol
                pendingFadeIn = seconds
                fx.prepareAndStartTail(item(path), player.currentPosition, startVol) {
                    result.success(true)
                }
            }

            "updateMetadata" -> {
                val path = call.argument<String>("path")
                if (path.isNullOrBlank() || path != currentPath) {
                    result.success(null)
                    return
                }
                val title = call.argument<String>("title")
                val artist = call.argument<String>("artist")
                val album = call.argument<String>("album")
                val coverPath = call.argument<String>("coverPath")
                Thread {
                    val artwork = loadArtworkBytes(coverPath)
                    handler.post {
                        if (path != currentPath) return@post
                        val idx = player.currentMediaItemIndex
                        if (idx < 0 || idx >= player.mediaItemCount) return@post
                        val currentItem = player.getMediaItemAt(idx)
                        if (currentItem.mediaId != path) return@post
                        val metaBuilder = MediaMetadata.Builder()
                        if (!title.isNullOrBlank()) metaBuilder.setTitle(title)
                        if (!artist.isNullOrBlank()) metaBuilder.setArtist(artist)
                        if (!album.isNullOrBlank()) metaBuilder.setAlbumTitle(album)
                        if (artwork != null) {
                            metaBuilder.setArtworkData(
                                artwork,
                                MediaMetadata.PICTURE_TYPE_FRONT_COVER,
                            )
                        }
                        val updated = currentItem.buildUpon()
                            .setMediaMetadata(metaBuilder.build())
                            .build()
                        player.replaceMediaItem(idx, updated)
                    }
                }.start()
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun loadArtworkBytes(coverPath: String?): ByteArray? {
        if (coverPath.isNullOrBlank()) return null
        return try {
            val file = File(coverPath)
            if (file.isFile && file.length() in 1..(2 * 1024 * 1024)) {
                file.readBytes()
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun parseGainsDb(raw: Any?): DoubleArray {
        val out = DoubleArray(10)
        when (raw) {
            is DoubleArray -> raw.copyInto(out, endIndex = minOf(raw.size, 10))
            is List<*> -> {
                for (i in 0 until minOf(raw.size, 10)) {
                    out[i] = (raw[i] as? Number)?.toDouble() ?: 0.0
                }
            }
        }
        return out
    }

    private fun applyVolume() {
        val gain = currentPath?.let { gains[it] } ?: 1f
        player.volume = (userVolume * gain * fadeFactor).coerceIn(0f, 1f)
    }

    private fun item(path: String): MediaItem {
        val isUri = path.startsWith("http://", ignoreCase = true) ||
            path.startsWith("https://", ignoreCase = true) ||
            path.startsWith("content://", ignoreCase = true)
        val uri = if (isUri) Uri.parse(path) else Uri.fromFile(File(path))
        val fallbackTitle = if (isUri) null else File(path).nameWithoutExtension
        val builder = MediaItem.Builder().setMediaId(path).setUri(uri)
        if (!fallbackTitle.isNullOrBlank()) {
            builder.setMediaMetadata(
                MediaMetadata.Builder().setTitle(fallbackTitle).build(),
            )
        }
        return builder.build()
    }

    private fun emitDurationIfKnown() {
        val path = currentPath ?: return
        val duration = player.duration
        if (duration == C.TIME_UNSET || durationSentFor == path) return
        durationSentFor = path
        emit(
            mapOf(
                "type" to "position",
                "seconds" to player.currentPosition / 1000.0,
                "duration" to duration / 1000.0,
            ),
        )
    }

    private fun emitPosition(force: Boolean) {
        val path = currentPath ?: return
        val duration = player.duration
        val durationSeconds = if (duration != C.TIME_UNSET && durationSentFor != path) {
            durationSentFor = path
            duration / 1000.0
        } else {
            null
        }
        if (!force && !player.isPlaying && durationSeconds == null) return
        val payload = HashMap<String, Any?>(3)
        payload["type"] = "position"
        payload["seconds"] = player.currentPosition / 1000.0
        if (durationSeconds != null) {
            payload["duration"] = durationSeconds
        }
        emit(payload)
    }

    private fun emitEnded(path: String, reason: String) {
        emit(mapOf("type" to "ended", "path" to path, "reason" to reason))
    }

    private fun emit(event: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(event)
        } else {
            handler.post { eventSink?.success(event) }
        }
    }

    companion object {
        const val METHOD_CHANNEL = "io.github.r0madeus.neomodern/audio"
        const val EVENT_CHANNEL = "io.github.r0madeus.neomodern/audio_events"
        /** At most ~4 position updates per second while UI is visible. */
        private const val POSITION_INTERVAL_MS = 250L
        /** Coarser position updates while backgrounded to save battery. */
        private const val BACKGROUND_POSITION_INTERVAL_MS = 2000L
        /** Switch to 250ms polling in the last 15 s of a track even when backgrounded. */
        private const val CROSSFADE_POLL_WINDOW_MS = 15_000L
        /** Fallback timeout before starting fade-in if STATE_READY is delayed. */
        private const val FADE_IN_READY_TIMEOUT_MS = 300L
        /** Anti-click ramp duration on play/pause. */
        private const val MICRO_FADE_SECS = 0.045
    }
}
