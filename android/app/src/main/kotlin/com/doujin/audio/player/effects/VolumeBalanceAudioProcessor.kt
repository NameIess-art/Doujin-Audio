@file:androidx.annotation.OptIn(markerClass = [androidx.media3.common.util.UnstableApi::class])

package com.doujin.audio.player.effects

import androidx.media3.common.C
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import java.nio.ByteBuffer
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.tanh

internal fun shouldProcessVolumeBalance(panning: Float): Boolean = abs(panning) >= 0.001f

internal fun shouldProcessFrontBack(frontBack: Float): Boolean = abs(frontBack) >= 0.001f

internal fun shouldProcessStereoWidth(stereoWidth: Float): Boolean = stereoWidth < 0.999f

internal class VolumeBalanceAudioProcessor : BaseAudioProcessor() {
    data class Controls(
        val panning: Float = 0f,
        val channelSwapEnabled: Boolean = false,
        val frontBack: Float = 0f,
        val spatialResponses: StereoSpatialResponses? = null,
        val stereoWidth: Float = 1f,
        val peakLimiterEnabled: Boolean = false,
        val noiseReductionEnabled: Boolean = false,
        val autoOrbitEnabled: Boolean = false,
        val autoOrbitSpeed: Float = 1f
    )

    @Volatile
    var controls = Controls()
    private var spatialRenderer: StereoSpatialRenderer? = null
    private var shortScratch = ShortArray(0)
    private var floatScratch = FloatArray(0)

    // PCM DSP state (audio thread only)
    private var hpPrevInL = 0f
    private var hpPrevOutL = 0f
    private var hpPrevInR = 0f
    private var hpPrevOutR = 0f
    private var nrEnvelope = 0f
    private var nrGain = 1f
    private var limiterEnv = 0f
    private var orbitPhase = 0.0

    override fun onConfigure(inputAudioFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        // Media3 selects processors when it configures the PCM pipeline.
        // Accept mono and stereo so noise reduction and peak limiting work on mono sources too.
        if (inputAudioFormat.encoding != C.ENCODING_PCM_16BIT &&
            inputAudioFormat.encoding != C.ENCODING_PCM_FLOAT
        ) {
            return AudioProcessor.AudioFormat.NOT_SET
        }
        if (inputAudioFormat.channelCount != 1 && inputAudioFormat.channelCount != 2) {
            return AudioProcessor.AudioFormat.NOT_SET
        }
        return inputAudioFormat
    }

    override fun onFlush(streamMetadata: AudioProcessor.StreamMetadata) {
        spatialRenderer?.clear()
        resetDspState()
    }

    override fun onReset() {
        spatialRenderer = null
        shortScratch = ShortArray(0)
        floatScratch = FloatArray(0)
        resetDspState()
        orbitPhase = 0.0
    }

    private fun resetDspState() {
        hpPrevInL = 0f
        hpPrevOutL = 0f
        hpPrevInR = 0f
        hpPrevOutR = 0f
        nrEnvelope = 0f
        nrGain = 1f
        limiterEnv = 0f
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        // Media3 drains the pipeline with EMPTY_BUFFER, which is also our initial output buffer.
        if (!inputBuffer.hasRemaining()) return

        val state = controls
        val outputBuffer = replaceOutputBuffer(inputBuffer.remaining())
        outputBuffer.order(inputBuffer.order())

        val channelCount = inputAudioFormat.channelCount
        val sampleRate = inputAudioFormat.sampleRate.coerceAtLeast(8000)
        val frameCount = inputBuffer.remaining() / inputAudioFormat.bytesPerFrame
        val isPcm16 = inputAudioFormat.encoding == C.ENCODING_PCM_16BIT

        if (channelCount == 1) {
            if (!state.noiseReductionEnabled && !state.peakLimiterEnabled) {
                outputBuffer.put(inputBuffer)
                outputBuffer.flip()
                return
            }
            processMono(
                inputBuffer = inputBuffer,
                outputBuffer = outputBuffer,
                frameCount = frameCount,
                sampleRate = sampleRate,
                isPcm16 = isPcm16,
                noiseReductionEnabled = state.noiseReductionEnabled,
                peakLimiterEnabled = state.peakLimiterEnabled
            )
            inputBuffer.position(inputBuffer.limit())
            outputBuffer.flip()
            return
        }

        var effectivePan = state.panning.coerceIn(-1f, 1f)
        var effectiveFrontBack = state.frontBack.coerceIn(-1f, 1f)
        if (state.autoOrbitEnabled) {
            val speed = state.autoOrbitSpeed.coerceIn(0.5f, 2f)
            val hz = speed / 16.0
            val phaseStep = 2.0 * PI * hz * frameCount / sampleRate.toDouble()
            orbitPhase = (orbitPhase + phaseStep) % (2.0 * PI)
            effectivePan = (0.72 * sin(orbitPhase)).toFloat().coerceIn(-1f, 1f)
            effectiveFrontBack = (0.65 * cos(orbitPhase)).toFloat().coerceIn(-1f, 1f)
        }

        val targetFrontBack = if (shouldProcessFrontBack(effectiveFrontBack)) effectiveFrontBack else 0f
        val spatialActive = state.spatialResponses != null &&
            (targetFrontBack != 0f || spatialRenderer?.isNeutral == false)
        val stereoWidth = state.stereoWidth.coerceIn(0f, 1f)
        val hasStereoWidth = shouldProcessStereoWidth(stereoWidth)
        val hasDsp = hasStereoWidth || state.peakLimiterEnabled || state.noiseReductionEnabled
        if (!spatialActive &&
            !shouldProcessVolumeBalance(effectivePan) &&
            !state.channelSwapEnabled &&
            !hasDsp
        ) {
            outputBuffer.put(inputBuffer)
            outputBuffer.flip()
            return
        }

        val leftMultiplier = 1f - maxOf(effectivePan, 0f)
        val rightMultiplier = 1f + minOf(effectivePan, 0f)
        val renderer = state.spatialResponses?.takeIf { spatialActive }?.let { responses ->
            spatialRenderer?.takeIf { it.responses === responses && it.sampleRate == sampleRate }
                ?: StereoSpatialRenderer(responses, sampleRate).also { spatialRenderer = it }
        }

        val swap = state.channelSwapEnabled
        if (isPcm16) {
            processPcm16(
                inputBuffer = inputBuffer,
                outputBuffer = outputBuffer,
                frameCount = frameCount,
                sampleRate = sampleRate,
                swap = swap,
                leftMultiplier = leftMultiplier,
                rightMultiplier = rightMultiplier,
                renderer = renderer,
                targetFrontBack = targetFrontBack,
                stereoWidth = stereoWidth,
                peakLimiterEnabled = state.peakLimiterEnabled,
                noiseReductionEnabled = state.noiseReductionEnabled
            )
        } else {
            processPcmFloat(
                inputBuffer = inputBuffer,
                outputBuffer = outputBuffer,
                frameCount = frameCount,
                sampleRate = sampleRate,
                swap = swap,
                leftMultiplier = leftMultiplier,
                rightMultiplier = rightMultiplier,
                renderer = renderer,
                targetFrontBack = targetFrontBack,
                stereoWidth = stereoWidth,
                peakLimiterEnabled = state.peakLimiterEnabled,
                noiseReductionEnabled = state.noiseReductionEnabled
            )
        }

        inputBuffer.position(inputBuffer.limit())
        // Finish the wet-to-dry ramp before bypassing convolution and history.
        if (targetFrontBack == 0f && renderer?.isNeutral == true) renderer.clear()
        outputBuffer.flip()
    }

    private fun processMono(
        inputBuffer: ByteBuffer,
        outputBuffer: ByteBuffer,
        frameCount: Int,
        sampleRate: Int,
        isPcm16: Boolean,
        noiseReductionEnabled: Boolean,
        peakLimiterEnabled: Boolean
    ) {
        if (frameCount <= 0) return
        if (floatScratch.size < frameCount) floatScratch = FloatArray(frameCount)
        val floats = floatScratch
        if (isPcm16) {
            if (shortScratch.size < frameCount) shortScratch = ShortArray(frameCount)
            inputBuffer.asShortBuffer().get(shortScratch, 0, frameCount)
            val invScale = 1f / 32768f
            for (i in 0 until frameCount) floats[i] = shortScratch[i] * invScale
        } else {
            inputBuffer.asFloatBuffer().get(floats, 0, frameCount)
        }

        val dt = 1f / sampleRate.toFloat()
        val rc = 1f / (2f * PI.toFloat() * 75f)
        val hpAlpha = rc / (rc + dt)
        val nrAttack = exp((-1.0 / (0.008 * sampleRate)).toDouble()).toFloat()
        val nrRelease = exp((-1.0 / (0.120 * sampleRate)).toDouble()).toFloat()
        val nrGainSmooth = exp((-1.0 / (0.035 * sampleRate)).toDouble()).toFloat()
        val nrThreshold = 0.0025f
        val nrMinGain = 0.40f
        val limRelease = exp((-1.0 / (0.060 * sampleRate)).toDouble()).toFloat()
        val limCeiling = 0.89f
        val limKnee = 0.72f
        val limHeadroom = limCeiling - limKnee

        for (i in 0 until frameCount) {
            var s = floats[i]
            if (noiseReductionEnabled) {
                val out = hpAlpha * (hpPrevOutL + s - hpPrevInL)
                hpPrevInL = s
                hpPrevOutL = out
                s = out
                val level = abs(s)
                nrEnvelope = if (level > nrEnvelope) {
                    nrAttack * nrEnvelope + (1f - nrAttack) * level
                } else {
                    nrRelease * nrEnvelope + (1f - nrRelease) * level
                }
                val targetGain = if (nrEnvelope >= nrThreshold) {
                    1f
                } else {
                    val ratio = (nrEnvelope / nrThreshold).coerceIn(0f, 1f)
                    nrMinGain + (1f - nrMinGain) * ratio * ratio
                }
                nrGain = nrGainSmooth * nrGain + (1f - nrGainSmooth) * targetGain
                s *= nrGain
            }
            if (peakLimiterEnabled) {
                val peak = abs(s)
                // Instantaneous attack + smooth release guarantees zero-sample peak protection.
                limiterEnv = if (peak > limiterEnv) peak else limRelease * limiterEnv + (1f - limRelease) * peak
                val env = maxOf(peak, limiterEnv)
                if (env > limKnee) {
                    val excess = (env - limKnee) / limHeadroom
                    val targetPeak = limKnee + limHeadroom * tanh(excess.toDouble()).toFloat()
                    s *= (targetPeak / env).coerceIn(0f, 1f)
                }
            }
            floats[i] = s
        }

        if (isPcm16) {
            for (i in 0 until frameCount) shortScratch[i] = toPcm16(floats[i] * 32768f)
            outputBuffer.asShortBuffer().put(shortScratch, 0, frameCount)
            outputBuffer.position(frameCount * 2)
        } else {
            outputBuffer.asFloatBuffer().put(floats, 0, frameCount)
            outputBuffer.position(frameCount * 4)
        }
    }

    private fun applyPreWidthAndNrFloat(
        samples: FloatArray,
        sampleCount: Int,
        sampleRate: Int,
        stereoWidth: Float,
        noiseReductionEnabled: Boolean
    ) {
        val processWidth = shouldProcessStereoWidth(stereoWidth)
        if (!processWidth && !noiseReductionEnabled) return

        val dt = 1f / sampleRate.toFloat()
        val rc = 1f / (2f * PI.toFloat() * 75f)
        val hpAlpha = rc / (rc + dt)
        val nrAttack = exp((-1.0 / (0.008 * sampleRate)).toDouble()).toFloat()
        val nrRelease = exp((-1.0 / (0.120 * sampleRate)).toDouble()).toFloat()
        val nrGainSmooth = exp((-1.0 / (0.035 * sampleRate)).toDouble()).toFloat()
        val nrThreshold = 0.0025f
        val nrMinGain = 0.40f

        var i = 0
        while (i < sampleCount) {
            var l = samples[i]
            var r = samples[i + 1]
            if (noiseReductionEnabled) {
                val outL = hpAlpha * (hpPrevOutL + l - hpPrevInL)
                hpPrevInL = l
                hpPrevOutL = outL
                val outR = hpAlpha * (hpPrevOutR + r - hpPrevInR)
                hpPrevInR = r
                hpPrevOutR = outR
                l = outL
                r = outR

                val level = maxOf(abs(l), abs(r))
                nrEnvelope = if (level > nrEnvelope) {
                    nrAttack * nrEnvelope + (1f - nrAttack) * level
                } else {
                    nrRelease * nrEnvelope + (1f - nrRelease) * level
                }
                val targetGain = if (nrEnvelope >= nrThreshold) {
                    1f
                } else {
                    val ratio = (nrEnvelope / nrThreshold).coerceIn(0f, 1f)
                    nrMinGain + (1f - nrMinGain) * ratio * ratio
                }
                nrGain = nrGainSmooth * nrGain + (1f - nrGainSmooth) * targetGain
                l *= nrGain
                r *= nrGain
            }
            if (processWidth) {
                // Apply stereo width before panning/spatial to match Windows filter order.
                val mid = 0.5f * (l + r)
                val side = 0.5f * (l - r) * stereoWidth
                l = mid + side
                r = mid - side
            }
            samples[i] = l
            samples[i + 1] = r
            i += 2
        }
    }

    private fun applyPeakLimiterFloat(
        samples: FloatArray,
        sampleCount: Int,
        sampleRate: Int
    ) {
        // Pure peak-only soft limiter aligned with Windows alimiter=limit=0.89 ceiling.
        // Instantaneous attack prevents single-sample clicks/spikes from passing through.
        val limRelease = exp((-1.0 / (0.060 * sampleRate)).toDouble()).toFloat()
        val limCeiling = 0.89f
        val limKnee = 0.72f
        val limHeadroom = limCeiling - limKnee

        var i = 0
        while (i < sampleCount) {
            var l = samples[i]
            var r = samples[i + 1]
            val peak = maxOf(abs(l), abs(r))
            limiterEnv = if (peak > limiterEnv) peak else limRelease * limiterEnv + (1f - limRelease) * peak
            val env = maxOf(peak, limiterEnv)
            if (env > limKnee) {
                val excess = (env - limKnee) / limHeadroom
                val targetPeak = limKnee + limHeadroom * tanh(excess.toDouble()).toFloat()
                val gain = (targetPeak / env).coerceIn(0f, 1f)
                l *= gain
                r *= gain
            }
            samples[i] = l
            samples[i + 1] = r
            i += 2
        }
    }

    private fun processPcm16(
        inputBuffer: ByteBuffer,
        outputBuffer: ByteBuffer,
        frameCount: Int,
        sampleRate: Int,
        swap: Boolean,
        leftMultiplier: Float,
        rightMultiplier: Float,
        renderer: StereoSpatialRenderer?,
        targetFrontBack: Float,
        stereoWidth: Float,
        peakLimiterEnabled: Boolean,
        noiseReductionEnabled: Boolean
    ) {
        val sampleCount = frameCount * 2
        if (sampleCount <= 0) return
        if (shortScratch.size < sampleCount) {
            shortScratch = ShortArray(sampleCount)
        }
        val samples = shortScratch
        inputBuffer.asShortBuffer().get(samples, 0, sampleCount)
        val hasPre = shouldProcessStereoWidth(stereoWidth) || noiseReductionEnabled
        if (hasPre) {
            if (floatScratch.size < sampleCount) floatScratch = FloatArray(sampleCount)
            val floats = floatScratch
            val invScale = 1f / 32768f
            for (index in 0 until sampleCount) floats[index] = samples[index] * invScale
            applyPreWidthAndNrFloat(
                samples = floats,
                sampleCount = sampleCount,
                sampleRate = sampleRate,
                stereoWidth = stereoWidth,
                noiseReductionEnabled = noiseReductionEnabled
            )
            for (index in 0 until sampleCount) samples[index] = toPcm16(floats[index] * 32768f)
        }
        var i = 0
        if (renderer != null) {
            renderer.processPcm16Block(
                samples = samples,
                sampleCount = sampleCount,
                swap = swap,
                leftMultiplier = leftMultiplier,
                rightMultiplier = rightMultiplier,
                target = targetFrontBack
            )
        } else if (swap) {
            while (i < sampleCount) {
                val rightIn = samples[i].toFloat()
                val leftIn = samples[i + 1].toFloat()
                samples[i] = toPcm16(leftIn * leftMultiplier)
                samples[i + 1] = toPcm16(rightIn * rightMultiplier)
                i += 2
            }
        } else if (leftMultiplier != 1f || rightMultiplier != 1f) {
            while (i < sampleCount) {
                samples[i] = toPcm16(samples[i].toFloat() * leftMultiplier)
                samples[i + 1] = toPcm16(samples[i + 1].toFloat() * rightMultiplier)
                i += 2
            }
        }
        if (peakLimiterEnabled) {
            if (floatScratch.size < sampleCount) floatScratch = FloatArray(sampleCount)
            val floats = floatScratch
            val invScale = 1f / 32768f
            for (index in 0 until sampleCount) floats[index] = samples[index] * invScale
            applyPeakLimiterFloat(
                samples = floats,
                sampleCount = sampleCount,
                sampleRate = sampleRate
            )
            for (index in 0 until sampleCount) samples[index] = toPcm16(floats[index] * 32768f)
        }
        outputBuffer.asShortBuffer().put(samples, 0, sampleCount)
        outputBuffer.position(sampleCount * 2)
    }

    private fun processPcmFloat(
        inputBuffer: ByteBuffer,
        outputBuffer: ByteBuffer,
        frameCount: Int,
        sampleRate: Int,
        swap: Boolean,
        leftMultiplier: Float,
        rightMultiplier: Float,
        renderer: StereoSpatialRenderer?,
        targetFrontBack: Float,
        stereoWidth: Float,
        peakLimiterEnabled: Boolean,
        noiseReductionEnabled: Boolean
    ) {
        val sampleCount = frameCount * 2
        if (sampleCount <= 0) return
        if (floatScratch.size < sampleCount) {
            floatScratch = FloatArray(sampleCount)
        }
        val samples = floatScratch
        inputBuffer.asFloatBuffer().get(samples, 0, sampleCount)
        applyPreWidthAndNrFloat(
            samples = samples,
            sampleCount = sampleCount,
            sampleRate = sampleRate,
            stereoWidth = stereoWidth,
            noiseReductionEnabled = noiseReductionEnabled
        )
        var i = 0
        if (renderer != null) {
            renderer.processPcmFloatBlock(
                samples = samples,
                sampleCount = sampleCount,
                swap = swap,
                leftMultiplier = leftMultiplier,
                rightMultiplier = rightMultiplier,
                target = targetFrontBack
            )
        } else if (swap) {
            while (i < sampleCount) {
                val rightIn = samples[i]
                val leftIn = samples[i + 1]
                samples[i] = leftIn * leftMultiplier
                samples[i + 1] = rightIn * rightMultiplier
                i += 2
            }
        } else if (leftMultiplier != 1f || rightMultiplier != 1f) {
            while (i < sampleCount) {
                samples[i] = samples[i] * leftMultiplier
                samples[i + 1] = samples[i + 1] * rightMultiplier
                i += 2
            }
        }
        if (peakLimiterEnabled) {
            applyPeakLimiterFloat(
                samples = samples,
                sampleCount = sampleCount,
                sampleRate = sampleRate
            )
        }
        outputBuffer.asFloatBuffer().put(samples, 0, sampleCount)
        outputBuffer.position(sampleCount * 4)
    }

    private fun toPcm16(value: Float): Short {
        return value
            .toInt()
            .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            .toShort()
    }
}
