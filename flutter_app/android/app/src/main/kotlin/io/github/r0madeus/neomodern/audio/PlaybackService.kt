package io.github.r0madeus.neomodern.audio

import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.session.CommandButton
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import io.github.r0madeus.neomodern.MainActivity

/**
 * Keeps playback alive in the background: Media3 promotes this service to a
 * foreground service with a media notification while the player is playing.
 */
class PlaybackService : MediaSessionService() {
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        session = MediaSession.Builder(this, RemotePlayer(PlayerHolder.get(this)))
            .setSessionActivity(buildSessionActivityPendingIntent())
            .setCallback(SessionCallback())
            .setMediaButtonPreferences(buildCustomButtons())
            .build()
        PlayerHolder.onNotificationStateChanged = {
            session?.setMediaButtonPreferences(buildCustomButtons())
        }
    }

    private fun buildCustomButtons(): List<CommandButton> {
        val shuffleOn = PlayerHolder.shuffleEnabled
        val favoriteOn = PlayerHolder.favoriteActive
        val shuffleButton = CommandButton.Builder(
            if (shuffleOn) CommandButton.ICON_SHUFFLE_ON else CommandButton.ICON_SHUFFLE_OFF
        )
            .setDisplayName(if (shuffleOn) "Shuffle on" else "Shuffle off")
            .setSessionCommand(CMD_TOGGLE_SHUFFLE)
            .build()
        val favoriteButton = CommandButton.Builder(
            if (favoriteOn) {
                CommandButton.ICON_CHECK_CIRCLE_FILLED
            } else {
                CommandButton.ICON_PLUS_CIRCLE_UNFILLED
            }
        )
            .setDisplayName(if (favoriteOn) "Saved to Favorites" else "Save to Favorites")
            .setSessionCommand(CMD_TOGGLE_FAVORITE)
            .build()
        return listOf(shuffleButton, favoriteButton)
    }

    private inner class SessionCallback : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val sessionCommands = MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS
                .buildUpon()
                .add(CMD_TOGGLE_SHUFFLE)
                .add(CMD_TOGGLE_FAVORITE)
                .build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                .setAvailableSessionCommands(sessionCommands)
                .build()
        }

        override fun onCustomCommand(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
            customCommand: SessionCommand,
            args: Bundle,
        ): ListenableFuture<SessionResult> {
            when (customCommand.customAction) {
                ACTION_TOGGLE_SHUFFLE -> {
                    PlayerHolder.updateNotificationState(
                        shuffle = !PlayerHolder.shuffleEnabled,
                        favorite = PlayerHolder.favoriteActive,
                    )
                    PlayerHolder.onNotificationAction?.invoke("toggleShuffle")
                    return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                }
                ACTION_TOGGLE_FAVORITE -> {
                    PlayerHolder.updateNotificationState(
                        shuffle = PlayerHolder.shuffleEnabled,
                        favorite = !PlayerHolder.favoriteActive,
                    )
                    PlayerHolder.onNotificationAction?.invoke("toggleFavorite")
                    return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                }
            }
            return super.onCustomCommand(session, controller, customCommand, args)
        }
    }

    private fun buildSessionActivityPendingIntent(): PendingIntent {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            action = ACTION_OPEN_NOW_PLAYING
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_NOW_PLAYING, true)
        }
        return PendingIntent.getActivity(
            this,
            SESSION_ACTIVITY_REQUEST_CODE,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = session?.player
        if (player == null || !player.playWhenReady || player.mediaItemCount == 0) {
            PlayerHolder.release()
            stopSelf()
        }
    }

    override fun onDestroy() {
        PlayerHolder.onNotificationStateChanged = null
        // The player itself belongs to PlayerHolder and is not released here.
        session?.release()
        session = null
        super.onDestroy()
    }

    companion object {
        const val ACTION_OPEN_NOW_PLAYING =
            "io.github.r0madeus.neomodern.ACTION_OPEN_NOW_PLAYING"
        const val EXTRA_OPEN_NOW_PLAYING = "open_now_playing"
        private const val ACTION_TOGGLE_SHUFFLE =
            "io.github.r0madeus.neomodern.ACTION_TOGGLE_SHUFFLE"
        private const val ACTION_TOGGLE_FAVORITE =
            "io.github.r0madeus.neomodern.ACTION_TOGGLE_FAVORITE"
        private val CMD_TOGGLE_SHUFFLE = SessionCommand(ACTION_TOGGLE_SHUFFLE, Bundle.EMPTY)
        private val CMD_TOGGLE_FAVORITE = SessionCommand(ACTION_TOGGLE_FAVORITE, Bundle.EMPTY)
        private const val SESSION_ACTIVITY_REQUEST_CODE = 4201
    }
}

/**
 * ExoPlayer only ever holds [current, next] (the queue lives in Rust), so
 * "next" / "previous" from the system UI are forwarded to Rust instead of
 * moving inside ExoPlayer's two-item playlist.
 */
private class RemotePlayer(player: Player) : ForwardingPlayer(player) {
    private val extra = listOf(
        COMMAND_SEEK_TO_NEXT,
        COMMAND_SEEK_TO_NEXT_MEDIA_ITEM,
        COMMAND_SEEK_TO_PREVIOUS,
        COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
    )

    override fun getAvailableCommands(): Player.Commands =
        super.getAvailableCommands().buildUpon().addAll(*extra.toIntArray()).build()

    override fun isCommandAvailable(command: Int): Boolean =
        command in extra || super.isCommandAvailable(command)

    override fun seekToNext() = remote("next")
    override fun seekToNextMediaItem() = remote("next")
    override fun seekToPrevious() = remote("previous")
    override fun seekToPreviousMediaItem() = remote("previous")

    private fun remote(action: String) {
        PlayerHolder.onRemoteCommand?.invoke(action)
    }
}
