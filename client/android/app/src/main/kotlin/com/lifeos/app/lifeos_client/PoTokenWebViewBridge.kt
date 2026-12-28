package com.lifeos.app.lifeos_client

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.net.Uri
import android.net.http.SslError
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.Instant
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Ephemeral, sandboxed Android WebView bridge for minting YouTube BotGuard GVS PO Tokens
 * when the Go daemon's `bgutil-pot` provider is unreachable (e.g., off-Tailnet).
 *
 * Security & lifecycle invariants:
 * - NO `evalCipher`, NO custom `base.js` decipherer, NO generic JS eval API.
 * - Single `@JavascriptInterface` method (`report(sessionId, payloadJson)`) guarded by a
 *   per-request SecureRandom nonce compared in constant time.
 * - Strict HTTPS host allowlist enforced in both CSP and `shouldInterceptRequest`.
 * - Top-level navigations, file/content access, DOM storage, mixed content, images,
 *   third-party cookies, and multi-window popups are all disabled.
 * - At most one WebView exists at a time; it is immediately detached and `destroy()`-ed
 *   on success, error, timeout, Activity teardown, or `onRenderProcessGone`.
 * - Attaches as an invisible 1x1 view only when a resumed Activity is live and the caller
 *   flags `isForegroundActivity = true`; otherwise creates a headless `applicationContext`
 *   WebView bounded by the caller's shorter timeout (typically 4s).
 * - Never logs raw `poToken` or `visitorData` values.
 */
class PoTokenWebViewBridge : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.lifeos.app/youtube_attestation"
        private const val TAG = "PoTokenWebViewBridge"
        private const val JS_BRIDGE_NAME = "LifeOSPotBridge"

        private const val YT_BASE_URL = "https://www.youtube.com"
        private const val SW_DATA_URL = "$YT_BASE_URL/sw.js_data"
        private const val ATT_GET_URL = "$YT_BASE_URL/youtubei/v1/att/get?prettyPrint=false"
        private const val GENERATE_IT_URL = "$YT_BASE_URL/api/jnn/v1/GenerateIT"
        private const val BOTGUARD_REQUEST_KEY = "O43z0dpjhgX20SCx4KAo"
        private const val GOOG_API_KEY = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"
        private const val INNERTUBE_WEB_VERSION = "2.20260909.01.00"

        private const val MIN_TIMEOUT_MS = 1500L
        private const val MAX_TIMEOUT_MS = 15000L
        private const val DEFAULT_FOREGROUND_TIMEOUT_MS = 8000L
        private const val DEFAULT_HEADLESS_TIMEOUT_MS = 4000L
        private const val MIN_WEBVIEW_BUDGET_MS = 600L
        private const val MAX_PENDING_QUEUE = 4

        private const val MAX_SW_DATA_BYTES = 512 * 1024
        private const val MAX_ATT_BYTES = 256 * 1024
        private const val MAX_CONTENT_BINDING_LEN = 512
        private const val MAX_PO_TOKEN_LEN = 4096
        private const val MIN_TTL_SECS = 600L
        private const val MAX_TTL_SECS = 21600L
        private const val DEFAULT_TTL_SECS = 14400L

        private const val FALLBACK_USER_AGENT =
            "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

        private val VISITOR_REGEX = Regex("\"(Cg[A-Za-z0-9%_\\-]{20,})\"")
        private val GLOBAL_NAME_REGEX = Regex("^[A-Za-z_\$][A-Za-z0-9_\$]{0,63}\$")
        private val ALLOWED_CLIENTS = setOf("WEB_REMIX", "MWEB", "WEB")
        private val ALLOWED_SCRIPT_HOSTS = setOf(
            "www.google.com",
            "www.gstatic.com",
            "www.youtube.com"
        )
        private val ALLOWED_WEBVIEW_HOSTS = setOf(
            "www.youtube.com",
            "m.youtube.com",
            "music.youtube.com",
            "www.google.com",
            "www.gstatic.com",
            "jnn-pa.googleapis.com"
        )
    }

    private data class ChallengeData(
        val interpreterUrl: String,
        val program: String,
        val globalName: String,
        val visitorData: String
    )

    private class MintSession(
        val nonce: String,
        val requestedContentBinding: String,
        val clientType: String,
        val isForegroundRequested: Boolean,
        val initialVisitorData: String,
        val deadlineElapsedMs: Long,
        val result: MethodChannel.Result
    ) {
        val completed = AtomicBoolean(false)
        var resolvedVisitorData: String = initialVisitorData
        var resolvedContentBinding: String = requestedContentBinding
        var webView: WebView? = null
        var attachedToActivity: Boolean = false
        var timeoutRunnable: Runnable? = null

        fun isCancelled(): Boolean = completed.get() || SystemClock.elapsedRealtime() >= deadlineElapsedMs
        fun remainingMs(): Long = (deadlineElapsedMs - SystemClock.elapsedRealtime()).coerceAtLeast(0L)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val secureRandom = SecureRandom()
    private val networkExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "lifeos-pot-fetch").apply { isDaemon = true }
    }
    private val pendingQueue = ArrayDeque<MintSession>()

    @Volatile
    private var appContext: Context? = null
    @Volatile
    private var activityRef: WeakReference<Activity>? = null
    @Volatile
    private var isActivityResumed: Boolean = false
    @Volatile
    private var cachedUserAgent: String? = null
    @Volatile
    private var activeSession: MintSession? = null

    private var channel: MethodChannel? = null

    fun register(messenger: BinaryMessenger, context: Context) {
        appContext = context.applicationContext
        channel?.setMethodCallHandler(null)
        val mc = MethodChannel(messenger, CHANNEL)
        mc.setMethodCallHandler(this)
        channel = mc
        runOnMain { resolveUserAgent() }
    }

    fun attachActivity(activity: Activity) {
        appContext = activity.applicationContext
        activityRef = WeakReference(activity)
    }

    fun onActivityResumed(activity: Activity) {
        activityRef = WeakReference(activity)
        isActivityResumed = true
    }

    fun onActivityPaused(activity: Activity) {
        val current = activityRef?.get()
        if (current == null || current === activity) {
            isActivityResumed = false
        }
    }

    fun detachActivity(activity: Activity) {
        val current = activityRef?.get()
        if (current === activity) {
            isActivityResumed = false
            activityRef = null
            // Destroy any WebView attached to the dying Activity immediately to avoid WindowLeaked.
            val active = activeSession
            if (active != null && active.attachedToActivity) {
                finishSession(active, null, "activity_destroyed")
            }
        }
    }

    fun release() {
        channel?.setMethodCallHandler(null)
        channel = null
        isActivityResumed = false
        activityRef = null
        runCatching { networkExecutor.shutdownNow() }
        runOnMain {
            while (pendingQueue.isNotEmpty()) {
                val queued = pendingQueue.pollFirst() ?: continue
                if (queued.completed.compareAndSet(false, true)) {
                    runCatching { queued.result.success(null) }
                }
            }
            activeSession?.let { finishSession(it, null, "bridge_released") }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "mintPoToken" -> handleMintPoToken(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleMintPoToken(call: MethodCall, result: MethodChannel.Result) {
        val rawBinding = (call.argument<String>("contentBinding") ?: "").trim()
        val rawClient = (call.argument<String>("clientType") ?: "WEB_REMIX").trim().uppercase()
        val clientType = if (rawClient in ALLOWED_CLIENTS) rawClient else "WEB_REMIX"
        val isFg = call.argument<Boolean>("isForegroundActivity") ?: false
        val defaultTimeout = if (isFg) DEFAULT_FOREGROUND_TIMEOUT_MS else DEFAULT_HEADLESS_TIMEOUT_MS
        val rawTimeoutMs = (call.argument<Number>("timeoutMs"))?.toLong() ?: defaultTimeout
        val timeoutMs = rawTimeoutMs.coerceIn(MIN_TIMEOUT_MS, MAX_TIMEOUT_MS)
        val rawVisitor = (call.argument<String>("visitorData") ?: "").trim()

        if (rawBinding.length > MAX_CONTENT_BINDING_LEN) {
            result.success(null)
            return
        }
        if (appContext == null) {
            result.success(null)
            return
        }

        val session = MintSession(
            nonce = generateNonce(),
            requestedContentBinding = rawBinding,
            clientType = clientType,
            isForegroundRequested = isFg,
            initialVisitorData = rawVisitor,
            deadlineElapsedMs = SystemClock.elapsedRealtime() + timeoutMs,
            result = result
        )

        runOnMain {
            if (activeSession == null) {
                startSession(session)
            } else if (pendingQueue.size < MAX_PENDING_QUEUE) {
                pendingQueue.addLast(session)
            } else {
                Log.w(TAG, "WebView attestation queue full; returning null")
                session.completed.set(true)
                runCatching { session.result.success(null) }
            }
        }
    }

    private fun startSession(session: MintSession) {
        if (session.isCancelled()) {
            finishSession(session, null, "expired_before_start")
            return
        }
        activeSession = session
        val ua = resolveUserAgent()
        val remaining = session.remainingMs()

        val timeoutRunnable = Runnable {
            finishSession(session, null, "timeout")
        }
        session.timeoutRunnable = timeoutRunnable
        mainHandler.postDelayed(timeoutRunnable, remaining)

        try {
            networkExecutor.execute {
                try {
                    if (session.isCancelled()) return@execute
                    val challenge = fetchChallenge(session, ua)
                    if (challenge == null || session.isCancelled()) {
                        finishSession(session, null, "challenge_unavailable")
                        return@execute
                    }
                    val binding = if (session.requestedContentBinding.isNotEmpty()) {
                        session.requestedContentBinding
                    } else {
                        challenge.visitorData
                    }
                    if (binding.isEmpty() || binding.length > MAX_CONTENT_BINDING_LEN) {
                        finishSession(session, null, "empty_binding")
                        return@execute
                    }
                    session.resolvedVisitorData = challenge.visitorData
                    session.resolvedContentBinding = binding

                    runOnMain {
                        if (session.isCancelled() || activeSession !== session) {
                            finishSession(session, null, "cancelled_before_webview")
                            return@runOnMain
                        }
                        if (session.remainingMs() < MIN_WEBVIEW_BUDGET_MS) {
                            finishSession(session, null, "budget_exhausted")
                            return@runOnMain
                        }
                        launchWebView(session, challenge, binding, ua)
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Attestation fetch error: ${e.javaClass.simpleName}")
                    finishSession(session, null, "fetch_exception")
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Attestation executor rejected: ${e.javaClass.simpleName}")
            finishSession(session, null, "executor_rejected")
        }
    }

    private fun fetchChallenge(session: MintSession, userAgent: String): ChallengeData? {
        var visitor = session.initialVisitorData
        if (visitor.isEmpty()) {
            visitor = fetchVisitorData(session, userAgent) ?: ""
        }
        if (session.isCancelled()) return null

        val httpTimeout = session.remainingMs().coerceIn(500L, 2500L).toInt()
        val clientObj = JSONObject().apply {
            put("clientName", "WEB")
            put("clientVersion", INNERTUBE_WEB_VERSION)
            put("hl", "en")
            put("gl", "US")
            if (visitor.isNotEmpty()) {
                put("visitorData", visitor)
            }
        }
        val bodyBytes = JSONObject().apply {
            put("context", JSONObject().put("client", clientObj))
            put("engagementType", "ENGAGEMENT_TYPE_UNBOUND")
        }.toString().toByteArray(Charsets.UTF_8)

        var conn: HttpURLConnection? = null
        try {
            conn = (URL(ATT_GET_URL).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                doOutput = true
                connectTimeout = httpTimeout
                readTimeout = httpTimeout
                instanceFollowRedirects = false
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("User-Agent", userAgent)
                setRequestProperty("Origin", YT_BASE_URL)
                setRequestProperty("Referer", "$YT_BASE_URL/")
            }
            conn.outputStream.use { it.write(bodyBytes) }
            val code = conn.responseCode
            if (code !in 200..299) {
                Log.w(TAG, "att/get returned HTTP $code")
                return null
            }
            val raw = readBounded(conn, MAX_ATT_BYTES) ?: return null
            val root = JSONObject(raw)
            val bg = root.optJSONObject("bgChallenge") ?: return null
            val rawUrl = bg.optJSONObject("interpreterUrl")
                ?.optString("privateDoNotAccessOrElseTrustedResourceUrlWrappedValue", "")
                ?.trim()
                ?: ""
            val normalizedUrl = normalizeAndValidateScriptUrl(rawUrl) ?: return null
            val program = bg.optString("program", "").trim()
            val globalName = bg.optString("globalName", "").trim()
            if (program.isEmpty() || !GLOBAL_NAME_REGEX.matches(globalName)) {
                return null
            }
            val respVisitor = root.optJSONObject("responseContext")
                ?.optString("visitorData", "")
                ?.trim()
                .orEmpty()
            val effectiveVisitor = if (respVisitor.isNotEmpty()) respVisitor else visitor
            return ChallengeData(
                interpreterUrl = normalizedUrl,
                program = program,
                globalName = globalName,
                visitorData = effectiveVisitor
            )
        } catch (e: Exception) {
            Log.w(TAG, "att/get failed: ${e.javaClass.simpleName}")
            return null
        } finally {
            conn?.disconnect()
        }
    }

    private fun fetchVisitorData(session: MintSession, userAgent: String): String? {
        val httpTimeout = session.remainingMs().coerceIn(500L, 2000L).toInt()
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(SW_DATA_URL).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = httpTimeout
                readTimeout = httpTimeout
                instanceFollowRedirects = false
                setRequestProperty("User-Agent", userAgent)
            }
            if (conn.responseCode !in 200..299) return null
            val body = readBounded(conn, MAX_SW_DATA_BYTES) ?: return null
            VISITOR_REGEX.find(body)?.groupValues?.getOrNull(1)
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun normalizeAndValidateScriptUrl(raw: String): String? {
        if (raw.isEmpty()) return null
        val candidate = when {
            raw.startsWith("//") -> "https:$raw"
            raw.startsWith("https://") -> raw
            else -> return null
        }
        val uri = runCatching { Uri.parse(candidate) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase() ?: return null
        val path = uri.path ?: ""
        if (scheme != "https" || host !in ALLOWED_SCRIPT_HOSTS) return null
        if (!(path.startsWith("/js/") || path.startsWith("/s/"))) return null
        return candidate
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun launchWebView(
        session: MintSession,
        challenge: ChallengeData,
        contentBinding: String,
        userAgent: String
    ) {
        val ctx = appContext ?: run {
            finishSession(session, null, "no_app_context")
            return
        }
        val liveActivity = activityRef?.get()
        val attachedActivity = if (
            session.isForegroundRequested &&
            isActivityResumed &&
            liveActivity != null &&
            !liveActivity.isFinishing &&
            !liveActivity.isDestroyed
        ) {
            liveActivity
        } else {
            null
        }
        val webViewContext: Context = attachedActivity ?: ctx

        val webView = try {
            WebView(webViewContext)
        } catch (e: Exception) {
            Log.w(TAG, "WebView creation failed (attached=${attachedActivity != null}): ${e.javaClass.simpleName}")
            finishSession(session, null, "webview_create_failed")
            return
        }
        session.webView = webView

        try {
            webView.settings.apply {
                javaScriptEnabled = true
                domStorageEnabled = false
                allowFileAccess = false
                allowContentAccess = false
                @Suppress("DEPRECATION")
                allowFileAccessFromFileURLs = false
                @Suppress("DEPRECATION")
                allowUniversalAccessFromFileURLs = false
                mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                cacheMode = WebSettings.LOAD_NO_CACHE
                setSupportMultipleWindows(false)
                javaScriptCanOpenWindowsAutomatically = false
                blockNetworkImage = true
                loadsImagesAutomatically = false
                mediaPlaybackRequiresUserGesture = true
                userAgentString = userAgent
            }
            runCatching { CookieManager.getInstance().setAcceptThirdPartyCookies(webView, false) }

            webView.visibility = View.INVISIBLE
            webView.alpha = 0f
            webView.isFocusable = false
            webView.isFocusableInTouchMode = false
            webView.isClickable = false
            webView.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS

            webView.addJavascriptInterface(
                PotJsBridge { sessionId, payloadJson ->
                    if (!isValidNonce(session.nonce, sessionId)) {
                        Log.w(TAG, "Ignored JS callback with invalid session nonce")
                        return@PotJsBridge
                    }
                    handleJsReport(session, payloadJson)
                },
                JS_BRIDGE_NAME
            )

            webView.webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(
                    view: WebView?,
                    request: WebResourceRequest?
                ): Boolean = true

                override fun shouldInterceptRequest(
                    view: WebView?,
                    request: WebResourceRequest?
                ): WebResourceResponse? {
                    val uri = request?.url ?: return blockedResponse()
                    val scheme = uri.scheme?.lowercase() ?: return blockedResponse()
                    val host = uri.host?.lowercase() ?: return blockedResponse()
                    if (scheme != "https" || host !in ALLOWED_WEBVIEW_HOSTS) {
                        return blockedResponse()
                    }
                    return null
                }

                override fun onReceivedSslError(
                    view: WebView?,
                    handler: SslErrorHandler?,
                    error: SslError?
                ) {
                    handler?.cancel()
                    finishSession(session, null, "ssl_error")
                }

                override fun onReceivedError(
                    view: WebView?,
                    request: WebResourceRequest?,
                    error: WebResourceError?
                ) {
                    if (request?.isForMainFrame == true) {
                        finishSession(session, null, "mainframe_error")
                    }
                }

                override fun onRenderProcessGone(
                    view: WebView?,
                    detail: RenderProcessGoneDetail?
                ): Boolean {
                    Log.w(TAG, "WebView render process gone (didCrash=${detail?.didCrash()})")
                    finishSession(session, null, "render_process_gone")
                    return true
                }
            }

            if (attachedActivity != null) {
                val root = attachedActivity.findViewById<ViewGroup>(android.R.id.content)
                if (root != null) {
                    val params = FrameLayout.LayoutParams(1, 1)
                    root.addView(webView, params)
                    session.attachedToActivity = true
                }
            }

            val html = buildHarnessHtml(
                sessionId = session.nonce,
                interpreterUrl = challenge.interpreterUrl,
                program = challenge.program,
                globalName = challenge.globalName,
                contentBinding = contentBinding,
                timeoutMs = session.remainingMs().coerceAtLeast(MIN_WEBVIEW_BUDGET_MS)
            )
            webView.loadDataWithBaseURL(YT_BASE_URL, html, "text/html", "UTF-8", null)
        } catch (e: Exception) {
            Log.w(TAG, "WebView setup error: ${e.javaClass.simpleName}")
            finishSession(session, null, "webview_setup_failed")
        }
    }

    private fun handleJsReport(session: MintSession, payloadJson: String) {
        if (session.completed.get()) return
        val parsed = runCatching { JSONObject(payloadJson) }.getOrNull() ?: run {
            finishSession(session, null, "invalid_js_payload")
            return
        }
        val ok = parsed.optBoolean("ok", false)
        if (!ok) {
            val code = parsed.optString("error", "js_error").take(64)
            finishSession(session, null, code)
            return
        }
        val poToken = parsed.optString("poToken", "").trim()
        if (poToken.isEmpty() || poToken.length > MAX_PO_TOKEN_LEN) {
            finishSession(session, null, "invalid_po_token")
            return
        }
        val rawTtl = parsed.optLong("ttlSecs", DEFAULT_TTL_SECS)
        val ttlSecs = if (rawTtl > 0L) rawTtl.coerceIn(MIN_TTL_SECS, MAX_TTL_SECS) else DEFAULT_TTL_SECS
        val expiresAt = Instant.now().plusSeconds(ttlSecs).toString()

        val responseMap = hashMapOf<String, Any>(
            "poToken" to poToken,
            "visitorData" to session.resolvedVisitorData,
            "expiresAt" to expiresAt,
            "clientType" to session.clientType,
            "contentBinding" to session.resolvedContentBinding
        )
        finishSession(
            session,
            responseMap,
            "ok(attached=${session.attachedToActivity},len=${poToken.length},ttl=${ttlSecs}s)"
        )
    }

    private fun finishSession(
        session: MintSession,
        payload: Map<String, Any>?,
        reason: String
    ) {
        if (!session.completed.compareAndSet(false, true)) return
        runOnMain {
            session.timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
            session.timeoutRunnable = null

            val wv = session.webView
            session.webView = null
            if (wv != null) {
                destroyWebViewSafely(wv)
            }

            if (activeSession === session) {
                activeSession = null
            }

            if (payload != null) {
                Log.i(TAG, "PO Token minted via WebView: $reason")
            } else {
                Log.w(TAG, "PO Token WebView fallback returned null: $reason")
            }
            runCatching { session.result.success(payload) }

            startNextIfIdle()
        }
    }

    private fun startNextIfIdle() {
        while (activeSession == null && pendingQueue.isNotEmpty()) {
            val next = pendingQueue.pollFirst() ?: continue
            if (next.isCancelled()) {
                if (next.completed.compareAndSet(false, true)) {
                    runCatching { next.result.success(null) }
                }
                continue
            }
            startSession(next)
            break
        }
    }

    private fun destroyWebViewSafely(webView: WebView) {
        runCatching { webView.removeJavascriptInterface(JS_BRIDGE_NAME) }
        runCatching { webView.stopLoading() }
        runCatching {
            val parent = webView.parent
            if (parent is ViewGroup) {
                parent.removeView(webView)
            }
        }
        runCatching { webView.clearHistory() }
        runCatching { webView.removeAllViews() }
        runCatching { webView.onPause() }
        runCatching { webView.destroy() }
    }

    private fun buildHarnessHtml(
        sessionId: String,
        interpreterUrl: String,
        program: String,
        globalName: String,
        contentBinding: String,
        timeoutMs: Long
    ): String {
        val qSession = quoteJs(sessionId)
        val qScriptUrl = quoteJs(interpreterUrl)
        val qProgram = quoteJs(program)
        val qGlobal = quoteJs(globalName)
        val qBinding = quoteJs(contentBinding)
        val qRequestKey = quoteJs(BOTGUARD_REQUEST_KEY)
        val qApiKey = quoteJs(GOOG_API_KEY)
        val qGenerateUrl = quoteJs(GENERATE_IT_URL)

        return """
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' https://www.google.com https://www.gstatic.com https://www.youtube.com; connect-src https://www.youtube.com https://jnn-pa.googleapis.com; img-src 'none'; media-src 'none'; frame-src 'none'; object-src 'none'; base-uri https://www.youtube.com;">
</head>
<body>
<script>
(function() {
  var SESSION_ID = $qSession;
  var SCRIPT_URL = $qScriptUrl;
  var PROGRAM = $qProgram;
  var GLOBAL_NAME = $qGlobal;
  var CONTENT_BINDING = $qBinding;
  var REQUEST_KEY = $qRequestKey;
  var API_KEY = $qApiKey;
  var GENERATE_URL = $qGenerateUrl;
  var TIMEOUT_MS = $timeoutMs;
  var sent = false;

  function report(obj) {
    if (sent) return;
    sent = true;
    try {
      window.$JS_BRIDGE_NAME.report(SESSION_ID, JSON.stringify(obj));
    } catch (_) {}
  }

  function base64ToU8(b64) {
    var norm = String(b64).replace(/-/g, '+').replace(/_/g, '/').replace(/\./g, '=');
    var bin = atob(norm);
    var out = new Uint8Array(bin.length);
    for (var i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }

  function u8ToWebsafeBase64(u8) {
    var bin = '';
    for (var i = 0; i < u8.length; i++) bin += String.fromCharCode(u8[i]);
    return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_');
  }

  var timer = setTimeout(function() { report({ ok: false, error: 'js_timeout' }); }, TIMEOUT_MS);

  function loadVmScript(url) {
    return new Promise(function(resolve, reject) {
      var s = document.createElement('script');
      s.src = url;
      s.async = true;
      s.onload = function() { resolve(); };
      s.onerror = function() { reject(new Error('vm_load_failed')); };
      document.head.appendChild(s);
    });
  }

  (async function() {
    try {
      await loadVmScript(SCRIPT_URL);
      var vm = window[GLOBAL_NAME];
      if (!vm || typeof vm.a !== 'function') {
        throw new Error('vm_missing');
      }

      var resolveAsyncSnap;
      var asyncSnapPromise = new Promise(function(resolve) {
        resolveAsyncSnap = resolve;
      });
      var vmSetupCallback = function(asyncSnapshotFunction) {
        resolveAsyncSnap(asyncSnapshotFunction);
      };
      var noop = function() {};
      var loggerFunctions = [noop, noop, noop, noop, noop];

      await vm.a(
        PROGRAM,
        vmSetupCallback,
        true,
        undefined,
        noop,
        [[], []],
        undefined,
        false,
        loggerFunctions
      );

      var asyncSnap = await asyncSnapPromise;
      if (typeof asyncSnap !== 'function') {
        throw new Error('snap_missing');
      }

      var webPoSignalOutput = [];
      var bgResponse = await new Promise(function(resolve, reject) {
        try {
          asyncSnap(
            function(resp) { resolve(resp); },
            [undefined, undefined, webPoSignalOutput, undefined]
          );
        } catch (err) {
          reject(err);
        }
      });

      var genResp = await fetch(GENERATE_URL, {
        method: 'POST',
        headers: {
          'content-type': 'application/json+protobuf',
          'x-goog-api-key': API_KEY,
          'x-user-agent': 'grpc-web-javascript/0.1'
        },
        body: JSON.stringify([REQUEST_KEY, bgResponse])
      });
      if (!genResp.ok) {
        throw new Error('gen_http_' + genResp.status);
      }

      var genJson = await genResp.json();
      var integrityToken = Array.isArray(genJson) ? genJson[0] : '';
      var ttlSecs = Array.isArray(genJson) && typeof genJson[1] === 'number' ? genJson[1] : $DEFAULT_TTL_SECS;
      var getMinter = webPoSignalOutput[0];
      if (!integrityToken || typeof getMinter !== 'function') {
        throw new Error('minter_missing');
      }

      var mintCallback = await getMinter(base64ToU8(integrityToken));
      if (typeof mintCallback !== 'function') {
        throw new Error('mint_cb_missing');
      }

      var tokenBytes = await mintCallback(new TextEncoder().encode(CONTENT_BINDING));
      if (!(tokenBytes instanceof Uint8Array) || tokenBytes.length === 0) {
        throw new Error('mint_empty');
      }

      clearTimeout(timer);
      report({
        ok: true,
        poToken: u8ToWebsafeBase64(tokenBytes),
        ttlSecs: ttlSecs
      });
    } catch (e) {
      clearTimeout(timer);
      var msg = (e && e.message) ? String(e.message).slice(0, 48) : 'js_exception';
      report({ ok: false, error: msg });
    }
  })();
})();
</script>
</body>
</html>
        """.trimIndent()
    }

    private fun quoteJs(value: String): String =
        JSONObject.quote(value)
            .replace("</", "<\\/")
            .replace("\u2028", "\\u2028")
            .replace("\u2029", "\\u2029")

    private fun resolveUserAgent(): String {
        cachedUserAgent?.let { return it }
        val ctx = appContext ?: return FALLBACK_USER_AGENT
        val resolved = runCatching { WebSettings.getDefaultUserAgent(ctx) }
            .getOrNull()
            ?.takeIf { it.isNotBlank() }
            ?: FALLBACK_USER_AGENT
        cachedUserAgent = resolved
        return resolved
    }

    private fun readBounded(conn: HttpURLConnection, maxBytes: Int): String? {
        val out = ByteArrayOutputStream()
        conn.inputStream.use { input ->
            val buf = ByteArray(8192)
            var total = 0
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n
                if (total > maxBytes) return null
                out.write(buf, 0, n)
            }
        }
        return out.toString(Charsets.UTF_8.name())
    }

    private fun blockedResponse(): WebResourceResponse =
        WebResourceResponse(
            "text/plain",
            "UTF-8",
            403,
            "Forbidden",
            emptyMap(),
            ByteArrayInputStream(ByteArray(0))
        )

    private fun generateNonce(): String {
        val bytes = ByteArray(16)
        secureRandom.nextBytes(bytes)
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(String.format("%02x", b))
        }
        return sb.toString()
    }

    private fun isValidNonce(expected: String, candidate: String): Boolean {
        val a = expected.toByteArray(Charsets.UTF_8)
        val b = candidate.toByteArray(Charsets.UTF_8)
        return a.isNotEmpty() && MessageDigest.isEqual(a, b)
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private class PotJsBridge(
        private val onReport: (sessionId: String, payloadJson: String) -> Unit
    ) {
        @JavascriptInterface
        fun report(sessionId: String, payloadJson: String) {
            onReport(sessionId, payloadJson)
        }
    }
}
