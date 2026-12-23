package com.example.resonance

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.audiofx.LoudnessEnhancer
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.provider.MediaStore
import androidx.annotation.Keep
import androidx.core.content.FileProvider
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import com.example.resonance.widget.ResonancePlaybackWidgetBridge
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject

class MainActivity : AudioServiceFragmentActivity() {

    fun isVisibleForUpdate(): Boolean = activityResumed

    companion object {
        private const val METHOD_CHANNEL = "resonance/android_youtube"
        private const val EVENT_CHANNEL  = "resonance/android_youtube/events"
        private const val APP_CONTROL_CHANNEL = "resonance/app_control"
        private const val PLAYLIST_TRANSFER_CHANNEL = "resonance/playlist_transfer"
        private const val MUSIC_RECOGNITION_CHANNEL = "resonance/music_recognition"
        private const val ANDROID_ENTRYPOINT_CHANNEL = "resonance/android_entrypoints"
        private const val QR_STORAGE_PERMISSION_REQUEST = 4102
        private const val MEDIA_PROJECTION_REQUEST = 4103
        private const val MAX_CAPTURE_DURATION_MS = 60_000
        private const val MAX_DEVICE_AUDIO_WAIT_MS = 20_000
    }

    // ── Loudness enhancer instance ─────────────────────────────────────
    private var loudnessEnhancer: LoudnessEnhancer? = null
    private var pendingQrFiles: List<Map<String, Any?>>? = null
    private var pendingQrResult: MethodChannel.Result? = null
    private var activeRecognitionRequest: RecognitionRequest? = null
    private var androidEntrypointChannel: MethodChannel? = null
    private var activityResumed = false
    private val portableExport = PortableFileExportBridge(this)
    private var entrypointDispatchScheduled = false
    private var minimizedTileLaunch = false
    private val downloadRequests = ConcurrentHashMap<Long, AtomicBoolean>()
    private val streamRequests = ConcurrentHashMap<Long, AtomicBoolean>()

    private data class RecognitionRequest(
        val id: String,
        val source: String,
        val captureDurationMs: Int,
        val waitTimeoutMs: Int,
        val result: MethodChannel.Result,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
        @Volatile var captureServiceStarted: Boolean = false,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        minimizedTileLaunch = shouldMinimizeTileLaunch(intent)
        if (minimizedTileLaunch) setTheme(R.style.TileLaunchTheme)
        super.onCreate(savedInstanceState)
        if (minimizedTileLaunch) applyMinimizedTileWindow()
        handleLaunchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (shouldMinimizeTileLaunch(intent) && !activityResumed) {
            minimizedTileLaunch = true
            applyMinimizedTileWindow()
        } else if (!shouldMinimizeTileLaunch(intent)) {
            restoreNormalWindow()
        }
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    override fun onPostResume() {
        super.onPostResume()
        activityResumed = true
        ResonanceUpdateBridge.activityResumed(this)
        MusicRecognitionCoordinator.setActivityVisible(true)
        if (minimizedTileLaunch && !MusicRecognitionCoordinator.tileSnapshot(this).active) {
            restoreNormalWindow()
        }
        scheduleEntrypointDispatch()
    }

    override fun onPause() {
        activityResumed = false
        MusicRecognitionCoordinator.setActivityVisible(false)
        super.onPause()
    }

    override fun onStop() {
        MusicRecognitionCoordinator.setActivityVisible(false)
        super.onStop()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "resonance/share_audio")
            .setMethodCallHandler { call, result ->
                if (call.method != "share" && call.method != "document") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val path = call.arguments as? String ?: error("No audio file selected.")
                    val file = File(path).canonicalFile
                    val shareRoot = File(cacheDir, "resonance_share").canonicalFile
                    require(file.isFile && file.path.startsWith(shareRoot.path + File.separator))
                    val uri = FileProvider.getUriForFile(this, "$packageName.trackshare", file)
                    val intent = Intent(Intent.ACTION_SEND).apply {
                        type = when (file.extension.lowercase()) {
                            "mp4" -> "video/mp4"
                            "reso" -> if (call.method == "document") "application/octet-stream" else "application/x-resonance-track"
                            else -> "audio/mpeg"
                        }
                        putExtra(Intent.EXTRA_STREAM, uri)
                        clipData = ClipData.newRawUri(file.name, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(Intent.createChooser(intent, null))
                    result.success(null)
                } catch (error: Exception) {
                    result.error("SHARE_AUDIO", error.message, null)
                }
            }
        VideoExport.register(flutterEngine)
        AndroidBassBoostBridge.register(flutterEngine)
        AndroidEqualizerBridge.register(flutterEngine)
        ResonancePlaybackWidgetBridge.register(flutterEngine, applicationContext)
        ResonanceUpdateBridge.register(this, flutterEngine)
        portableExport.register(flutterEngine)

        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(this))
        }

        val py     = Python.getInstance()
        val bridge = py.getModule("ytdlp_bridge")
        bridge.callAttr("configure_runtime", applicationInfo.nativeLibraryDir)
        val youtubeCookieStore = YoutubeCookieStore(applicationContext)
        YoutubeAccessBridge(this, youtubeCookieStore, bridge).register(flutterEngine)

        fun <T> withYoutubeCookieCopy(operation: (String?) -> T): T {
            val workingCopy = youtubeCookieStore.createWorkingCopy()
            return try {
                operation(workingCopy?.absolutePath)
            } finally {
                workingCopy?.delete()
            }
        }

        // ── EventChannel ─────────────────────────────────────────────────────
        var activeSink: EventChannel.EventSink? = null
        var listeningDownloadId: Long? = null

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    activeSink = sink
                    listeningDownloadId = ((arguments as? Map<*, *>)?.get("requestId") as? Number)?.toLong()
                    listeningDownloadId?.let { sink.success("ready:$it") }
                }
                override fun onCancel(arguments: Any?) {
                    activeSink = null
                    listeningDownloadId = null
                }
            })

        // ── MethodChannel (YouTube operations) ─────────────────────────────
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {

                    // ── search ────────────────────────────────────────────────
                    "search" -> {
                        val query = call.argument<String>("query") ?: ""
                        val limit = (call.argument<Int>("limit") ?: 10).coerceIn(1, 120)
                        val source = call.argument<String>("source")
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = bridge.callAttr("search", query, limit, null, source).toString()
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("SEARCH_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── getMetadata ──────────────────────────────────────────
                    "getMetadata" -> {
                        val url = call.argument<String>("url") ?: ""
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_metadata", url, cookiePath).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("METADATA_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── getPlaylistMetadata ─────────────────────────────────
                    "getPlaylistMetadata" -> {
                        val url = call.argument<String>("url") ?: ""
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_playlist_metadata", url, cookiePath).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("PLAYLIST_METADATA_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── getFirstThumbnail ───────────────────────────────────
                    "getFirstThumbnail" -> {
                        val query = call.argument<String>("query") ?: ""
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_first_thumbnail", query, cookiePath).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("THUMBNAIL_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── download ──────────────────────────────────────────────
                    "cancelDownload" -> {
                        val requestId = call.argument<Number>("requestId")?.toLong()
                        if (requestId != null) downloadRequests[requestId]?.set(true)
                        result.success(null)
                    }
                    "download" -> {
                        val includeCover = call.argument<Boolean>("includeCover") ?: true
                        val economical = call.argument<Boolean>("economical") ?: false
                        val requestId = call.argument<Number>("requestId")?.toLong()
                        if (requestId == null || requestId != listeningDownloadId || activeSink == null) {
                            result.error("DOWNLOAD_LISTENER_MISSING", "Download listener is not ready", null)
                            return@setMethodCallHandler
                        }
                        val url = call.argument<String>("url") ?: ""
                        val outputDir = call.argument<String>("outputDir")
                            ?: getExternalFilesDir(Environment.DIRECTORY_MUSIC)?.absolutePath
                            ?: filesDir.absolutePath

                        File(outputDir).mkdirs()

                        val cancelled = AtomicBoolean(false)
                        downloadRequests[requestId] = cancelled
                        // Acknowledge immediately; progress comes via EventChannel.
                        result.success(null)

                        val events = KotlinEventSink { message ->
                            if (listeningDownloadId == requestId) activeSink?.success(message)
                        }

                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr(
                                        "download",
                                        url,
                                        outputDir,
                                        events,
                                        cookiePath,
                                        includeCover,
                                        cancelled,
                                        economical,
                                    )
                                }
                            } catch (e: Exception) {
                                events.success(if (cancelled.get()) "cancelled" else "error:${e.message}")
                            } finally {
                                downloadRequests.remove(requestId, cancelled)
                            }
                        }
                    }

                    // ── getStreamData ─────────────────────────────────────────
                    "getStreamData" -> {
                        val url = call.argument<String>("url") ?: ""
                        val requestId = call.argument<Number>("requestId")?.toLong() ?: 0L
                        val forceAuthenticated = call.argument<Boolean>("forceAuthenticated") == true
                        val cancelled = AtomicBoolean(false)
                        if (requestId != 0L) streamRequests[requestId] = cancelled
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_stream_data", url, cookiePath, forceAuthenticated, cancelled).toString()
                                }
                                val payload = JSONObject(json)
                                val headerObject = payload.optJSONObject("headers") ?: JSONObject()
                                val headers = mutableMapOf<String, String>()
                                headerObject.keys().forEach { key -> headers[key] = headerObject.optString(key) }
                                val streamData = mapOf(
                                    "url" to payload.getString("url"),
                                    "protocol" to payload.optString("protocol"),
                                    "headers" to headers,
                                    "title" to payload.optString("title"),
                                    "artist" to payload.optString("artist"),
                                    "thumbnail" to payload.optString("thumbnail"),
                                )
                                withContext(Dispatchers.Main) { result.success(streamData) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("STREAM_ERROR", e.message, null)
                                }
                            } finally {
                                if (requestId != 0L) streamRequests.remove(requestId, cancelled)
                            }
                        }
                    }

                    "cancelStreamData" -> {
                        val requestId = call.argument<Number>("requestId")?.toLong() ?: 0L
                        streamRequests[requestId]?.set(true)
                        result.success(null)
                    }

                    "getMusicMediaVersions" -> {
                        val videoId = call.argument<String>("videoId") ?: ""
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = bridge.callAttr("get_music_media_versions", videoId).toString()
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) { result.error("MEDIA_VERSIONS_ERROR", e.message, null) }
                            }
                        }
                    }
                    "getVideoStreamData" -> {
                        val url = call.argument<String>("url") ?: ""
                        val requestId = call.argument<Number>("requestId")?.toLong() ?: 0L
                        val cancelled = AtomicBoolean(false)
                        if (requestId != 0L) streamRequests[requestId] = cancelled
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_video_stream_data", url, cookiePath, cancelled).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) { result.error("VIDEO_STREAM_ERROR", e.message, null) }
                            } finally {
                                if (requestId != 0L) streamRequests.remove(requestId, cancelled)
                            }
                        }
                    }

                    "getMusicRelated" -> {
                        val videoId = call.argument<String>("videoId") ?: ""
                        val limit = (call.argument<Int>("limit") ?: 25).coerceIn(1, 50)
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = bridge.callAttr("get_music_related", videoId, limit).toString()
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_RELATED_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── getMusicHome ──────────────────────────────────────
                    "getMusicHome" -> {
                        val language = if (call.argument<String>("language") == "ar") "ar" else "en"
                        val limit = (call.argument<Int>("limit") ?: 24).coerceIn(1, 80)
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_music_home", limit, cookiePath, language).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_HOME_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    "getMusicPlaylist" -> {
                        val url = call.argument<String>("url") ?: ""
                        val language = if (call.argument<String>("language") == "ar") "ar" else "en"
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_music_playlist", url, cookiePath, language).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_PLAYLIST_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    "getMusicLibrary" -> {
                        val language = if (call.argument<String>("language") == "ar") "ar" else "en"
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_music_library", cookiePath, language).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_LIBRARY_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── getMusicHistory ───────────────────────────────────
                    "getMusicHistory" -> {
                        val limit = (call.argument<Int>("limit") ?: 100).coerceIn(1, 100)
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("get_music_history", limit, cookiePath).toString()
                                }
                                withContext(Dispatchers.Main) { result.success(json) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_HISTORY_READ_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    // ── addMusicHistory ──────────────────────────────────
                    // History sync uses the same short-lived private cookie
                    // copy as every other authenticated YouTube operation.
                    "addMusicHistory" -> {
                        val videoId = call.argument<String>("videoId") ?: ""
                        CoroutineScope(Dispatchers.IO).launch {
                            try {
                                val json = withYoutubeCookieCopy { cookiePath ->
                                    bridge.callAttr("add_music_history", videoId, cookiePath).toString()
                                }
                                val payload = JSONObject(json)
                                val response = mapOf(
                                    "ok" to payload.optBoolean("ok", false),
                                    "videoId" to payload.optString("videoId"),
                                    "statusCode" to payload.optInt("statusCode", 0),
                                )
                                withContext(Dispatchers.Main) { result.success(response) }
                            } catch (e: Exception) {
                                withContext(Dispatchers.Main) {
                                    result.error("MUSIC_HISTORY_ERROR", e.message, null)
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, APP_CONTROL_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "exitApp" -> {
                        result.success(null)
                        Handler(Looper.getMainLooper()).post {
                            try {
                                finishAndRemoveTask()
                            } catch (_: Exception) {
                                moveTaskToBack(true)
                            }
                            Handler(Looper.getMainLooper()).postDelayed({
                                Process.killProcess(Process.myPid())
                            }, 250)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLAYLIST_TRANSFER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveQrCodes" -> {
                        @Suppress("UNCHECKED_CAST")
                        val files = call.argument<List<Map<String, Any?>>>("files") ?: emptyList()
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
                            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
                        ) {
                            pendingQrFiles = files
                            pendingQrResult = result
                            requestPermissions(
                                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                                QR_STORAGE_PERMISSION_REQUEST,
                            )
                        } else {
                            saveQrCodesAsync(files, result)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        setupMusicRecognitionChannel(flutterEngine)
        setupAndroidEntrypointChannel(flutterEngine)

        // ── Loudness Enhancer channel ──────────────────────────────────────
        setupLoudnessChannel(flutterEngine)
    }

    private fun setupAndroidEntrypointChannel(flutterEngine: FlutterEngine) {
        androidEntrypointChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ANDROID_ENTRYPOINT_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPendingAction" -> result.success(
                        MusicRecognitionCoordinator.pendingLaunchAction(this)
                            ?: MusicRecognitionCoordinator.pendingResultAction(this),
                    )
                    "acknowledgeAction" -> {
                        MusicRecognitionCoordinator.acknowledgeLaunchAction(
                            this,
                            call.argument<String>("id"),
                        )
                        result.success(null)
                        scheduleEntrypointDispatch()
                    }
                    "getDefaultRecognitionSource" ->
                        result.success(MusicRecognitionCoordinator.getDefaultSource(this))
                    "setDefaultRecognitionSource" -> {
                        val source = call.argument<String>("source")
                        if (source != "microphone" && source != "deviceOutput") {
                            result.error("INVALID_SOURCE", "Unknown recognition source", null)
                        } else {
                            MusicRecognitionCoordinator.setDefaultSource(this, source)
                            result.success(null)
                        }
                    }
                    "beginRecognition" -> {
                        val fromTile = call.argument<Boolean>("fromTile") == true
                        val acquired = MusicRecognitionCoordinator.beginScan(this, fromTile)
                        runCatching { result.success(acquired) }.onFailure {
                            if (acquired) MusicRecognitionCoordinator.resetScan(this)
                        }
                    }
                    "updateRecognitionStage" -> {
                        MusicRecognitionCoordinator.updateStage(
                            this,
                            call.argument<String>("stage") ?: "listening",
                        )
                        result.success(null)
                    }
                    "finishRecognition" -> {
                        @Suppress("UNCHECKED_CAST")
                        val outcome = (call.arguments as? Map<String, Any?>)?.toMap()
                            ?: mapOf(
                                "success" to false,
                                "message" to "Music recognition ended unexpectedly.",
                            )
                        result.success(MusicRecognitionCoordinator.finishScan(this, outcome))
                    }
                    "resetRecognition" -> {
                        MusicRecognitionCoordinator.resetScan(this)
                        result.success(null)
                    }
                    "clearPendingRecognitionResult" -> {
                        MusicRecognitionCoordinator.clearPendingResult(
                            this,
                            call.argument<String>("id"),
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        scheduleEntrypointDispatch()
    }

    @Volatile private var openEpoch = 0
    @Suppress("DEPRECATION")
    private fun handleLaunchIntent(sourceIntent: Intent?) {
        val uri = when (sourceIntent?.action) {
            Intent.ACTION_VIEW -> sourceIntent.data
            Intent.ACTION_SEND -> sourceIntent.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM)
                ?: sourceIntent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
            else -> null
        }
        if (uri?.scheme == "content") {
            sourceIntent?.action = null
            val epoch = ++openEpoch
            Thread {
                var temp: File? = null
                val action = try {
                    val name = runCatching { contentResolver.query(uri, arrayOf("_display_name"), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } }.getOrNull() ?: "Track"
                    val ext = name.substringAfterLast('.', "").lowercase().takeIf { it.matches(Regex("[a-z0-9]{1,8}")) }
                        ?: android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(contentResolver.getType(uri)) ?: "bin"
                    val dir = File(cacheDir, "resonance_external_tracks").apply { mkdirs() }
                    val file = File.createTempFile("open", ".$ext", dir)
                    temp = file
                    requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                        file.outputStream().use { output ->
                            val buf = ByteArray(65536)
                            var total = 0L
                            while (true) {
                                val n = input.read(buf)
                                if (n < 0) break
                                total += n
                                require(epoch == openEpoch && total <= 536870912 && dir.usableSpace > 1048576)
                                output.write(buf, 0, n)
                            }
                        }
                    }
                    mapOf("kind" to "openFile", "path" to file.path, "name" to name.take(250))
                } catch (_: Exception) {
                    temp?.delete()
                    mapOf("kind" to "openFile", "path" to "")
                }
                runOnUiThread {
                    if (epoch == openEpoch) {
                        MusicRecognitionCoordinator.enqueueLaunchAction(this, action)
                        scheduleEntrypointDispatch()
                    }
                }
            }.start()
            return
        }
        val launchAction: Map<String, Any?>? = when (sourceIntent?.action) {
            Intent.ACTION_SEND -> {
                val text = runCatching {
                    sourceIntent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                        ?: sourceIntent.clipData
                            ?.takeIf { it.itemCount > 0 }
                            ?.getItemAt(0)
                            ?.coerceToText(this)
                            ?.toString()
                }.getOrNull()
                text?.trim()?.takeIf { it.isNotEmpty() }?.let {
                    mapOf("kind" to "share", "text" to it)
                }
            }
            MusicRecognitionCoordinator.ACTION_START_RECOGNITION -> mapOf(
                "kind" to "startRecognition",
                "source" to (
                    sourceIntent.getStringExtra(MusicRecognitionCoordinator.EXTRA_SOURCE)
                        ?: MusicRecognitionCoordinator.getDefaultSource(this)
                    ),
                "fromTile" to sourceIntent.getBooleanExtra(
                    MusicRecognitionCoordinator.EXTRA_FROM_TILE,
                    false,
                ),
            )
            MusicRecognitionCoordinator.ACTION_OPEN_RECOGNITION_PICKER ->
                mapOf("kind" to "openRecognitionPicker")
            MusicRecognitionCoordinator.ACTION_OPEN_RECOGNITION_RESULT -> {
                val pending = MusicRecognitionCoordinator.pendingResultAction(this)
                val requestedId = sourceIntent.getStringExtra(
                    MusicRecognitionCoordinator.EXTRA_RESULT_ID,
                )
                pending?.takeIf { requestedId == null || it["id"] == requestedId }
            }
            else -> null
        }
        sourceIntent?.action = null
        if (launchAction == null) return
        MusicRecognitionCoordinator.enqueueLaunchAction(this, launchAction)
        scheduleEntrypointDispatch()
    }

    private fun scheduleEntrypointDispatch() {
        if (!activityResumed || androidEntrypointChannel == null || entrypointDispatchScheduled) return
        entrypointDispatchScheduled = true
        Handler(Looper.getMainLooper()).post {
            entrypointDispatchScheduled = false
            if (!activityResumed) return@post
            val pending = MusicRecognitionCoordinator.pendingLaunchAction(this)
                ?: MusicRecognitionCoordinator.pendingResultAction(this)
                ?: return@post
            androidEntrypointChannel?.invokeMethod("onLaunchAction", pending)
        }
    }

    private fun shouldMinimizeTileLaunch(sourceIntent: Intent?): Boolean =
        sourceIntent?.action == MusicRecognitionCoordinator.ACTION_START_RECOGNITION &&
            sourceIntent.getBooleanExtra(MusicRecognitionCoordinator.EXTRA_FROM_TILE, false) &&
            sourceIntent.getBooleanExtra(
                MusicRecognitionCoordinator.EXTRA_MINIMIZED_TILE_LAUNCH,
                false,
            ) &&
            sourceIntent.getStringExtra(MusicRecognitionCoordinator.EXTRA_SOURCE) == "microphone" &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun applyMinimizedTileWindow() {
        window.attributes = window.attributes.apply { alpha = 0.01f }
        @Suppress("DEPRECATION")
        overridePendingTransition(0, 0)
    }

    private fun restoreNormalWindow() {
        if (!minimizedTileLaunch) return
        minimizedTileLaunch = false
        window.attributes = window.attributes.apply { alpha = 1f }
        setTheme(R.style.NormalTheme)
    }

    private fun setupMusicRecognitionChannel(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MUSIC_RECOGNITION_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "capturePcm" -> {
                    val source = call.argument<String>("source")
                    val captureDurationMs =
                        (call.argument<Any>("captureDurationMs") as? Number)?.toInt() ?: 8_000
                    val requestedWaitMs =
                        (call.argument<Any>("waitTimeoutMs") as? Number)?.toInt() ?: MAX_DEVICE_AUDIO_WAIT_MS

                    when {
                        source != "microphone" && source != "deviceOutput" -> {
                            result.error(
                                "INVALID_ARGUMENT",
                                "source must be 'microphone' or 'deviceOutput'",
                                null,
                            )
                        }
                        captureDurationMs <= 0 || captureDurationMs > MAX_CAPTURE_DURATION_MS -> {
                            result.error(
                                "INVALID_ARGUMENT",
                                "captureDurationMs must be between 1 and $MAX_CAPTURE_DURATION_MS",
                                null,
                            )
                        }
                        requestedWaitMs < 0 || (source == "deviceOutput" && requestedWaitMs == 0) -> {
                            result.error(
                                "INVALID_ARGUMENT",
                                "waitTimeoutMs must be positive for device-output capture",
                                null,
                            )
                        }
                        activeRecognitionRequest != null -> {
                            result.error("CAPTURE_BUSY", "Another music-recognition capture is active", null)
                        }
                        checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
                            PackageManager.PERMISSION_GRANTED -> {
                            result.error(
                                "PERMISSION_DENIED",
                                "Microphone permission is required for music recognition",
                                null,
                            )
                        }
                        else -> {
                            val request = RecognitionRequest(
                                id = UUID.randomUUID().toString(),
                                source = checkNotNull(source),
                                captureDurationMs = captureDurationMs,
                                waitTimeoutMs = requestedWaitMs.coerceAtMost(MAX_DEVICE_AUDIO_WAIT_MS),
                                result = result,
                            )
                            activeRecognitionRequest = request
                            if (source == "microphone") {
                                captureMicrophone(request)
                            } else {
                                requestDeviceAudioConsent(request)
                            }
                        }
                    }
                }
                "cancelCapture" -> {
                    cancelActiveRecognition()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun captureMicrophone(request: RecognitionRequest) {
        request.captureServiceStarted = true
        val started = MusicRecognitionCaptureService.startMicrophoneCapture(
            context = applicationContext,
            requestId = request.id,
            captureDurationMs = request.captureDurationMs,
            callback = MusicRecognitionCaptureService.CaptureCallback { bytes, code, message ->
                completeRecognition(
                    request,
                    bytes,
                    if (code == null) null else PcmCaptureFailure(code, message ?: code),
                )
            },
        )
        if (!started) {
            request.captureServiceStarted = false
            completeRecognition(
                request,
                null,
                PcmCaptureFailure("CAPTURE_BUSY", "Another music-recognition capture is active"),
            )
            return
        }
        if (MusicRecognitionCoordinator.isTileScanActive(this)) {
            moveTaskToBack(true)
        }
    }

    private fun requestDeviceAudioConsent(request: RecognitionRequest) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            completeRecognition(
                request,
                null,
                PcmCaptureFailure(
                    "UNSUPPORTED",
                    "Device-audio capture requires Android 10 or newer",
                ),
            )
            return
        }
        launchDeviceAudioConsent(request)
    }

    private fun launchDeviceAudioConsent(request: RecognitionRequest) {
        try {
            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            startActivityForResult(manager.createScreenCaptureIntent(), MEDIA_PROJECTION_REQUEST)
        } catch (error: Throwable) {
            completeRecognition(
                request,
                null,
                PcmCaptureFailure(
                    "MEDIA_PROJECTION_ERROR",
                    error.message ?: "Could not request device-audio sharing",
                ),
            )
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (portableExport.onActivityResult(requestCode, resultCode, data)) return
        if (requestCode != MEDIA_PROJECTION_REQUEST) return

        val request = activeRecognitionRequest
        if (request == null || request.source != "deviceOutput" || request.cancelled.get()) return
        if (resultCode != Activity.RESULT_OK || data == null) {
            completeRecognition(
                request,
                null,
                PcmCaptureFailure(
                    "PROJECTION_DENIED",
                    "Device-audio sharing was cancelled or denied",
                ),
            )
            return
        }

        request.captureServiceStarted = true
        val started = MusicRecognitionCaptureService.startCapture(
            context = applicationContext,
            requestId = request.id,
            resultCode = resultCode,
            projectionData = data,
            captureDurationMs = request.captureDurationMs,
            waitTimeoutMs = request.waitTimeoutMs,
            callback = MusicRecognitionCaptureService.CaptureCallback { bytes, code, message ->
                completeRecognition(
                    request,
                    bytes,
                    if (code == null) null else PcmCaptureFailure(code, message ?: code),
                )
            },
        )
        if (!started) {
            request.captureServiceStarted = false
            completeRecognition(
                request,
                null,
                PcmCaptureFailure("CAPTURE_BUSY", "Another device-audio capture is active"),
            )
            return
        }

        // The service was started while this activity was visible. Move Resonance
        // behind the user's audio app only after Android accepted the FGS launch.
        moveTaskToBack(true)
    }

    private fun cancelActiveRecognition() {
        val request = activeRecognitionRequest ?: return
        request.cancelled.set(true)
        when {
            request.captureServiceStarted -> {
                MusicRecognitionCaptureService.cancelCapture(request.id)
                Handler(Looper.getMainLooper()).postDelayed({
                    if (activeRecognitionRequest?.id == request.id && request.cancelled.get()) {
                        completeRecognition(
                            request,
                            null,
                            PcmCaptureFailure("CAPTURE_CANCELLED", "Music recognition was cancelled"),
                        )
                    }
                }, 1_500)
            }
            else -> completeRecognition(
                request,
                null,
                PcmCaptureFailure("CAPTURE_CANCELLED", "Music recognition was cancelled"),
            )
        }
    }

    private fun completeRecognition(
        request: RecognitionRequest,
        bytes: ByteArray?,
        failure: PcmCaptureFailure?,
    ) {
        runOnUiThread {
            MusicRecognitionCaptureService.releaseReservation(request.id)
            if (activeRecognitionRequest?.id != request.id) return@runOnUiThread
            activeRecognitionRequest = null
            val delivered = if (failure == null && bytes != null) {
                runCatching { request.result.success(bytes) }
            } else {
                val resolvedFailure = failure
                    ?: PcmCaptureFailure("AUDIO_CAPTURE_FAILED", "No PCM audio was returned")
                runCatching {
                    request.result.error(resolvedFailure.code, resolvedFailure.message, null)
                }
            }
            if (delivered.isFailure) MusicRecognitionCoordinator.resetScan(this)
        }
    }

    private fun saveQrCodesAsync(files: List<Map<String, Any?>>, result: MethodChannel.Result) {
        CoroutineScope(Dispatchers.IO).launch {
            try {
                saveQrCodes(files)
                withContext(Dispatchers.Main) { result.success("Pictures/Resonance") }
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    result.error("QR_SAVE_ERROR", e.message ?: "Could not save QR codes", null)
                }
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != QR_STORAGE_PERMISSION_REQUEST) return
        val files = pendingQrFiles
        val result = pendingQrResult
        pendingQrFiles = null
        pendingQrResult = null
        if (files == null || result == null) return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            saveQrCodesAsync(files, result)
        } else {
            result.error("QR_SAVE_PERMISSION_DENIED", "Storage permission was denied", null)
        }
    }

    private fun saveQrCodes(files: List<Map<String, Any?>>) {
        if (files.isEmpty()) throw IllegalArgumentException("No QR images were provided")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            throw SecurityException("Storage permission is required to save QR images on this Android version")
        }
        files.forEach { item ->
            val rawName = item["name"] as? String ?: throw IllegalArgumentException("A QR filename is missing")
            val name = File(rawName).name.let { if (it.endsWith(".png", true)) it else "$it.png" }
            val bytes = item["bytes"] as? ByteArray ?: throw IllegalArgumentException("QR image data is missing")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, name)
                    put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                    put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/Resonance")
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    ?: throw IllegalStateException("Android could not create $name")
                try {
                    contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                        ?: throw IllegalStateException("Android could not open $name for writing")
                    values.clear()
                    values.put(MediaStore.Images.Media.IS_PENDING, 0)
                    contentResolver.update(uri, values, null, null)
                } catch (e: Exception) {
                    contentResolver.delete(uri, null, null)
                    throw e
                }
            } else {
                @Suppress("DEPRECATION")
                val directory = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    "Resonance",
                )
                directory.mkdirs()
                FileOutputStream(File(directory, name)).use { it.write(bytes) }
            }
        }
    }

    /**
     * Registers a MethodChannel to control the LoudnessEnhancer audio effect.
     */
    private fun setupLoudnessChannel(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "resonance/loudness_enhancer"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setGain" -> {
                    try {
                        val gainMB = call.argument<Int>("gainMB") ?: 0

                        if (gainMB <= 0) {
                            // Disable enhancer when at or below unity gain
                            loudnessEnhancer?.let {
                                it.enabled = false
                                it.release()
                            }
                            loudnessEnhancer = null
                            result.success(null)
                            return@setMethodCallHandler
                        }

                        // audio session ID 0 = attach to the global output mix.
                        // If you have access to your ExoPlayer instance here,
                        // prefer player.audioSessionId for tighter binding.
                        // Session 0 works reliably for our use case.
                        if (loudnessEnhancer == null) {
                            loudnessEnhancer = LoudnessEnhancer(0)
                        }

                        loudnessEnhancer!!.setTargetGain(gainMB)
                        loudnessEnhancer!!.enabled = true

                        result.success(null)
                    } catch (e: Exception) {
                        // LoudnessEnhancer is an optional effect — non-fatal.
                        result.error("LOUDNESS_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        activityResumed = false
        MusicRecognitionCoordinator.setActivityVisible(false)
        if (isFinishing) {
            cancelActiveRecognition()
            MusicRecognitionCoordinator.resetScan(this)
        }
        loudnessEnhancer?.release()
        loudnessEnhancer = null
        androidEntrypointChannel = null
        super.onDestroy()
    }
}

/**
 * Passed to Python as `event_sink`. Chaquopy transparently proxies method
 * calls on Kotlin objects from Python, so `event_sink.success(msg)` in
 * Python calls this Kotlin method directly.
 */
// Called reflectively from Python. Without @Keep, R8 renames this class and
// its success method in release builds, leaving Python with an obfuscated
// object (for example "b") which has no attribute named "success".
@Keep
class KotlinEventSink(
    private val deliver: (String) -> Unit,
) {
    fun success(message: String) {
        Handler(Looper.getMainLooper()).post {
            deliver(message)
        }
    }
}
