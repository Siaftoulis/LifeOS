package com.lifeos.app.lifeos_client

import android.media.audiofx.BassBoost
import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.Virtualizer
import android.os.Build
import android.util.Log
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs

/**
 * Hardware/OS-accelerated per-session Android AudioFX bridge wired to each
 * ExoPlayer deck's real audioSessionId:
 * - API 28+: DynamicsProcessing using VARIANT_FAVOR_TIME_RESOLUTION (clean
 *   low-latency processing without Xiaomi/HyperOS FFT static/crackle bugs),
 *   honoring explicit Preamp gain (only pulling back when Auto Preamp is ON),
 *   Poweramp-style musical 10-band float PreEQ with punchy Bass/Treble shelves,
 *   3-band DJ Isolator PostEQ (enabled ONLY during active Automix blends), and
 *   a transparent peak Limiter (6:1, 4ms attack, 100ms release, -0.5 dBFS).
 * - Legacy fallback (API 26–27 or devices without DynamicsProcessing):
 *   AndroidEqualizer (5-band) + BassBoost.
 *
 * Returns honest live runtime telemetry so Flutter can reflect real FX state.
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
        private const val MAX_VIRTUALIZER_STRENGTH = 650f
    }

    private class SessionEffects(
        val sessionId: Int,
        var dynamics: Any? = null, // DynamicsProcessing on API 28+
        var virtualizer: Virtualizer? = null,
        var bassBoost: BassBoost? = null, // Only used when DynamicsProcessing is unavailable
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
        var lastBbEnabled: Boolean? = null,
        var lastBbStrength: Int = -1,
        var hasPostEq: Boolean = false,
        var limiterSupported: Boolean = false,
    )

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
                        val mapped = deckToSession.remove(deckKey)
                        if (mapped != null && !deckToSession.containsValue(mapped)) {
                            releaseSessionEffects(mapped)
                        }
                    } else if (sessionId > 0) {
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
                    sessions.values.toList().forEach { applyToSession(it) }
                    result.success(buildStatus())
                }
                "setDeckIsolator" -> {
                    val deckKey = call.argument<String>("deckKey") ?: ""
                    val sessionIdArg = call.argument<Int>("sessionId") ?: 0
                    val low = (call.argument<Number>("lowDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val mid = (call.argument<Number>("midDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val high = (call.argument<Number>("highDb")?.toFloat() ?: 0f).coerceIn(-30f, 0f)
                    val sid = if (sessionIdArg > 0) sessionIdArg else (deckToSession[deckKey] ?: 0)
                    if (sid > 0) {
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
                    result.success(true)
                }
                "clearIsolators" -> {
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
        val prevSid = deckToSession[deckKey]
        if (prevSid != null && prevSid != sessionId && !deckToSession.filterKeys { it != deckKey }.containsValue(prevSid)) {
            releaseSessionEffects(prevSid)
        }
        deckToSession[deckKey] = sessionId

        var fx = sessions[sessionId]
        if (fx == null) {
            fx = SessionEffects(sessionId)
            sessions[sessionId] = fx
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx.dynamics == null) {
            createDynamicsProcessingApi28(sessionId, fx)
        }

        // Only attach legacy Q15 BassBoost when DynamicsProcessing is unavailable.
        // Running BassBoost in series with DynamicsProcessing double-boosts sub-bass
        // and causes crackling/static distortion on Xiaomi/Qualcomm/MediaTek devices.
        val hasDynamics = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx.dynamics != null
        if (hasDynamics) {
            fx.bassBoost?.let {
                runCatching { it.setEnabled(false) }
                runCatching { it.release() }
            }
            fx.bassBoost = null
            fx.lastBbEnabled = null
            fx.lastBbStrength = -1
        } else if (fx.bassBoost == null) {
            fx.bassBoost = try {
                BassBoost(0, sessionId)
            } catch (t: Throwable) {
                Log.w(TAG, "BassBoost unavailable on session $sessionId: ${t.message}")
                null
            }
        }

        if (fx.virtualizer == null) {
            // Do not call forceVirtualizationMode(AUTO) — on several MIUI/HyperOS
            // devices it forces a broken speaker spatializer that outputs static.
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

    @RequiresApi(Build.VERSION_CODES.P)
    private fun createDynamicsProcessingApi28(sessionId: Int, fx: SessionEffects) {
        // Try time-domain first (low-latency on MIUI/HyperOS), then fall back to
        // frequency-domain (universally supported across AOSP/AIDL AudioFX HALs),
        // and finally without PostEQ if a vendor HAL rejects 3-band PostEQ.
        val attempts = listOf(
            Pair(DynamicsProcessing.VARIANT_FAVOR_TIME_RESOLUTION, true),
            Pair(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, true),
            Pair(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, false),
        )
        var lastErrMsg = ""
        for ((variant, includePostEq) in attempts) {
            val dp = tryInitDynamicsVariant(sessionId, variant, includePostEq)
            if (dp != null) {
                fx.dynamics = dp
                fx.hasPostEq = includePostEq
                fx.limiterSupported = true
                fx.lastDpEnabled = false
                fx.lastPreEqEnabled = false
                fx.lastPostEqEnabled = false
                fx.lastLimiterEnabled = false
                fx.lastInputGainDb = 0f
                lastError = ""
                Log.i(TAG, "DynamicsProcessing active on session=$sessionId (variant=$variant, postEq=$includePostEq)")
                return
            } else {
                lastErrMsg = lastError
            }
        }
        fx.dynamics = null
        fx.hasPostEq = false
        fx.limiterSupported = false
        if (lastErrMsg.isNotEmpty()) {
            lastError = lastErrMsg
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun tryInitDynamicsVariant(
        sessionId: Int,
        variant: Int,
        includePostEq: Boolean,
    ): DynamicsProcessing? {
        var dp: DynamicsProcessing? = null
        return try {
            val builder = DynamicsProcessing.Config.Builder(
                variant,
                2,
                true, 10,
                false, 0,
                includePostEq, if (includePostEq) 3 else 0,
                true
            )

            val preEq = DynamicsProcessing.Eq(true, false, 10)
            for (i in 0 until 10) {
                preEq.getBand(i).cutoffFrequency = PRE_EQ_CUTOFFS[i]
                preEq.getBand(i).setEnabled(true)
                preEq.getBand(i).gain = 0f
            }
            builder.setPreEqAllChannelsTo(preEq)

            if (includePostEq) {
                val postEq = DynamicsProcessing.Eq(true, false, 3)
                for (i in 0 until 3) {
                    postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                    postEq.getBand(i).setEnabled(true)
                    postEq.getBand(i).gain = 0f
                }
                builder.setPostEqAllChannelsTo(postEq)
            }

            // Poweramp-style transparent peak limiter: keeps full loudness while
            // catching instantaneous peaks right below 0 dBFS to avoid crackle.
            val limiter = DynamicsProcessing.Limiter(
                true,
                false,
                0,
                4.0f,
                100.0f,
                6.0f,
                -0.5f,
                0.0f
            )
            builder.setLimiterAllChannelsTo(limiter)
            builder.setInputGainAllChannelsTo(0f)

            dp = DynamicsProcessing(0, sessionId, builder.build())
            dp.setEnabled(false)
            dp
        } catch (t: Throwable) {
            runCatching { dp?.release() }
            val mode = if (variant == DynamicsProcessing.VARIANT_FAVOR_TIME_RESOLUTION) "time" else "freq"
            lastError = "DynamicsProcessing ($mode, postEq=$includePostEq): ${t.message ?: t.javaClass.simpleName}"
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
        val hasDynamics = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && fx.dynamics != null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && hasDynamics) {
            applyDynamicsApi28(fx)
        }

        // Gentle 3D Spatial soundstage via Android Virtualizer (capped to avoid phase static).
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

        // Legacy BassBoost only on devices without DynamicsProcessing.
        if (!hasDynamics) {
            fx.bassBoost?.let { bb ->
                try {
                    val active = enabled && toneEnabled && bassBoost > 0.01f
                    val strength = if (active) {
                        (bassBoost * 500f).toInt().coerceIn(0, 1000)
                    } else {
                        0
                    }
                    if (active && bb.strengthSupported && fx.lastBbStrength != strength) {
                        bb.setStrength(strength.toShort())
                        fx.lastBbStrength = strength
                    }
                    if (fx.lastBbEnabled != active) {
                        bb.setEnabled(active)
                        fx.lastBbEnabled = active
                    }
                } catch (t: Throwable) {
                    Log.w(TAG, "BassBoost apply error: ${t.message}")
                    if (isDeadEffectError(t)) {
                        runCatching { bb.release() }
                        fx.bassBoost = null
                        fx.lastBbEnabled = null
                        fx.lastBbStrength = -1
                    }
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

            if (fx.lastDpEnabled != shouldEnable) {
                dp.setEnabled(shouldEnable)
                fx.lastDpEnabled = shouldEnable
            }
            if (!shouldEnable) return

            // Poweramp-style musical Bass & Treble shelves inside float PreEQ
            // (deep punchy low-end + crisp airy highs with zero Q15 BassBoost crackle).
            val bassDb = if (enabled && toneEnabled) bassBoost * 10.5f else 0f
            val trebleDb = if (enabled && toneEnabled) trebleBoost * 10.5f else 0f
            val targetGains = FloatArray(10)
            for (i in 0 until 10) {
                val raw = if (enabled) bands[i] else 0f
                val toneOffset = when (i) {
                    0 -> bassDb          // 31.25 Hz sub punch
                    1 -> bassDb          // 62.5 Hz chest kick
                    2 -> bassDb * 0.62f  // 125 Hz warm body
                    3 -> bassDb * 0.20f  // 250 Hz subtle fullness
                    7 -> trebleDb * 0.25f // 4 kHz presence
                    8 -> trebleDb * 0.72f // 8 kHz crispness
                    9 -> trebleDb         // 16 kHz air/sparkle
                    else -> 0f
                }
                targetGains[i] = (raw + toneOffset).coerceIn(MIN_BAND_GAIN_DB, MAX_BAND_GAIN_DB)
            }

            // Honor exact Preamp value sent from Dart (Dart's effectivePreamp already
            // pulls back when the user explicitly turns ON Auto Preamp). Do NOT
            // silently duck overall volume when Bass/Treble/EQ bands are raised.
            val targetInputGain = if (enabled) preampDb.coerceIn(-15f, 12f) else 0f
            if (fx.lastInputGainDb.isNaN() || abs(fx.lastInputGainDb - targetInputGain) >= 0.05f) {
                dp.setInputGainAllChannelsTo(targetInputGain)
                fx.lastInputGainDb = targetInputGain
            }

            // Update only changed PreEQ bands individually instead of rebuilding/swapping
            // the whole Eq struct on every slider tick (prevents audio buffer underruns).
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
                        4.0f,
                        100.0f,
                        6.0f,
                        -0.5f,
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
        } catch (t: Throwable) {
            lastError = "DynamicsProcessing apply: ${t.message ?: t.javaClass.simpleName}"
            Log.w(TAG, lastError)
            if (isDeadEffectError(t)) {
                runCatching { dp.release() }
                fx.dynamics = null
                fx.hasPostEq = false
                fx.limiterSupported = false
                fx.lastDpEnabled = null
                fx.lastPreEqEnabled = null
                fx.lastPostEqEnabled = null
                fx.lastLimiterEnabled = null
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
            if (fx.lastDpEnabled != shouldDpEnable) {
                dp.setEnabled(shouldDpEnable)
                fx.lastDpEnabled = shouldDpEnable
            }
            if (!hasIso && fx.lastPostEqEnabled == false) return
            val postEq = DynamicsProcessing.Eq(true, hasIso, 3)
            val gains = floatArrayOf(fx.lowDb, fx.midDb, fx.highDb)
            for (i in 0 until 3) {
                postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                postEq.getBand(i).setEnabled(true)
                postEq.getBand(i).gain = gains[i].coerceIn(-30f, 0f)
            }
            dp.setPostEqAllChannelsTo(postEq)
            fx.lastPostEqEnabled = hasIso
        } catch (t: Throwable) {
            Log.w(TAG, "PostEQ isolator error: ${t.message}")
            if (isDeadEffectError(t)) {
                runCatching { dp.release() }
                fx.dynamics = null
                fx.hasPostEq = false
                fx.limiterSupported = false
            }
        }
    }

    private fun releaseSessionEffects(sessionId: Int) {
        val fx = sessions.remove(sessionId) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            runCatching { (fx.dynamics as? DynamicsProcessing)?.release() }
        }
        runCatching { fx.virtualizer?.release() }
        runCatching { fx.bassBoost?.release() }
    }

    fun releaseAll() {
        val ids = sessions.keys.toList()
        ids.forEach { releaseSessionEffects(it) }
        deckToSession.clear()
    }

    private fun buildStatus(): Map<String, Any> {
        val activeFx = sessions.values.toList()
        val hasDynamics = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            activeFx.any { it.dynamics != null }
        val hasVirt = activeFx.any { it.virtualizer != null }
        val virtStrengthSupported = activeFx.any { it.virtualizer?.strengthSupported == true }
        val virtActive = hasVirt && enabled && spatial3d > 0.01f
        val hasBb = activeFx.any { it.bassBoost != null }
        val bbActive = if (hasDynamics) {
            enabled && toneEnabled && bassBoost > 0.01f
        } else {
            hasBb && enabled && toneEnabled && bassBoost > 0.01f
        }
        val limActive = hasDynamics && enabled && limiterEnabled && activeFx.any { it.limiterSupported }
        val engineName = when {
            hasDynamics -> "DynamicsProcessing 10-Band"
            activeFx.isNotEmpty() -> "Android FX Legacy (5-Band)"
            else -> "Waiting for Audio Session"
        }
        return mapOf(
            "attached" to activeFx.isNotEmpty(),
            "sessionIds" to activeFx.map { it.sessionId }.sorted(),
            "deckSessions" to deckToSession.toMap(),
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
            "lastError" to lastError,
        )
    }
}
