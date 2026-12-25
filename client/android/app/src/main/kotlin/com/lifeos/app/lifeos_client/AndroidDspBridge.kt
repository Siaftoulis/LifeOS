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

/**
 * Hardware/OS-accelerated per-session Android AudioFX bridge wired to each
 * ExoPlayer deck's real audioSessionId:
 * - API 28+: DynamicsProcessing (Preamp InputGain, 10-band PreEQ, 3-band DJ
 *   Isolator PostEQ for smooth Automix bass-swap, linked stereo brickwall Limiter)
 * - API 26+: Virtualizer (true 3D soundstage) & BassBoost (hardware low-end punch)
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
    }

    private class SessionEffects(
        val sessionId: Int,
        var dynamics: Any? = null, // DynamicsProcessing on API 28+
        var virtualizer: Virtualizer? = null,
        var bassBoost: BassBoost? = null,
        var lowDb: Float = 0f,
        var midDb: Float = 0f,
        var highDb: Float = 0f,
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
                        preampDb = it.toFloat().coerceIn(-24f, 12f)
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
                            if (raw is Number) raw.toFloat().coerceIn(-15f, 15f) else 0f
                        }
                    }
                    sessions.values.forEach { applyToSession(it) }
                    result.success(buildStatus())
                }
                "setDeckIsolator" -> {
                    val deckKey = call.argument<String>("deckKey") ?: ""
                    val sessionIdArg = call.argument<Int>("sessionId") ?: 0
                    val low = (call.argument<Number>("lowDb")?.toFloat() ?: 0f).coerceIn(-30f, 6f)
                    val mid = (call.argument<Number>("midDb")?.toFloat() ?: 0f).coerceIn(-30f, 6f)
                    val high = (call.argument<Number>("highDb")?.toFloat() ?: 0f).coerceIn(-30f, 6f)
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
                    sessions.values.forEach { fx ->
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
            fx.dynamics = createDynamicsProcessingApi28(sessionId)
        }

        if (fx.virtualizer == null) {
            fx.virtualizer = try {
                Virtualizer(0, sessionId).apply {
                    runCatching {
                        forceVirtualizationMode(Virtualizer.VIRTUALIZATION_MODE_AUTO)
                    }
                }
            } catch (t: Throwable) {
                lastError = "Virtualizer: ${t.message ?: t.javaClass.simpleName}"
                Log.w(TAG, lastError)
                null
            }
        }

        if (fx.bassBoost == null) {
            fx.bassBoost = try {
                BassBoost(0, sessionId)
            } catch (t: Throwable) {
                Log.w(TAG, "BassBoost unavailable on session $sessionId: ${t.message}")
                null
            }
        }

        applyToSession(fx)
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun createDynamicsProcessingApi28(sessionId: Int): DynamicsProcessing? {
        return try {
            val builder = DynamicsProcessing.Config.Builder(
                DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                2,
                true, 10,
                false, 0,
                true, 3,
                true
            )
            val dp = DynamicsProcessing(0, sessionId, builder.build())

            val preEq = DynamicsProcessing.Eq(true, true, 10)
            for (i in 0 until 10) {
                preEq.getBand(i).cutoffFrequency = PRE_EQ_CUTOFFS[i]
                preEq.getBand(i).setEnabled(true)
                preEq.getBand(i).gain = 0f
            }
            dp.setPreEqAllChannelsTo(preEq)

            val postEq = DynamicsProcessing.Eq(true, true, 3)
            for (i in 0 until 3) {
                postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                postEq.getBand(i).setEnabled(true)
                postEq.getBand(i).gain = 0f
            }
            dp.setPostEqAllChannelsTo(postEq)

            val limiter = DynamicsProcessing.Limiter(
                true,
                limiterEnabled,
                0,
                2.0f,
                60.0f,
                10.0f,
                -1.5f,
                0.0f
            )
            dp.setLimiterAllChannelsTo(limiter)
            dp.setEnabled(true)
            dp
        } catch (t: Throwable) {
            lastError = "DynamicsProcessing: ${t.message ?: t.javaClass.simpleName}"
            Log.w(TAG, lastError)
            null
        }
    }

    private fun applyToSession(fx: SessionEffects) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            applyDynamicsApi28(fx)
        }

        // True 3D Spatial Soundstage via Android hardware Virtualizer
        fx.virtualizer?.let { virt ->
            try {
                val active = enabled && spatial3d > 0.01f
                if (active && virt.strengthSupported) {
                    val strength = (spatial3d * 1000f).toInt().coerceIn(0, 1000).toShort()
                    virt.setStrength(strength)
                }
                virt.setEnabled(active)
            } catch (t: Throwable) {
                Log.w(TAG, "Virtualizer apply error: ${t.message}")
            }
        }

        // Hardware BassBoost punch synced with Tone knob
        fx.bassBoost?.let { bb ->
            try {
                val active = enabled && toneEnabled && bassBoost > 0.01f
                if (active && bb.strengthSupported) {
                    val strength = (bassBoost * 650f).toInt().coerceIn(0, 1000).toShort()
                    bb.setStrength(strength)
                }
                bb.setEnabled(active)
            } catch (t: Throwable) {
                Log.w(TAG, "BassBoost apply error: ${t.message}")
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun applyDynamicsApi28(fx: SessionEffects) {
        val dp = fx.dynamics as? DynamicsProcessing ?: return
        try {
            val hasIso = fx.lowDb <= -0.1f || fx.lowDb >= 0.1f ||
                fx.midDb <= -0.1f || fx.midDb >= 0.1f ||
                fx.highDb <= -0.1f || fx.highDb >= 0.1f
            val shouldEnable = enabled || hasIso
            dp.setEnabled(shouldEnable)
            if (!shouldEnable) return

            dp.setInputGainAllChannelsTo(if (enabled) preampDb else 0f)

            val bassDb = if (enabled && toneEnabled) bassBoost * 6.5f else 0f
            val trebleDb = if (enabled && toneEnabled) trebleBoost * 7.5f else 0f

            // Subtle stereo presence compensation paired with Virtualizer on 3D knob
            val airWidthDb = if (enabled && spatial3d > 0.01f) spatial3d * 2.2f else 0f

            val preEq = DynamicsProcessing.Eq(true, enabled, 10)
            for (i in 0 until 10) {
                val raw = if (enabled) bands[i] else 0f
                val toneOffset = when (i) {
                    0 -> bassDb
                    1 -> bassDb * 0.72f
                    2 -> bassDb * 0.30f
                    7 -> trebleDb * 0.35f
                    8 -> trebleDb * 0.75f + airWidthDb * 0.65f
                    9 -> trebleDb + airWidthDb
                    else -> 0f
                }
                preEq.getBand(i).cutoffFrequency = PRE_EQ_CUTOFFS[i]
                preEq.getBand(i).setEnabled(true)
                preEq.getBand(i).gain = (raw + toneOffset).coerceIn(-18f, 18f)
            }
            dp.setPreEqAllChannelsTo(preEq)

            val limiter = DynamicsProcessing.Limiter(
                true,
                enabled && limiterEnabled,
                0,
                2.0f,
                60.0f,
                10.0f,
                -1.5f,
                0.0f
            )
            dp.setLimiterAllChannelsTo(limiter)

            applyIsolatorApi28(fx)
        } catch (t: Throwable) {
            lastError = "DynamicsProcessing apply: ${t.message ?: t.javaClass.simpleName}"
            Log.w(TAG, lastError)
        }
    }

    @RequiresApi(Build.VERSION_CODES.P)
    private fun applyIsolatorApi28(fx: SessionEffects) {
        val dp = fx.dynamics as? DynamicsProcessing ?: return
        try {
            val hasIso = kotlin.math.abs(fx.lowDb) >= 0.05f ||
                kotlin.math.abs(fx.midDb) >= 0.05f ||
                kotlin.math.abs(fx.highDb) >= 0.05f
            if (hasIso && !dp.enabled) {
                dp.setEnabled(true)
            }
            val postEq = DynamicsProcessing.Eq(true, hasIso, 3)
            val gains = floatArrayOf(fx.lowDb, fx.midDb, fx.highDb)
            for (i in 0 until 3) {
                postEq.getBand(i).cutoffFrequency = ISOLATOR_CUTOFFS[i]
                postEq.getBand(i).setEnabled(true)
                postEq.getBand(i).gain = gains[i].coerceIn(-30f, 6f)
            }
            dp.setPostEqAllChannelsTo(postEq)
        } catch (t: Throwable) {
            Log.w(TAG, "PostEQ isolator error: ${t.message}")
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
        val bbActive = hasBb && enabled && toneEnabled && bassBoost > 0.01f
        val limActive = hasDynamics && enabled && limiterEnabled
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
