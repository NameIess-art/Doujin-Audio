@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.service

import com.doujin.audio.channel.*
import com.doujin.audio.player.common.*
import com.doujin.audio.player.recovery.NativePlaybackRecoveryController
import com.doujin.audio.player.session.*

internal class NativePlaybackCommandPreparation(
    private val service: NativePlaybackService,
    private val sessionManager: NativePlaybackSessionManager,
    private val queuePreparation: NativePlaybackQueuePreparation,
    private val playbackRecovery: NativePlaybackRecoveryController,
    private val restoreCoordinator: NativePlaybackRestoreCoordinator
) {
    private fun isCurrent() = NativePlaybackService.controller() === service

    private fun errorResult(message: String) = channelFailure(ChannelErrorCodes.PLAYER_ERROR, message)

    fun prepareSessionAsync(
        args: NativePrepareSessionArguments,
        complete: (Map<String, Any?>) -> Unit
    ) {
        if (!NativePlaybackStateStore.isCurrentPreparation(args.sessionId, args.preparationGeneration)) {
            complete(errorResult("Playback queue preparation was superseded."))
            return
        }
        playbackRecovery.resetHealth(args.sessionId, "prepare_session", cancelRecovery = true)
        queuePreparation.prepareSession(args, sessionManager, {
            isCurrent() && NativePlaybackStateStore.isCurrentPreparation(args.sessionId, args.preparationGeneration)
        }) { prepared ->
            NativePlaybackStateStore.finishPreparation(args.sessionId, args.preparationGeneration)
            complete(prepared.fold(service::prepareSession,
                { error ->
                    if (error === PlaybackPreparationCancelledException) {
                        channelFailure(
                            ChannelErrorCodes.AUDIO_DEVICE_DISCONNECTED,
                            "Playback was cancelled because the audio device disconnected."
                        )
                    } else errorResult(error.message ?: "Playback preparation failed.")
                }))
        }
    }

    fun playAsync(
        sessionId: String, transportCommandId: Long, exclusive: Boolean, initialFade: Float,
        complete: (Map<String, Any?>) -> Unit
    ) {
        restoreCoordinator.restoreMissingSessions(
            sessionIds = listOf(sessionId),
            existingSessionIds = sessionManager.sessionIds,
            onFailure = { error ->
                complete(if (error === PlaybackCancelledByAudioDeviceException) {
                    channelFailure(
                        ChannelErrorCodes.AUDIO_DEVICE_DISCONNECTED,
                        "Playback was cancelled because the audio device disconnected."
                    )
                } else errorResult(error.message ?: "Playback service is no longer available."))
            }
        ) { valid ->
            complete(if (valid && isCurrent()) service.play(sessionId, transportCommandId, exclusive, initialFade)
                else errorResult("Playback service is no longer available."))
        }
    }

    fun setRepeatOneAsync(
        args: NativeRepeatOneArguments,
        complete: (Map<String, Any?>) -> Unit
    ) {
        if (args.queue.isNotEmpty()) {
            playbackRecovery.resetHealth(args.sessionId, "replace_queue", cancelRecovery = true)
        }
        queuePreparation.prepareRepeatOne(args, sessionManager, ::isCurrent) { prepared ->
            complete(prepared.fold(service::setRepeatOne,
                { errorResult(it.message ?: "Playback queue preparation failed.") }))
        }
    }

    fun updateQueueAsync(
        args: NativeUpdateQueueArguments,
        complete: (Map<String, Any?>) -> Unit
    ) {
        sessionManager.get(args.sessionId)?.let { session ->
            if (args.queueRevision >= session.queueRevision) {
                playbackRecovery.resetHealth(args.sessionId, "update_queue", cancelRecovery = true)
            }
        }
        queuePreparation.prepareUpdate(args, sessionManager, ::isCurrent) { prepared ->
            complete(prepared.fold({ service.updateQueue(args, it) },
                { errorResult(it.message ?: "Playback queue preparation failed.") }))
        }
    }

    fun restoreSessionsForTimer(sessionIds: List<String>, complete: (Result<Boolean>) -> Unit) {
        restoreCoordinator.restoreMissingSessions(sessionIds, sessionManager.sessionIds,
            onFailure = { complete(Result.failure(it)) }) { valid ->
            complete(Result.success(valid && isCurrent()))
        }
    }
}
