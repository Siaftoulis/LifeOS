package com.lifeos.app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.view.View
import android.widget.RemoteViews
import com.lifeos.app.lifeos_client.MainActivity
import com.lifeos.app.lifeos_client.MediaActionReceiver
import com.lifeos.app.lifeos_client.R
import java.io.File
import java.net.URL

class LifeOSWidgetProvider : AppWidgetProvider() {

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        when (intent.action) {
            ACTION_UPDATE_WIDGET -> {
                val title = intent.getStringExtra("track_title") ?: ""
                val artist = intent.getStringExtra("track_artist") ?: ""
                val thumbnail = intent.getStringExtra("thumbnail_url") ?: ""
                val isPlaying = intent.getBooleanExtra("is_playing", false)
                updateWidget(context, title, artist, thumbnail, isPlaying)
            }
            ACTION_CONFIG_CHANGED -> {
                refreshAllWidgets(context)
            }
        }
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val title = prefs.getString(KEY_TRACK_TITLE, "No track playing") ?: "No track playing"
        val artist = prefs.getString(KEY_TRACK_ARTIST, "Tap to open LifeOS") ?: "Tap to open LifeOS"
        val thumbnail = prefs.getString(KEY_THUMBNAIL_URL, "") ?: ""
        val isPlaying = prefs.getBoolean(KEY_IS_PLAYING, false)

        for (appWidgetId in ids) {
            renderWidget(context, manager, appWidgetId, title, artist, thumbnail, isPlaying)
        }
    }

    companion object {
        const val ACTION_PLAY_PAUSE = "com.lifeos.app.ACTION_PLAY_PAUSE"
        const val ACTION_NEXT = "com.lifeos.app.ACTION_NEXT"
        const val ACTION_PREV = "com.lifeos.app.ACTION_PREV"
        const val ACTION_LIKE = "com.lifeos.app.ACTION_LIKE"
        const val ACTION_UPDATE_WIDGET = "com.lifeos.app.UPDATE_WIDGET"
        const val ACTION_CONFIG_CHANGED = "com.lifeos.app.CONFIG_CHANGED"

        const val PREFS_NAME = "LifeOSWidgetPrefs"
        const val KEY_TRACK_TITLE = "track_title"
        const val KEY_TRACK_ARTIST = "track_artist"
        const val KEY_THUMBNAIL_URL = "thumbnail_url"
        const val KEY_IS_PLAYING = "is_playing"
        const val KEY_SHOW_ARTWORK = "show_artwork"
        const val KEY_BG_OPACITY = "bg_opacity"
        const val KEY_THEME_STYLE = "theme_style"
        const val KEY_TARGET_TAB = "target_tab"
        const val KEY_WIDGET_TYPE = "widget_type"
        const val ACTION_OPEN_TAB = "com.lifeos.app.ACTION_OPEN_TAB"

        private val widgetLock = Any()
        @Volatile private var renderGen: Long = 0L
        private var lastRenderedTitle: String = ""
        private var lastRenderedArtist: String = ""
        private var lastRenderedThumbnail: String = ""
        private var lastRenderedIsPlaying: Boolean? = null
        private var cachedBitmap: Bitmap? = null
        private var cachedRoundedBitmap: Bitmap? = null

        val artExecutor: java.util.concurrent.ExecutorService =
            java.util.concurrent.Executors.newFixedThreadPool(2) { r ->
                Thread(r, "LifeOS-ArtWorker").apply { isDaemon = true }
            }

        private val artCache = object : android.util.LruCache<String, Bitmap>(20) {}

        fun getCachedArt(thumbnail: String, maxDim: Int): Bitmap? {
            if (thumbnail.isEmpty()) return null
            val key = "$thumbnail@$maxDim"
            val bmp = synchronized(artCache) { artCache.get(key) }
            return if (bmp != null && !bmp.isRecycled) bmp else null
        }

        private fun putCachedArt(thumbnail: String, maxDim: Int, bmp: Bitmap) {
            if (thumbnail.isEmpty() || bmp.isRecycled) return
            val key = "$thumbnail@$maxDim"
            synchronized(artCache) { artCache.put(key, bmp) }
        }

        fun updateWidget(
            context: Context,
            title: String,
            artist: String,
            thumbnail: String,
            isPlaying: Boolean
        ) {
            // Guard against redundant redraws when called on periodic position ticks
            synchronized(widgetLock) {
                if (title == lastRenderedTitle &&
                    artist == lastRenderedArtist &&
                    thumbnail == lastRenderedThumbnail &&
                    isPlaying == lastRenderedIsPlaying
                ) {
                    return
                }
            }

            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit()
                .putString(KEY_TRACK_TITLE, title)
                .putString(KEY_TRACK_ARTIST, artist)
                .putString(KEY_THUMBNAIL_URL, thumbnail)
                .putBoolean(KEY_IS_PLAYING, isPlaying)
                .apply()

            val manager = AppWidgetManager.getInstance(context) ?: return
            val componentName = ComponentName(context, LifeOSWidgetProvider::class.java)
            val appWidgetIds = manager.getAppWidgetIds(componentName)
            if (appWidgetIds != null && appWidgetIds.isNotEmpty()) {
                for (widgetId in appWidgetIds) {
                    renderWidget(context, manager, widgetId, title, artist, thumbnail, isPlaying)
                }
            }
        }

        fun updateConfig(
            context: Context,
            showArtwork: Boolean,
            opacity: Int,
            themeStyle: String,
            targetTab: String = "music_player",
            widgetType: String = "standard"
        ) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit()
                .putBoolean(KEY_SHOW_ARTWORK, showArtwork)
                .putInt(KEY_BG_OPACITY, opacity.coerceIn(0, 100))
                .putString(KEY_THEME_STYLE, themeStyle)
                .putString(KEY_TARGET_TAB, targetTab)
                .putString(KEY_WIDGET_TYPE, widgetType)
                .apply()

            refreshAllWidgets(context)
        }

        fun refreshAllWidgets(context: Context) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val title = prefs.getString(KEY_TRACK_TITLE, "No track playing") ?: "No track playing"
            val artist = prefs.getString(KEY_TRACK_ARTIST, "Tap to open LifeOS") ?: "Tap to open LifeOS"
            val thumbnail = prefs.getString(KEY_THUMBNAIL_URL, "") ?: ""
            val isPlaying = prefs.getBoolean(KEY_IS_PLAYING, false)

            val manager = AppWidgetManager.getInstance(context) ?: return
            val componentName = ComponentName(context, LifeOSWidgetProvider::class.java)
            val appWidgetIds = manager.getAppWidgetIds(componentName)
            if (appWidgetIds != null && appWidgetIds.isNotEmpty()) {
                for (widgetId in appWidgetIds) {
                    renderWidget(context, manager, widgetId, title, artist, thumbnail, isPlaying)
                }
            }
        }

        fun renderWidget(
            context: Context,
            manager: AppWidgetManager,
            widgetId: Int,
            title: String,
            artist: String,
            thumbnail: String,
            isPlaying: Boolean
        ) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val showArtwork = prefs.getBoolean(KEY_SHOW_ARTWORK, true)
            val opacity = prefs.getInt(KEY_BG_OPACITY, 90).coerceIn(0, 100)
            val targetTab = prefs.getString(KEY_TARGET_TAB, "music_player") ?: "music_player"
            val widgetType = prefs.getString(KEY_WIDGET_TYPE, "standard") ?: "standard"
            val themeStyle = prefs.getString(KEY_THEME_STYLE, "glass") ?: "glass"

            val views = RemoteViews(context.packageName, R.layout.widget_layout)

            // Preserve rounded corners & borders with themed drawables
            val bgRes = when (themeStyle) {
                "oled" -> R.drawable.widget_background_oled
                "accent" -> R.drawable.widget_background_accent
                "border" -> R.drawable.widget_background_border
                else -> R.drawable.widget_background_glass
            }
            views.setInt(R.id.widget_root, "setBackgroundResource", bgRes)

            val displayTitle = if (title.isNotEmpty()) title else "No track playing"
            val displayArtist = if (artist.isNotEmpty()) artist else "Tap to open LifeOS"
            views.setTextViewText(R.id.widget_track_title, displayTitle)
            views.setTextViewText(R.id.widget_track_artist, displayArtist)

            // Compact vs standard controls visibility
            if (widgetType == "compact") {
                views.setViewVisibility(R.id.widget_btn_prev, View.GONE)
                views.setViewVisibility(R.id.widget_btn_next, View.GONE)
            } else {
                views.setViewVisibility(R.id.widget_btn_prev, View.VISIBLE)
                views.setViewVisibility(R.id.widget_btn_next, View.VISIBLE)
            }

            val playPauseIcon = if (isPlaying) R.drawable.ic_music_pause else R.drawable.ic_music_play
            views.setImageViewResource(R.id.widget_btn_play_pause, playPauseIcon)

            // Tap root / info -> opens MainActivity with deep link into configured tab & Now Playing
            val launchIntent = Intent(context, MainActivity::class.java).apply {
                action = ACTION_OPEN_TAB
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("target_tab", targetTab)
                putExtra("open_now_playing", targetTab == "music_player")
                data = android.net.Uri.parse("lifeos://tab/$targetTab")
            }
            val pLaunch = PendingIntent.getActivity(
                context,
                widgetId,
                launchIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_root, pLaunch)
            views.setOnClickPendingIntent(R.id.widget_info_container, pLaunch)

            // Previous button PendingIntent
            val prevIntent = Intent(context, MediaActionReceiver::class.java).apply {
                action = ACTION_PREV
            }
            val pPrev = PendingIntent.getBroadcast(
                context,
                100 + widgetId,
                prevIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_btn_prev, pPrev)

            // Play/Pause button PendingIntent
            val playPauseIntent = Intent(context, MediaActionReceiver::class.java).apply {
                action = ACTION_PLAY_PAUSE
            }
            val pPlayPause = PendingIntent.getBroadcast(
                context,
                200 + widgetId,
                playPauseIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_btn_play_pause, pPlayPause)

            // Next button PendingIntent
            val nextIntent = Intent(context, MediaActionReceiver::class.java).apply {
                action = ACTION_NEXT
            }
            val pNext = PendingIntent.getBroadcast(
                context,
                300 + widgetId,
                nextIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_btn_next, pNext)

            val isSameThumbnail: Boolean
            val myGen: Long
            val initialRounded: Bitmap?
            synchronized(widgetLock) {
                isSameThumbnail = (thumbnail == lastRenderedThumbnail)
                val stateChanged = (title != lastRenderedTitle ||
                    artist != lastRenderedArtist ||
                    !isSameThumbnail ||
                    isPlaying != lastRenderedIsPlaying)
                myGen = if (stateChanged) ++renderGen else renderGen
                lastRenderedTitle = title
                lastRenderedArtist = artist
                lastRenderedThumbnail = thumbnail
                lastRenderedIsPlaying = isPlaying
                if (!isSameThumbnail) {
                    cachedBitmap = null
                    cachedRoundedBitmap = null
                    val lruHit = getCachedArt(thumbnail, 256)
                    if (lruHit != null) {
                        cachedBitmap = lruHit
                        cachedRoundedBitmap = getRoundedCornerBitmap(lruHit, 16)
                    }
                }
                initialRounded = if (cachedRoundedBitmap != null && !cachedRoundedBitmap!!.isRecycled) {
                    cachedRoundedBitmap
                } else {
                    null
                }
            }

            // Initial synchronous update for instant text & control feedback
            if (!showArtwork) {
                views.setViewVisibility(R.id.widget_album_art, View.GONE)
            } else {
                views.setViewVisibility(R.id.widget_album_art, View.VISIBLE)
                if (initialRounded != null) {
                    views.setImageViewBitmap(R.id.widget_album_art, initialRounded)
                } else {
                    views.setImageViewResource(R.id.widget_album_art, R.drawable.ic_music_play)
                }
            }
            manager.updateAppWidget(widgetId, views)

            // Asynchronous album artwork decoding with bounded executor + generation pre-check
            if (showArtwork && thumbnail.isNotEmpty() && initialRounded == null) {
                val appCtx = context.applicationContext
                artExecutor.execute {
                    if (myGen != renderGen) return@execute
                    try {
                        val bmp = decodeAndScaleBitmap(appCtx, thumbnail, 256)
                        if (myGen != renderGen) return@execute
                        val rounded = if (bmp != null && !bmp.isRecycled) getRoundedCornerBitmap(bmp, 16) else null
                        synchronized(widgetLock) {
                            if (myGen != renderGen) return@execute
                            if (rounded != null && !rounded.isRecycled) {
                                cachedBitmap = bmp
                                cachedRoundedBitmap = rounded
                                views.setImageViewBitmap(R.id.widget_album_art, rounded)
                            } else {
                                cachedBitmap = null
                                cachedRoundedBitmap = null
                                views.setImageViewResource(R.id.widget_album_art, R.drawable.ic_music_play)
                            }
                            manager.updateAppWidget(widgetId, views)
                        }
                    } catch (_: Throwable) {
                        synchronized(widgetLock) {
                            if (myGen != renderGen) return@execute
                            cachedBitmap = null
                            cachedRoundedBitmap = null
                            views.setImageViewResource(R.id.widget_album_art, R.drawable.ic_music_play)
                            runCatching { manager.updateAppWidget(widgetId, views) }
                        }
                    }
                }
            }
        }

        private fun computeInSampleSize(width: Int, height: Int, maxDim: Int): Int {
            var sample = 1
            if (width > maxDim || height > maxDim) {
                var halfW = width / 2
                var halfH = height / 2
                while ((halfW / sample) >= maxDim && (halfH / sample) >= maxDim) {
                    sample *= 2
                }
            }
            return sample.coerceAtLeast(1)
        }

        private fun decodeDownsampledBytes(data: ByteArray, maxDim: Int): Bitmap? {
            if (data.isEmpty()) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(data, 0, data.size, bounds)
            val opts = BitmapFactory.Options().apply {
                inSampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDim)
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            return BitmapFactory.decodeByteArray(data, 0, data.size, opts)
        }

        private fun decodeDownsampledFile(path: String, maxDim: Int): Bitmap? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            val opts = BitmapFactory.Options().apply {
                inSampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, maxDim)
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            return BitmapFactory.decodeFile(path, opts)
        }

        private fun readBoundedBytes(stream: java.io.InputStream, maxBytes: Int = 4 * 1024 * 1024): ByteArray? {
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(16 * 1024)
            var total = 0
            while (true) {
                val n = stream.read(buf)
                if (n <= 0) break
                total += n
                if (total > maxBytes) return null
                out.write(buf, 0, n)
            }
            return out.toByteArray()
        }

        fun decodeAndScaleBitmap(context: Context, thumbnail: String, maxDim: Int = 256): Bitmap? {
            val cached = getCachedArt(thumbnail, maxDim)
            if (cached != null) return cached
            try {
                val cleanPath = thumbnail.removePrefix("file://")
                val lower = cleanPath.lowercase()
                var rawBmp: Bitmap? = null

                if (thumbnail.startsWith("http://") || thumbnail.startsWith("https://")) {
                    val url = URL(thumbnail)
                    val conn = url.openConnection()
                    conn.connectTimeout = 3500
                    conn.readTimeout = 3500
                    conn.getInputStream().use { stream ->
                        val bytes = readBoundedBytes(stream)
                        if (bytes != null) {
                            rawBmp = decodeDownsampledBytes(bytes, maxDim)
                        }
                    }
                } else if (File(cleanPath).exists()) {
                    if (lower.endsWith(".mp3") || lower.endsWith(".m4a") || lower.endsWith(".flac") || lower.endsWith(".wav") || lower.endsWith(".ogg") || lower.endsWith(".opus") || lower.endsWith(".aac")) {
                        try {
                            val mmr = android.media.MediaMetadataRetriever()
                            mmr.setDataSource(cleanPath)
                            val art = mmr.embeddedPicture
                            mmr.release()
                            if (art != null && art.isNotEmpty()) {
                                rawBmp = decodeDownsampledBytes(art, maxDim)
                            }
                        } catch (_: Exception) {}
                    } else {
                        rawBmp = decodeDownsampledFile(cleanPath, maxDim)
                    }
                } else if (thumbnail.startsWith("phone_")) {
                    val songId = thumbnail.removePrefix("phone_").toLongOrNull()
                    if (songId != null) {
                        try {
                            val uri = android.content.ContentUris.withAppendedId(
                                android.net.Uri.parse("content://media/external/audio/media"),
                                songId
                            )
                            val pfd = context.contentResolver.openFileDescriptor(uri, "r")
                            if (pfd != null) {
                                val mmr = android.media.MediaMetadataRetriever()
                                mmr.setDataSource(pfd.fileDescriptor)
                                val art = mmr.embeddedPicture
                                mmr.release()
                                pfd.close()
                                if (art != null && art.isNotEmpty()) {
                                    rawBmp = decodeDownsampledBytes(art, maxDim)
                                }
                            }
                        } catch (_: Exception) {}
                    }
                }

                val bmp = rawBmp ?: return null
                val w = bmp.width
                val h = bmp.height
                val result = if (w > maxDim || h > maxDim) {
                    val scale = maxDim.toFloat() / maxOf(w, h)
                    val sw = (w * scale).toInt().coerceAtLeast(1)
                    val sh = (h * scale).toInt().coerceAtLeast(1)
                    val scaled = Bitmap.createScaledBitmap(bmp, sw, sh, true)
                    if (scaled != bmp) bmp.recycle()
                    scaled
                } else {
                    bmp
                }
                putCachedArt(thumbnail, maxDim, result)
                return result
            } catch (_: Exception) {
                return null
            }
        }

        private fun getRoundedCornerBitmap(bitmap: Bitmap, cornerRadius: Int): Bitmap {
            val output = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(output)
            val paint = Paint()
            val rect = Rect(0, 0, bitmap.width, bitmap.height)
            val rectF = RectF(rect)

            paint.isAntiAlias = true
            canvas.drawARGB(0, 0, 0, 0)
            paint.color = Color.BLACK
            canvas.drawRoundRect(rectF, cornerRadius.toFloat(), cornerRadius.toFloat(), paint)

            paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            canvas.drawBitmap(bitmap, rect, rect, paint)

            return output
        }
    }
}
