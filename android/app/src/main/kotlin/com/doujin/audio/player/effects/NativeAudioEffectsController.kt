@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.effects

import com.doujin.audio.player.session.*

import androidx.media3.common.audio.AudioProcessor
import androidx.media3.exoplayer.ExoPlayer

internal class NativeAudioEffectsController(
    private val loadSpatialResponses: (() -> StereoSpatialResponses)? = null
) {
    private var volumeBalanceAudioProcessor: VolumeBalanceAudioProcessor? = null
    private var spatialResponses: StereoSpatialResponses? = null

    var channelSwapEnabled: Boolean = false
    var skipSilenceEnabled: Boolean = false
    var noiseReductionEnabled: Boolean = false
    var eqEnabled: Boolean = false
    var eqPresetId: String? = null
    var eqBandLevels: Map<Int, Float> = emptyMap()
    var volumeNormalizationEnabled: Boolean = false
    var panning: Float = 0f
    var frontBack: Float = 0f
        private set
    var pitch: Float = 1f
    var stereoWidth: Float = 1f
    var peakLimiterEnabled: Boolean = false
    var autoOrbitEnabled: Boolean = false
    var autoOrbitSpeed: Float = 1f

    fun audioProcessors(): Array<AudioProcessor> {
        // Media3 owns the processor's buffers and format on its playback thread.
        val processor = VolumeBalanceAudioProcessor()
        volumeBalanceAudioProcessor = processor
        syncProcessors()
        return arrayOf(processor)
    }

    fun applyChannelMap() {
        syncProcessors()
    }

    fun apply(effects: NativeAudioEffects) {
        if ((shouldProcessFrontBack(effects.frontBack) || effects.autoOrbitEnabled) &&
            spatialResponses == null
        ) {
            spatialResponses = loadSpatialResponses?.invoke()
        }
        channelSwapEnabled = effects.channelSwapEnabled
        skipSilenceEnabled = effects.skipSilenceEnabled
        noiseReductionEnabled = effects.noiseReductionEnabled
        eqEnabled = effects.eqEnabled
        eqPresetId = effects.eqPresetId
        eqBandLevels = effects.eqBandLevels
        volumeNormalizationEnabled = effects.volumeNormalizationEnabled
        panning = effects.panning
        frontBack = effects.frontBack
        pitch = effects.pitch.coerceIn(0.5f, 2.0f)
        stereoWidth = effects.stereoWidth.coerceIn(0f, 1f)
        peakLimiterEnabled = effects.peakLimiterEnabled
        autoOrbitEnabled = effects.autoOrbitEnabled
        autoOrbitSpeed = effects.autoOrbitSpeed.coerceIn(0.5f, 2.0f)
        syncProcessors()
    }

    fun release() {
        volumeBalanceAudioProcessor = null
        if (!shouldProcessFrontBack(frontBack) && !autoOrbitEnabled) {
            spatialResponses = null
        }
    }

    fun applyToPlayer(
        player: ExoPlayer,
        syncEqualizer: (Int) -> Unit,
        syncDynamicsProcessing: (Int) -> Unit
    ) {
        player.setSkipSilenceEnabled(skipSilenceEnabled)
        syncProcessors()
        syncEqualizer(player.audioSessionId)
        syncDynamicsProcessing(player.audioSessionId)
    }

    fun snapshot(): Map<String, Any?> {
        return mapOf(
            "skipSilenceEnabled" to skipSilenceEnabled,
            "noiseReductionEnabled" to noiseReductionEnabled,
            "eqEnabled" to eqEnabled,
            "eqPresetId" to eqPresetId,
            "eqBandLevels" to eqBandLevels.map { (frequencyHz, gainDb) ->
                mapOf("frequencyHz" to frequencyHz, "gainDb" to gainDb.toDouble())
            },
            "volumeNormalizationEnabled" to volumeNormalizationEnabled,
            "panning" to panning.toDouble(),
            "frontBack" to frontBack.toDouble(),
            "pitch" to pitch.toDouble(),
            "stereoWidth" to stereoWidth.toDouble(),
            "peakLimiterEnabled" to peakLimiterEnabled,
            "autoOrbitEnabled" to autoOrbitEnabled,
            "autoOrbitSpeed" to autoOrbitSpeed.toDouble()
        )
    }

    private fun syncProcessors() {
        volumeBalanceAudioProcessor?.controls = VolumeBalanceAudioProcessor.Controls(
            panning = panning,
            channelSwapEnabled = channelSwapEnabled,
            frontBack = frontBack,
            spatialResponses = spatialResponses,
            stereoWidth = stereoWidth,
            peakLimiterEnabled = peakLimiterEnabled,
            noiseReductionEnabled = noiseReductionEnabled,
            autoOrbitEnabled = autoOrbitEnabled,
            autoOrbitSpeed = autoOrbitSpeed
        )
    }
}
