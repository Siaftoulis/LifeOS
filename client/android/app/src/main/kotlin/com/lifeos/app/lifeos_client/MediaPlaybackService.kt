package com.lifeos.app.lifeos_client

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.content.ContextCompat

/**
 * Keeps the LifeOS process, CPU, and Wi-Fi radio awake while audio is actively
 * playing in the background or with the screen off, preventing Android/MIUI
 * Doze throttling, dropped chunks, and adaptive bitrate degradation.
 */
class MediaPlaybackService : Service() {
    companion object {
        const val ACTION_START_OR_UPDATE = "com.lifeos.app.MEDIA_SERVICE_UPDATE"
        const val ACTION_PAUSE = "com.lifeos.app.MEDIA_SERVICE_PAUSE"
        const val ACTION_STOP = "com.lifeos.app.MEDIA_SERVICE_STOP"

        @Volatile
        var pendingNotification: Notification? = null

        @Volatile
        var isForegroundRunning: Boolean = false

        fun startOrUpdate(context: Context, notification: Notification, isPlaying: Boolean) {
            pendingNotification = notification
            val intent = Intent(context, MediaPlaybackService::class.java).apply {
                action = if (isPlaying) ACTION_START_OR_UPDATE else ACTION_PAUSE
            }
            try {
                if (isPlaying) {
                    ContextCompat.startForegroundService(context, intent)
                } else if (isForegroundRunning) {
                    context.startService(intent)
                }
            } catch (e: Throwable) {
                android.util.Log.w("MediaPlaybackService", "Unable to start/update service: ${e.message}")
            }
        }

        fun stop(context: Context) {
            pendingNotification = null
            if (!isForegroundRunning) return
            try {
                context.stopService(Intent(context, MediaPlaybackService::class.java))
            } catch (_: Throwable) {}
        }
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private fun acquirePlaybackLocks() {
        runCatching {
            if (wakeLock == null) {
                val pm = applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
                wakeLock = pm?.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "LifeOS:MediaPlaybackWakeLock",
                )?.apply {
                    setReferenceCounted(false)
                }
            }
            if (wakeLock?.isHeld == false) {
                // Bounded safety timeout (4h) refreshed on track/play state updates
                wakeLock?.acquire(4 * 60 * 60 * 1000L)
            }
        }.onFailure {
            android.util.Log.w("MediaPlaybackService", "WakeLock acquire note: ${it.message}")
        }

        runCatching {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm?.createWifiLock(mode, "LifeOS:MediaPlaybackWifiLock")?.apply {
                    setReferenceCounted(false)
                }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
            }
        }.onFailure {
            android.util.Log.w("MediaPlaybackService", "WifiLock acquire note: ${it.message}")
        }
    }

    private fun releasePlaybackLocks() {
        runCatching {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        }
        runCatching {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                releasePlaybackLocks()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                isForegroundRunning = false
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_PAUSE -> {
                releasePlaybackLocks()
                if (isForegroundRunning) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        stopForeground(STOP_FOREGROUND_DETACH)
                    } else {
                        @Suppress("DEPRECATION")
                        stopForeground(false)
                    }
                    isForegroundRunning = false
                }
                return START_NOT_STICKY
            }
            ACTION_START_OR_UPDATE, null -> {
                acquirePlaybackLocks()
                val notification = pendingNotification
                if (notification != null) {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            startForeground(
                                MediaNotificationManager.NOTIFICATION_ID,
                                notification,
                                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                            )
                        } else {
                            startForeground(MediaNotificationManager.NOTIFICATION_ID, notification)
                        }
                        isForegroundRunning = true
                    } catch (e: Throwable) {
                        android.util.Log.w("MediaPlaybackService", "startForeground failed: ${e.message}")
                    }
                }
                return START_STICKY
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releasePlaybackLocks()
        isForegroundRunning = false
        super.onDestroy()
    }
}
