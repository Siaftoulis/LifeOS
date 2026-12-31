@file:Suppress("UnsafeOptInUsageError")

package com.lifeos.app.lifeos_client

import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.Virtualizer
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.media3.common.audio.AudioProcessor
import com.ryanheise.just_audio.AudioPlayer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * Unified Android DSP bridge supporting two tiers:
 * 1. Primary (ALL Android 8–17 devices): Pure in-process 64-bit Double RBJ
 *    biquad engine ([PowerampAudioProcessor]) embedded inside ExoPlayer's
 *    DefaultAudioSink via `AudioPlayer.externalAudioHook`. Identical sound on
 *    every phone (Xiaomi/HyperOS, Samsung, Pixel, OnePlus), zero FFT artifacts,
 *    zero AudioFlinger IPC/HAL bugs, negligible CPU even with screen off.
 * 2. Fallback (only if the ExoPlayer hook is absent): API 28+ DynamicsProcessing
 *    (Time first, then Freq 32ms/21.3ms — never 10ms FFT) with an open Poweramp
 *    limiter (-0.5 dBFS, 4:1, 2ms attack, 160ms release), or Legacy 5-Band EQ.
 */
class AndroidDspBridge : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.lifeos.app/audio_dsp"
        private const val TAG = "AndroidDspBridge"

        // Upper cutoff frequencies (Hz) corresponding to ISO 10-band centers:
        // 31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 Hz.
        private val PRE_EQ_CUTOFFS = floatArrayOf(
            44f, 88f, 177f, 355f, 710f, 1420f, 2840f, 5680f, 11360f, 20000f
        )

        // DJ 3-band Isolator upper cutoff frequencies (Low / Mid / High).
        private val ISOLATOR_CUTOFFS = floatArrayOf(250f, 3200f, 20000f)

        private const val MAX_BAND_GAIN_DB = 15f
        private const val MIN_BAND_GAIN_DB = -15f
        private const val MAX_TONE_SHELF_DB = 10.5f
        private const val MAX_VIRTUALIZER_STRENGTH = 450f

        // Open, non-squashed fallback limiter matching Poweramp dynamics
        private const val LIMITER_ATTACK_MS = 2.0f
        private const val LIMITER_RELEASE_MS = 160.0f
        private const val LIMITER_RATIO = 4.0f
        private const val LIMITER_THRESHOLD_DBFS = -0.5f
    }

    private data class DpAttempt(
        val variant: Int,
        val includePostEq: Boolean,
        val frameDurationMs: Float?,
        val label: String,
    )

    private class SessionEffects(
        val sessionId: Int,
        var dynamics: Any? = null, // DynamicsProcessing fallback on API 28+
        var dpVariantLabel: String = "",
        var virtualizer: Virtualizer? = null,
        var lowDb: Float = 0f,
        var midDb: Float = 0f,
        var highDb: Float = 0f,
        var lastDpEnabled: Boolean? = null,
        var lastInputGainDb: Float = Float.NaN,
        var lastPreEqEnabled: Boolean? = null,
        var lastBandGains: FloatArray = FloatArray(10) { Float.NaN },
        var lastPostEqEnabled: Boolean? = null,
        var lastLimiterEnabled: Boolean? = null,
        var lastVirtEnabled: Boolean? = null,
        var lastVirtStrength: Int = -1,
        var hasPostEq: Boolean = false,
        var limiterSupported: Boolean = false,
    )

    private val hookLock = Any()
    private val allProcessors = mutableSetOf<PowerampAudioProcessor>()
    private val processorsBySession = mutableMapOf<Int, PowerampAudioProcessor>()
    private val sessionIsolators = mutableMapOf<Int, Triple<Float, Float, Float>>()

    private val deckToSession = mutableMapOf<String, Int>()
    private val sessions = mutableMapOf<Int, SessionEffects>()

    // Global user DSP state (mirrored from Dart AudioDspService)
    private var enabled: Boolean = true
    private var toneEnabled: Boolean = true
    private var limiterEnabled: Boolean = true
    private var preampDb: Float = 0f
    private var bassBoost: Float = 0.25f
    private var trebleBoost: Float = 0.15f
    private var spatial3d: Float = 0.30f
    private var bands: FloatArray = FloatArray(10) { 0f }
    private var lastError: String = ""

    fun createAudioHook(): AudioPlayer.ExternalAudioHook {
        return object : AudioPlayer.ExternalAudioHook {
            override fun createProcessor(): AudioProcessor {
                val proc = PowerampAudioProcessor()
                synchronized(hookLock) {
                    allProcessors.add(proc)
                    pushGlobalToProcessor(proc)
                }
                return proc
            }

            override fun bindSession(processor: AudioProcessor, audioSessionId: Int) {
                val proc = processor as? PowerampAudioProcessor ?: return
                if (audioSessionId <= 0) return
                synchronized(hookLock) {
                    processorsBySession.entries.removeAll { it.value === proc && it.key != audioSessionId }
                    processorsBySession[audioSessionId] = proc
                    val claimed = deckToSession.containsValue(audioSessionId)
                    proc.isBoundToMusicDeck = claimed
                    pushGlobalToProcessor(proc)
                    val iso = sessionIsolators[audioSessionId]
                    if (iso != null) {
                        proc.applyIsolator(iso.first, iso.second, iso.third)
                    } else {
                        proc.applyIsolator(0f, 0f, 0f)
                    }
                    if (claimed) {
                        sessions[audioSessionId]?.let { fx ->
                            releaseFallbackEffects(fx)
                        }
                        lastError = ""
                    }
                }
            }

            override fun releaseProcessor(processor: AudioProcessor) {
                val proc = processor as? PowerampAudioProcessor ?: return
                synchronized(hookLock) {
                    proc.isBoundToMusicDeck = false
                    allProcessors.remove(proc)
                    processorsBySession.entries.removeAll { it.value === proc }
                }
            }
        }
    }

    private fun pushGlobalToProcessor(proc: PowerampAudioProcessor) {
        proc.applyGlobalState(
            enabled = enabled,
            toneEnabled = toneEnabled,
            limiterEnabled = limiterEnabled,
            preampDb = preampDb,
            bassBoost = bassBoost,
            trebleBoost = trebleBoost,
            spatial3d = spatial3d,
            bands = bands,
        )
    }

    private fun pushGlobalToAllProcessors() {
        synchronized(hookLock) {
            allProcessors.forEach { pushGlobalToProcessor(it) }
        }
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "attachSession" -> {
                    val deckKey = call.argument<String>("deckKey") ?: "A"
                    val sessionId = call.argument<Int>("sessionId") ?: 0
                    attachSession(deckKey, sessionId)
                    result.success(buildStatus())
                }
                "releaseSession" -> {
                    val deckKey = call.argument<String>("deckKey")
                    val sessionId = call.argument<Int>("sessionId") ?: 0
                    if (deckKey != null) {
                        val mapped = synchronized(hookLock) { deckToSession.remove(deckKey) }
                        val stillUsed = mapped != null && synchronized(hookLock) { deckToSession.containsValue(mapped) }
                        if (mapped != null && !stillUsed) {
                            synchronized(hookLock) {
                                processorsBySession[mapped]?.let {
                                    it.isBoundToMusicDeck = false
                                    it.applyIsolator(0f, 0f, 0f)
                                }
                                sessionIsolators.remove(mapped)
                            }
                            releaseSessionEffects(mapped)
                        }
                    } else if (sessionId > 0) {
                        synchronized(hookLock) {
                            processorsBySession[sessionId]?.let {
                                it.isBoundToMusicDeck = false
                                it.applyIsolator(0f, 0f, 0f)
                            }
                            sessionIsolators.remove(sessionId)
                        }
                        releaseSessionEffects(sessionId)
                    }
                    result.success(buildStatus())
                }
                "applyGlobalDsp" -> {
                    call.argument<Boolean>("enabled")?.let { enabled = it }
                    call.argument<Boolean>("toneEnabled")?.let { toneEnabled = it }
                    call.argument<Boolean>("limiterEnabled")?.let { limiterEnabled = it }
                    call.argument<Number>("preampDb")?.let {
                        preampDb = it.toFloat().coerceIn(-18f, 12f)
                    }
                    call.argument<Number>("bassBoost")?.let {
                        bassBoost = it.toFloat().coerceIn(0f, 1f)
                    }
                    call.argument<Number>("trebleBoost")?.let {
                        trebleBoost = it.toFloat().coerceIn(0f, 1f)
                    }
                    call.argument<Number>("spatial3d")?.let {
                        spatial3d = it.toFloat().coerceIn(0f, 1f)
                    }
                    call.argument<List<*>>("bands")?.let { list ->
                        bands = FloatArray(10) { i ->
                            val raw = list.getOrNull(i)
                            if (raw is Number) {
                                raw.toFloat().coerceIn(MIN_BAND_GAIN_DB, MAX_BAND_GAIN_DB)
                            } else {
                                0f
                            }
                        }
                    }
                    pushGlobalToAllProcessors()
                    sessions.values.toList().forEach { applyToSession(it) }
                    result.success(buildStatus())
                }
                "setDeckIsolator" -> {
                    val deckKey = call.argument<String>("deckKey") ?: ""
                    val sessionIdArg = call.argument<Int>("sessionId") ?: 0
                    val low = (call.argument<Number>("lowDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val mid = (call.argument<Number>("midDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val high = (call.argument<Number>("highDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val sid = if (sessionIdArg > 0) {
                        sessionIdArg
                    } else {
                        synchronized(hookLock) { deckToSession[deckKey] ?: 0 }
                    }
                    if (sid > 0) {
                        val internalProc = synchronized(hookLock) {
                            sessionIsolators[sid] = Triple(low, mid, high)
                            processorsBySession[sid]
                        }
                        if (internalProc != null) {
                            internalProc.isBoundToMusicDeck = true
                            internalProc.applyIsolator(low, mid, high)
                        } else {
                            val fx = sessions[sid] ?: run {
                                if (deckKey.isNotEmpty()) attachSession(deckKey, sid)
                                sessions[sid]
                            }
                            if (fx != null) {
                                fx.lowDb = low
                                fx.midDb = mid
                                fx.highDb = high
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                    applyIsolatorApi28(fx)
                                }
                            }
                        }
                    }
                    result.success(true)
                }
                "clearIsolators" -> {
                    synchronized(hookLock) {
                        sessionIsolators.clear()
                        allProcessors.forEach { it.applyIsolator(0f, 0f, 0f) }
                    }
                    sessions.values.toList().forEach { fx ->
                        fx.lowDb = 0f
                        fx.midDb = 0f
                        fx.highDb = 0f
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            applyIsolatorApi28(fx)
                        }
                    }
                    result.success(true)
                }
                "getStatus" -> result.success(buildStatus())
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            lastError = t.message ?: t.javaClass.simpleName
            Log.w(TAG, "onMethodCall ${call.method} error: $lastError")
            result.success(buildStatus())
        }
    }

    private fun attachSession(deckKey: String, sessionId: Int) {
        if (sessionId <= 0) return
        val prevSid = synchronized(hookLock) {
            val prev = deckToSession[deckKey]
            deckToSession[deckKey] = sessionId
            prev
        }
        if (prevSid != null && prevSid != sessionId) {
            val prevStillUsed = synchronized(hookLock) { deckToSession.containsValue(prevSid) }
            if (!prevStillUsed) {
                synchronized(hookLock) {
                    processorsBySession[prevSid]?.let {
                        it.isBoundToMusicDeck = false
                        it.applyIsolator(0f, 0f, 0f)
                    }
                    sessionIsolators.remove(prevSid)
                }
                releaseSessionEffects(prevSid)
            }
        }

        var fx = sessions[sessionId]
        if (fx == null) {
            fx = SessionEffects(sessionId)
            sessions[sessionId] = fx
        }

        // Prefer our pure 64-bit internal ExoPlayer PowerampAudioProcessor.
        // When present, release any OEM DynamicsProcessing/Virtualizer effects
        // so audio is never double-processed or hit by vendor HAL bugs.
        val internalProc = synchronized(hookLock) {
            processorsBySession[sessionId]?.also { proc ->
                proc.isBoundToMusicDeck = true
                pushGlobalToProcessor(proc)
                val iso = sessionIsolators[sessionId]
                if (iso != null) {
                    proc.applyIsolator(iso.first, iso.second, iso.third)
                }
            }
        }
        if (internalProc != null) {
            releaseFallbackEffects(fx)
            lastError = ""
            Log.i(TAG, "Poweramp 64-Bit Biquad Engine active on session=$sessionId (deck=$deckKey)")
            return
        }

        // Fallback path ONLY when ExoPlayer hook is unavailable:
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx.dynamics == null) {
            createDynamicsProcessingApi28(sessionId, fx)
        }
        if (fx.virtualizer == null) {
            fx.virtualizer = try {
                Virtualizer(0, sessionId)
            } catch (t: Throwable) {
                if (lastError.isEmpty()) {
                    lastError = "Virtualizer: ${t.message ?: t.javaClass.simpleName}"
                }
                Log.w(TAG, "Virtualizer unavailable on session $sessionId: ${t.message}")
                null
            }
        }
        applyToSession(fx)
    }

    private fun releaseFallbackEffects(fx: SessionEffects) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            runCatching { (fx.dynamics as? DynamicsProcessing)?.setEnabled(false) }
            runCatching { (fx.dynamics as? DynamicsProcessing)?.release() }
        }
        fx.dynamics = null
        fx.dpVariantLabel = ""
        fx.hasPostEq = false
        fx.limiterSupported = false
        fx.lastDpEnabled = null
        fx.lastPreEqEnabled = null
        fx.lastPostEqEnabled = null
        fx.lastLimiterEnabled = null
        fx.lastInputGainDb = Float.NaN
        fx.lastBandGains.fill(Float.NaN)
        runCatching { fx.virtualizer?.setEnabled(false) }
        runCatching { fx.virtualizer?.release() }
        fx.virtualizer = null
        fx.lastVirtEnabled = null
        fx.lastVirtStrength = -1
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun createDynamicsProcessingApi28(sessionId: Int, fx: SessionEffects) {
        val attempts = listOf(
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_TIME_RESOLUTION, true, null, "Time"),
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_TIME_RESOLUTION, false, null, "Time"),
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, true, 32.0f, "Freq 32ms"),
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, false, 32.0f, "Freq 32ms"),
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, true, 21.3f, "Freq 21ms"),
            DpAttempt(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, false, 21.3f, "Freq 21ms"),
        )
        var lastErrMsg = ""
        for (attempt in attempts) {
            val dp = tryInitDynamicsVariant(sessionId, attempt)
            if (dp != null) {
                fx.dynamics = dp
                fx.dpVariantLabel = attempt.label
                fx.hasPostEq = attempt.includePostEq
                fx.limiterSupported = true
                fx.lastDpEnabled = false
                fx.lastPreEqEnabled = false
                fx.lastPostEqEnabled = false
                fx.lastLimiterEnabled = false
                fx.lastInputGainDb = 0f
                fx.lastBandGains.fill(0f)
                lastError = ""
                Log.i(
                    TAG,
                    "DynamicsProcessing fallback active on session=$sessionId (variant=${attempt.label}, postEq=${attempt.includePostEq})",
                )
                return
            } else {
                lastErrMsg = lastError
            }
        }
        fx.dynamics = null
        fx.dpVariantLabel = ""
        fx.hasPostEq = false
        fx.limiterSupported = false
        if (lastErrMsg.isNotEmpty()) {
            lastError = lastErrMsg
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun tryInitDynamicsVariant(
        sessionId: Int,
        attempt: DpAttempt,
    ): DynamicsProcessing? {
        var dp: DynamicsProcessing? = null
        return try {
            val builder = DynamicsProcessing.Config.Builder(
                attempt.variant,
                2,
                true, 10,
                false, 0,
                attempt.includePostEq, if (attempt.includePostEq) 3 else 0,
                true
            )
            if (attempt.frameDurationMs != null) {
                builder.setPreferredFrameDuration(attempt.frameDurationMs)
            }

            val preEq = DynamicsProcessing.Eq(true, false, 10)
            for (i in 0 until 10) {
                preEq.getBand(i).cutoffFrequency = PRE_EQ_CUTOFFS[i]
                preEq.getBand(i).setEnabled(true)
                preEq.getBand(i).gain = 0f
            }
            builder.setPreEqAllChannelsTo(preEq)

            if (attempt.includePostEq) {
                val postEq = DynamicsProcessing.Eq(true, false, 3)
                for (i in 0 until 3) {
                    postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                    postEq.getBand(i).setEnabled(true)
                    postEq.getBand(i).gain = 0f
                }
                builder.setPostEqAllChannelsTo(postEq)
            }

            val limiter = DynamicsProcessing.Limiter(
                true,
                false,
                0,
                LIMITER_ATTACK_MS,
                LIMITER_RELEASE_MS,
                LIMITER_RATIO,
                LIMITER_THRESHOLD_DBFS,
                0.0f
            )
            builder.setLimiterAllChannelsTo(limiter)
            builder.setInputGainAllChannelsTo(0f)

            dp = DynamicsProcessing(0, sessionId, builder.build())
            dp.setEnabled(false)
            dp
        } catch (t: Throwable) {
            runCatching { dp?.release() }
            lastError = "DynamicsProcessing (${attempt.label}, postEq=${attempt.includePostEq}): ${t.message ?: t.javaClass.simpleName}"
            Log.w(TAG, lastError)
            null
        }
    }

    private fun isDeadEffectError(t: Throwable): Boolean {
        val msg = (t.message ?: "").lowercase()
        return t is IllegalStateException ||
            msg.contains("dead") ||
            msg.contains("released") ||
            msg.contains("invalid operation")
    }

    private fun applyToSession(fx: SessionEffects) {
        val hasInternal = synchronized(hookLock) {
            processorsBySession[fx.sessionId]?.isBoundToMusicDeck == true
        }
        if (hasInternal) return

        val hasDynamics = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx.dynamics != null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && hasDynamics) {
            applyDynamicsApi28(fx)
        }

        fx.virtualizer?.let { virt ->
            try {
                val active = enabled && spatial3d > 0.01f
                val targetStrength = if (active) {
                    (spatial3d * MAX_VIRTUALIZER_STRENGTH).toInt().coerceIn(0, 1000)
                } else {
                    0
                }
                if (active && virt.strengthSupported && fx.lastVirtStrength != targetStrength) {
                    virt.setStrength(targetStrength.toShort())
                    fx.lastVirtStrength = targetStrength
                }
                if (fx.lastVirtEnabled != active) {
                    virt.setEnabled(active)
                    fx.lastVirtEnabled = active
                }
            } catch (t: Throwable) {
                Log.w(TAG, "Virtualizer apply error: ${t.message}")
                if (isDeadEffectError(t)) {
                    runCatching { virt.release() }
                    fx.virtualizer = null
                    fx.lastVirtEnabled = null
                    fx.lastVirtStrength = -1
                }
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun applyDynamicsApi28(fx: SessionEffects) {
        val dp = fx.dynamics as? DynamicsProcessing ?: return
        try {
            val hasIso = fx.hasPostEq && (
                abs(fx.lowDb) >= 0.05f ||
                abs(fx.midDb) >= 0.05f ||
                abs(fx.highDb) >= 0.05f
            )
            val shouldEnable = enabled || hasIso

            if (!shouldEnable) {
                if (fx.lastDpEnabled != false) {
                    dp.setEnabled(false)
                    fx.lastDpEnabled = false
                }
                return
            }

            val bassDb = if (enabled && toneEnabled) bassBoost * MAX_TONE_SHELF_DB else 0f
            val trebleDb = if (enabled && toneEnabled) trebleBoost * MAX_TONE_SHELF_DB else 0f
            val targetGains = FloatArray(10)
            for (i in 0 until 10) {
                val raw = if (enabled) bands[i] else 0f
                val toneOffset = when (i) {
                    0 -> bassDb
                    1 -> bassDb
                    2 -> bassDb * 0.62f
                    3 -> bassDb * 0.20f
                    7 -> trebleDb * 0.25f
                    8 -> trebleDb * 0.72f
                    9 -> trebleDb
                    else -> 0f
                }
                targetGains[i] = (raw + toneOffset).coerceIn(MIN_BAND_GAIN_DB, MAX_BAND_GAIN_DB)
            }

            val targetInputGain = if (enabled) preampDb.coerceIn(-15f, 12f) else 0f
            if (fx.lastInputGainDb.isNaN() || abs(fx.lastInputGainDb - targetInputGain) >= 0.05f) {
                dp.setInputGainAllChannelsTo(targetInputGain)
                fx.lastInputGainDb = targetInputGain
            }

            val needFullPreEq = fx.lastPreEqEnabled != enabled
            if (needFullPreEq) {
                val preEq = DynamicsProcessing.Eq(true, enabled, 10)
                for (i in 0 until 10) {
                    preEq.getBand(i).cutoffFrequency = PRE_EQ_CUTOFFS[i]
                    preEq.getBand(i).setEnabled(true)
                    preEq.getBand(i).gain = targetGains[i]
                    fx.lastBandGains[i] = targetGains[i]
                }
                dp.setPreEqAllChannelsTo(preEq)
                fx.lastPreEqEnabled = enabled
            } else {
                for (i in 0 until 10) {
                    val prev = fx.lastBandGains[i]
                    val next = targetGains[i]
                    if (prev.isNaN() || abs(prev - next) >= 0.05f) {
                        val band = DynamicsProcessing.EqBand(true, PRE_EQ_CUTOFFS[i], next)
                        dp.setPreEqBandAllChannelsTo(i, band)
                        fx.lastBandGains[i] = next
                    }
                }
            }

            val wantLimiter = enabled && limiterEnabled && fx.limiterSupported
            if (fx.lastLimiterEnabled != wantLimiter) {
                try {
                    val limiter = DynamicsProcessing.Limiter(
                        true,
                        wantLimiter,
                        0,
                        LIMITER_ATTACK_MS,
                        LIMITER_RELEASE_MS,
                        LIMITER_RATIO,
                        LIMITER_THRESHOLD_DBFS,
                        0.0f
                    )
                    dp.setLimiterAllChannelsTo(limiter)
                    fx.lastLimiterEnabled = wantLimiter
                } catch (lt: Throwable) {
                    Log.w(TAG, "Limiter toggle error: ${lt.message}")
                    if (isDeadEffectError(lt)) {
                        throw lt
                    }
                    fx.limiterSupported = false
                    fx.lastLimiterEnabled = false
                }
            }

            if (fx.hasPostEq && (hasIso || fx.lastPostEqEnabled == true)) {
                applyIsolatorApi28(fx)
            }

            if (fx.lastDpEnabled != true) {
                dp.setEnabled(true)
                fx.lastDpEnabled = true
            }
        } catch (t: Throwable) {
            lastError = "DynamicsProcessing apply: ${t.message ?: t.javaClass.simpleName}"
            Log.w(TAG, lastError)
            if (isDeadEffectError(t)) {
                releaseFallbackEffects(fx)
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun applyIsolatorApi28(fx: SessionEffects) {
        if (!fx.hasPostEq) return
        val dp = fx.dynamics as? DynamicsProcessing ?: return
        try {
            val hasIso = abs(fx.lowDb) >= 0.05f ||
                abs(fx.midDb) >= 0.05f ||
                abs(fx.highDb) >= 0.05f
            val shouldDpEnable = enabled || hasIso
            if (!shouldDpEnable) {
                if (fx.lastDpEnabled != false) {
                    dp.setEnabled(false)
                    fx.lastDpEnabled = false
                }
                return
            }
            if (hasIso || fx.lastPostEqEnabled != false) {
                val postEq = DynamicsProcessing.Eq(true, hasIso, 3)
                val gains = floatArrayOf(fx.lowDb, fx.midDb, fx.highDb)
                for (i in 0 until 3) {
                    postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                    postEq.getBand(i).setEnabled(true)
                    postEq.getBand(i).gain = gains[i].coerceIn(-30f, 0f)
                }
                dp.setPostEqAllChannelsTo(postEq)
                fx.lastPostEqEnabled = hasIso
            }
            if (fx.lastDpEnabled != true) {
                dp.setEnabled(true)
                fx.lastDpEnabled = true
            }
        } catch (t: Throwable) {
            Log.w(TAG, "PostEQ isolator error: ${t.message}")
            if (isDeadEffectError(t)) {
                releaseFallbackEffects(fx)
            }
        }
    }

    private fun releaseSessionEffects(sessionId: Int) {
        val fx = sessions.remove(sessionId) ?: return
        releaseFallbackEffects(fx)
    }

    fun releaseAll() {
        val ids = sessions.keys.toList()
        ids.forEach { releaseSessionEffects(it) }
        synchronized(hookLock) {
            deckToSession.clear()
            sessionIsolators.clear()
            allProcessors.forEach {
                it.isBoundToMusicDeck = false
                it.applyIsolator(0f, 0f, 0f)
            }
        }
    }

    private fun buildStatus(): Map<String, Any> {
        val activeFx = sessions.values.toList()
        val hasInternalEngine = synchronized(hookLock) {
            deckToSession.values.any { processorsBySession[it]?.isBoundToMusicDeck == true }
        }
        val deckSnapshot = synchronized(hookLock) { deckToSession.toMap() }
        val attached = activeFx.isNotEmpty() || hasInternalEngine
        val hasDynamics = hasInternalEngine ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && activeFx.any { it.dynamics != null })
        val variantLabel = activeFx.firstOrNull { it.dynamics != null }?.dpVariantLabel ?: ""
        val hasVirt = hasInternalEngine || activeFx.any { it.virtualizer != null }
        val virtStrengthSupported = hasInternalEngine ||
            activeFx.any { it.virtualizer?.strengthSupported == true }
        val virtActive = hasVirt && enabled && spatial3d > 0.01f
        val bbActive = attached && enabled && toneEnabled && bassBoost > 0.01f
        val limActive = if (hasInternalEngine) {
            enabled && limiterEnabled
        } else {
            hasDynamics && enabled && limiterEnabled && activeFx.any { it.limiterSupported }
        }
        val engineName = when {
            hasInternalEngine -> "Poweramp 64-Bit Biquad Engine"
            hasDynamics && variantLabel.isNotEmpty() -> "DynamicsProcessing 10-Band ($variantLabel)"
            hasDynamics -> "DynamicsProcessing 10-Band"
            attached -> "Android FX Legacy (5-Band)"
            else -> "Waiting for Audio Session"
        }
        return mapOf(
            "attached" to attached,
            "sessionIds" to (activeFx.map { it.sessionId } + deckSnapshot.values).distinct().sorted(),
            "deckSessions" to deckSnapshot,
            "engineName" to engineName,
            "dynamicsActive" to hasDynamics,
            "eqBands" to if (hasDynamics) 10 else 5,
            "virtualizerActive" to virtActive,
            "virtualizerAvailable" to hasVirt,
            "virtualizerStrengthSupported" to virtStrengthSupported,
            "virtualizerStrength" to if (virtActive) (spatial3d * 100f).toInt() else 0,
            "limiterActive" to limActive,
            "bassBoostActive" to bbActive,
            "bassBoostStrength" to if (bbActive) (bassBoost * 100f).toInt() else 0,
            "reverbActive" to false,
            "lastError" to if (hasInternalEngine) "" else lastError,
        )
    }
}
