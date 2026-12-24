package com.lifeos.app.lifeos_client

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat

/**
 * Keeps the LifeOS process alive while audio is actively playing in the background,
 * preventing Android from stopping playback on app exit or memory pressure.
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

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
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
        isForegroundRunning = false
        super.onDestroy()
    }
}
