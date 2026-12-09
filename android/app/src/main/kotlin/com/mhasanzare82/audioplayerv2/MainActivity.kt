package com.mhasanzare82.audioplayerv2

import android.content.Intent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.IntentFilter
import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.pm.PackageManager
import android.os.Build
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import java.io.File
import java.security.MessageDigest
import kotlin.math.roundToInt
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        const val ACTION_DISPATCH_NOTIFICATION_ACTION = "com.mhasanzare82.audioplayer.DISPATCH_NOTIFICATION_ACTION"
        const val EXTRA_NOTIFICATION_ACTION = "notification_action"
    }

    private val channelName = "com.mhasanzare82.audioplayer/folder_library"
    private val requestFolder = 4107
    private val requestProjection = 4108
    private val audioRecordPermissionRequest = 7404
    private var pendingRecordingResult: MethodChannel.Result? = null
    private var pendingFolderResult: MethodChannel.Result? = null
    private var scheduleChannel: MethodChannel? = null
    private var playerNotificationChannel: MethodChannel? = null
    private var pendingPlayerAction: String? = null
    private var playerNotificationDartReady = false
    private val playerNotificationId = 7402
    private val playerNotificationChannelId = "main_player_controls"
    private val notificationPermissionRequest = 7403
    private var stopReceiverRegistered = false
    private var notificationActionReceiverRegistered = false
    private val notificationActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val action = intent.getStringExtra(MainActivity.EXTRA_NOTIFICATION_ACTION) ?: return
            dispatchMainPlayerAction(action.lowercase())
        }
    }
    private var notificationVolumeReceiverRegistered = false
    private val notificationVolumeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val value = intent.getIntExtra(NotificationVolumeActivity.EXTRA_VOLUME_PERCENT, 100)
                .coerceIn(0, 100) / 100.0
            playerNotificationChannel?.invokeMethod("volumeChanged", value)
        }
    }
    private val scheduledStopReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            scheduleChannel?.invokeMethod("scheduledStopFired", null)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        scheduleChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mhasanzare82.audioplayer/scheduled_playback"
        )
        playerNotificationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mhasanzare82.audioplayer/main_player_notification"
        )
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.mhasanzare82.audioplayer/audio_recording"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> requestAudioRecording(result)
                "stopRecording" -> {
                    Thread {
                        try {
                            val savedUri = AudioPlaybackCaptureService.stopAndGetSavedUri()
                            val recordingError = AudioPlaybackCaptureService.lastErrorMessage
                            runOnUiThread {
                                if (savedUri == null && recordingError != null) {
                                    result.error("RECORDING_STOP_FAILED", recordingError, null)
                                } else {
                                    result.success(savedUri)
                                }
                            }
                        } catch (error: Exception) {
                            runOnUiThread {
                                result.error("RECORDING_STOP_FAILED", error.message, null)
                            }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
        intent?.action?.takeIf { it.startsWith("MAIN_PLAYER_") }?.let { action ->
            pendingPlayerAction = action.removePrefix("MAIN_PLAYER_").lowercase()
            intent?.action = null
        }
        playerNotificationChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> {
                    playerNotificationDartReady = true
                    pendingPlayerAction?.let { action ->
                        pendingPlayerAction = null
                        playerNotificationChannel?.invokeMethod("playerAction", action)
                    }
                    result.success(true)
                }
                "show" -> { showMainPlayerNotification(); result.success(true) }
                "hide" -> {
                    (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                        .cancel(playerNotificationId)
                    result.success(true)
                }
                "setVolume" -> {
                    val value = (call.arguments as? Number)?.toFloat()?.coerceIn(0f, 1f) ?: 1f
                    getSharedPreferences("main_player_notification", Context.MODE_PRIVATE)
                        .edit().putInt("volume_percent", (value * 100).roundToInt()).apply()
                    result.success(true)
                }
                "closeApp" -> { finishAndRemoveTask(); result.success(true) }
                else -> result.notImplemented()
            }
        }
        scheduleChannel?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "scheduleStart" -> {
                        val path = call.argument<String>("path")
                        val title = call.argument<String>("title") ?: "فایل صوتی"
                        val at = call.argument<Number>("triggerAtMillis")?.toLong()
                        if (path.isNullOrBlank() || at == null || at <= System.currentTimeMillis()) {
                            result.error("INVALID_SCHEDULE", "زمان یا فایل انتخاب‌شده معتبر نیست.", null)
                        } else {
                            PlaybackAlarmReceiver.scheduleStart(this, path, title, at)
                            result.success(true)
                        }
                    }
                    "scheduleStop" -> {
                        val at = call.argument<Number>("triggerAtMillis")?.toLong()
                        if (at == null || at <= System.currentTimeMillis()) {
                            result.error("INVALID_SCHEDULE", "زمان توقف معتبر نیست.", null)
                        } else {
                            PlaybackAlarmReceiver.scheduleStop(this, at)
                            result.success(true)
                        }
                    }
                    "cancelStart" -> { PlaybackAlarmReceiver.cancelStart(this); result.success(true) }
                    "cancelStop" -> { PlaybackAlarmReceiver.cancelStop(this); result.success(true) }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("SCHEDULE_FAILED", error.message, null)
            }
        }
        if (!notificationActionReceiverRegistered) {
            val actionFilter = IntentFilter(ACTION_DISPATCH_NOTIFICATION_ACTION)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(notificationActionReceiver, actionFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(notificationActionReceiver, actionFilter)
            }
            notificationActionReceiverRegistered = true
        }
        if (!notificationVolumeReceiverRegistered) {
            val volumeFilter = IntentFilter(NotificationVolumeActivity.ACTION_VOLUME_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(notificationVolumeReceiver, volumeFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(notificationVolumeReceiver, volumeFilter)
            }
            notificationVolumeReceiverRegistered = true
        }
        if (!stopReceiverRegistered) {
            val filter = IntentFilter(PlaybackAlarmReceiver.ACTION_STOP_FIRED)
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(scheduledStopReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(scheduledStopReceiver, filter)
            }
            stopReceiverRegistered = true
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> pickFolder(result)
                    "listFolders" -> {
                        val treeUri = call.argument<String>("uri")
                        if (treeUri.isNullOrBlank()) {
                            result.error("INVALID_FOLDER_URI", "آدرس پوشه معتبر نیست.", null)
                        } else {
                            try {
                                result.success(listFolders(treeUri))
                            } catch (error: Exception) {
                                result.error("LIST_FOLDERS_FAILED", error.message, null)
                            }
                        }
                    }
                    "scanFolders" -> {
                        val uris = call.argument<List<String>>("uris") ?: emptyList()
                        try {
                            result.success(scanFolders(uris))
                        } catch (error: Exception) {
                            result.error("SCAN_FAILED", error.message, null)
                        }
                    }
                    "renameItem" -> {
                        val path = call.argument<String>("path")
                        val requestedName = call.argument<String>("newName")
                        if (path.isNullOrBlank() || requestedName.isNullOrBlank()) {
                            result.error("INVALID_RENAME", "مسیر یا نام جدید معتبر نیست.", null)
                        } else {
                            try {
                                result.success(renameItem(path, requestedName))
                            } catch (error: Exception) {
                                result.error("RENAME_FAILED", error.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        intent.action?.takeIf { it.startsWith("MAIN_PLAYER_") }?.let { action ->
            intent.action = null
            dispatchMainPlayerAction(action.removePrefix("MAIN_PLAYER_").lowercase())
        }
    }

    private fun dispatchMainPlayerAction(action: String) {
        val channel = playerNotificationChannel
        if (channel == null || !playerNotificationDartReady) pendingPlayerAction = action
        else channel.invokeMethod("playerAction", action)
    }

    private fun showMainPlayerNotification() {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                notificationPermissionRequest
            )
            return
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            manager.deleteNotificationChannel("audio_mixer_controls")
            manager.createNotificationChannel(
                NotificationChannel(
                    playerNotificationChannelId,
                    "کنترل‌های پلیر اصلی",
                    NotificationManager.IMPORTANCE_LOW
                ).apply { description = "کنترل پلیر اصلی از نوار اعلان" }
            )
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
        fun actionIntent(action: String, requestCode: Int): PendingIntent {
            val intent = Intent(this, MainPlayerNotificationActionReceiver::class.java)
                .putExtra(MainPlayerNotificationActionReceiver.EXTRA_ACTION, action)
            return PendingIntent.getBroadcast(this, requestCode, intent, pendingFlags)
        }
        fun dismissIntent(): PendingIntent {
            val intent = Intent(this, MainPlayerNotificationDismissReceiver::class.java)
            return PendingIntent.getBroadcast(this, 7409, intent, pendingFlags)
        }
        fun volumeIntent(): PendingIntent {
            val intent = Intent(this, NotificationVolumeActivity::class.java)
            return PendingIntent.getActivity(this, 7408, intent, pendingFlags)
        }

        val builder = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(this, playerNotificationChannelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val notification = builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("کنترل پلیر اصلی")
            .setContentText("پخش و مدیریت فایل صوتی")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(R.drawable.ic_notification_previous, "قبلی", actionIntent("PREVIOUS", 7404))
            .addAction(R.drawable.ic_notification_play, "پخش", actionIntent("PLAY", 7405))
            .addAction(R.drawable.ic_notification_pause, "مکث", actionIntent("PAUSE", 7406))
            .addAction(R.drawable.ic_notification_next, "بعدی", actionIntent("NEXT", 7407))
            .addAction(R.drawable.ic_notification_volume, "تنظیم صدا", volumeIntent())
            .addAction(R.drawable.ic_notification_close, "بستن اعلان", dismissIntent())
            .setStyle(
                Notification.MediaStyle()
                    .setShowActionsInCompactView(0, 1, 3)
            )
            .build()
        manager.notify(playerNotificationId, notification)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == audioRecordPermissionRequest) {
            if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
                launchProjectionConsent()
            } else {
                pendingRecordingResult?.error(
                    "RECORD_AUDIO_DENIED",
                    "مجوز لازم برای ضبط صدای خروجی داده نشد.",
                    null
                )
                pendingRecordingResult = null
            }
            return
        }
        if (requestCode == notificationPermissionRequest &&
            grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
        ) {
            showMainPlayerNotification()
        }
    }

    override fun onDestroy() {
        if (stopReceiverRegistered) {
            unregisterReceiver(scheduledStopReceiver)
            stopReceiverRegistered = false
        }
        if (notificationVolumeReceiverRegistered) {
            unregisterReceiver(notificationVolumeReceiver)
            notificationVolumeReceiverRegistered = false
        }
        if (notificationActionReceiverRegistered) {
            unregisterReceiver(notificationActionReceiver)
            notificationActionReceiverRegistered = false
        }
        super.onDestroy()
    }

    private fun requestAudioRecording(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error(
                "UNSUPPORTED_ANDROID_VERSION",
                "ضبط صدای خروجی به Android 10 یا بالاتر نیاز دارد.",
                null
            )
            return
        }
        if (pendingRecordingResult != null) {
            result.error("RECORDING_REQUEST_PENDING", "درخواست ضبط قبلی هنوز باز است.", null)
            return
        }
        pendingRecordingResult = result
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(
                arrayOf(Manifest.permission.RECORD_AUDIO),
                audioRecordPermissionRequest
            )
        } else {
            launchProjectionConsent()
        }
    }

    private fun launchProjectionConsent() {
        try {
            val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            startActivityForResult(manager.createScreenCaptureIntent(), requestProjection)
        } catch (error: Exception) {
            pendingRecordingResult?.error("PROJECTION_REQUEST_FAILED", error.message, null)
            pendingRecordingResult = null
        }
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingFolderResult != null) {
            result.error("PICK_IN_PROGRESS", "A folder selection is already open.", null)
            return
        }
        pendingFolderResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
            )
        }
        try {
            startActivityForResult(intent, requestFolder)
        } catch (error: Exception) {
            pendingFolderResult = null
            result.error("PICK_FAILED", error.message, null)
        }
    }

    @Deprecated("Deprecated in Android API; required for FlutterActivity result forwarding")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == requestProjection) {
            val callback = pendingRecordingResult
            pendingRecordingResult = null
            if (callback == null) return
            if (resultCode != RESULT_OK || data == null) {
                callback.success(false)
                return
            }
            try {
                val serviceIntent = Intent(this, AudioPlaybackCaptureService::class.java).apply {
                    action = AudioPlaybackCaptureService.ACTION_START
                    putExtra(AudioPlaybackCaptureService.EXTRA_RESULT_CODE, resultCode)
                    putExtra(AudioPlaybackCaptureService.EXTRA_RESULT_DATA, data)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    startForegroundService(serviceIntent)
                } else {
                    startService(serviceIntent)
                }
                callback.success(true)
            } catch (error: Exception) {
                callback.error("RECORDING_START_FAILED", error.message, null)
            }
            return
        }
        if (requestCode != requestFolder) return

        val callback = pendingFolderResult
        pendingFolderResult = null
        if (callback == null) return
        if (resultCode != RESULT_OK || data?.data == null) {
            callback.success(null)
            return
        }

        val treeUri = data.data!!
        val grantedFlags = data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        try {
            contentResolver.takePersistableUriPermission(treeUri, grantedFlags)
            val folder = DocumentFile.fromTreeUri(this, treeUri)
            callback.success(
                mapOf(
                    "uri" to treeUri.toString(),
                    "name" to (folder?.name ?: "پوشه انتخاب‌شده")
                )
            )
        } catch (error: Exception) {
            callback.error("PERMISSION_FAILED", error.message, null)
        }
    }

    private fun renameItem(path: String, requestedName: String): Map<String, String> {
        val trimmed = requestedName.trim()
        require(trimmed.isNotEmpty()) { "نام فایل نمی‌تواند خالی باشد." }
        require(!trimmed.contains('/') && !trimmed.contains('\\')) {
            "نام فایل نباید شامل جداکننده مسیر باشد."
        }

        val sourceUri = Uri.parse(path)
        if (sourceUri.scheme == "content") {
            val documentUri = if (DocumentsContract.isTreeUri(sourceUri)) {
                DocumentsContract.buildDocumentUriUsingTree(
                    sourceUri,
                    DocumentsContract.getTreeDocumentId(sourceUri)
                )
            } else {
                sourceUri
            }
            val currentName = queryDisplayName(documentUri)
                ?: throw IllegalStateException("نام فعلی فایل از ارائه‌دهنده دریافت نشد.")
            val extension = currentName.substringAfterLast('.', "").let {
                if (currentName.contains('.') && it.isNotEmpty()) ".$it" else ""
            }
            val finalName = if (extension.isNotEmpty() &&
                !trimmed.endsWith(extension, ignoreCase = true)
            ) "$trimmed$extension" else trimmed
            val renamedUri = DocumentsContract.renameDocument(
                contentResolver,
                documentUri,
                finalName
            ) ?: throw IllegalStateException("مدیریت فایل اجازه تغییر نام این مورد را نداد.")
            return mapOf("path" to renamedUri.toString(), "name" to finalName)
        }

        val source = java.io.File(path)
        if (!source.exists()) throw IllegalStateException("فایل اصلی پیدا نشد.")
        val currentName = source.name
        val extension = currentName.substringAfterLast('.', "").let {
            if (currentName.contains('.') && it.isNotEmpty()) ".$it" else ""
        }
        val finalName = if (extension.isNotEmpty() &&
            !trimmed.endsWith(extension, ignoreCase = true)
        ) "$trimmed$extension" else trimmed
        val destination = java.io.File(source.parentFile, finalName)
        if (destination.exists()) throw IllegalStateException("فایلی با این نام از قبل وجود دارد.")
        if (!source.renameTo(destination)) {
            throw IllegalStateException("سیستم‌عامل نتوانست نام فایل را تغییر دهد.")
        }
        return mapOf("path" to destination.absolutePath, "name" to finalName)
    }

    private fun queryDisplayName(uri: Uri): String? {
        contentResolver.query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null
        )?.use { cursor ->
            if (cursor.moveToFirst()) return cursor.getString(0)
        }
        return null
    }

    private fun listFolders(treeUriValue: String): List<Map<String, String>> {
        val treeUri = Uri.parse(treeUriValue)
        val root = DocumentFile.fromTreeUri(this, treeUri)
            ?: throw IllegalStateException("پوشه انتخاب‌شده قابل دسترسی نیست.")
        val authority = treeUri.authority
            ?: throw IllegalStateException("شناسه ارائه‌دهنده پوشه معتبر نیست.")
        val folders = mutableListOf<Map<String, String>>()
        folders.add(
            mapOf(
                "uri" to treeUri.toString(),
                "name" to (root.name ?: "پوشه اصلی"),
                "relativePath" to ""
            )
        )

        fun visit(directory: DocumentFile, relativePath: String) {
            directory.listFiles()
                .filter { it.isDirectory }
                .forEach { child ->
                    val childName = child.name ?: return@forEach
                    val documentId = DocumentsContract.getDocumentId(child.uri)
                    val childTreeUri = DocumentsContract.buildTreeDocumentUri(
                        authority,
                        documentId
                    )
                    val childRelativePath = if (relativePath.isEmpty()) {
                        "$childName/"
                    } else {
                        "$relativePath$childName/"
                    }
                    folders.add(
                        mapOf(
                            "uri" to childTreeUri.toString(),
                            "name" to childName,
                            "relativePath" to childRelativePath
                        )
                    )
                    visit(child, childRelativePath)
                }
        }

        visit(root, "")
        return folders
    }

    private fun scanFolders(folderUris: List<String>): List<Map<String, String>> {
        val libraryDirectory = File(filesDir, "library_tracks")
        if (!libraryDirectory.exists() && !libraryDirectory.mkdirs()) {
            throw IllegalStateException("فضای ذخیره‌سازی کتابخانه ساخته نشد.")
        }
        val found = linkedMapOf<String, Map<String, String>>()
        folderUris.forEach { value ->
            val root = DocumentFile.fromTreeUri(this, Uri.parse(value)) ?: return@forEach
            scanDocument(root, found, libraryDirectory, "")
        }
        return found.values.toList()
    }

    private fun scanDocument(
        document: DocumentFile,
        found: MutableMap<String, Map<String, String>>,
        libraryDirectory: File,
        relativeFolderPath: String
    ) {
        if (document.isDirectory) {
            document.listFiles().forEach { child ->
                val childName = child.name ?: return@forEach
                val childPath = if (child.isDirectory) {
                    if (relativeFolderPath.isEmpty()) "$childName/"
                    else "$relativeFolderPath$childName/"
                } else relativeFolderPath
                scanDocument(child, found, libraryDirectory, childPath)
            }
            return
        }
        if (!document.isFile) return
        val name = document.name ?: return
        val extension = name.substringAfterLast('.', "").lowercase()
        if (extension !in setOf("mp3", "wav", "flac", "aac", "m4a")) return
        val sourceUri = document.uri.toString()
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(sourceUri.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> (byte.toInt() and 0xff).toString(16).padStart(2, '0') }
        val destination = File(libraryDirectory, "$digest.$extension")
        if (!destination.exists() || destination.length() == 0L) {
            val temporary = File(libraryDirectory, "$digest.$extension.tmp")
            try {
                val input = contentResolver.openInputStream(document.uri) ?: return
                input.use { source ->
                    temporary.outputStream().use { output -> source.copyTo(output) }
                }
                if (!temporary.renameTo(destination)) {
                    temporary.copyTo(destination, overwrite = true)
                    temporary.delete()
                }
            } catch (error: Exception) {
                temporary.delete()
                return
            }
        }
        if (destination.exists() && destination.length() > 0L) {
            val localPath = destination.absolutePath
            found[localPath] = mapOf(
                "uri" to localPath,
                "name" to name,
                "sourceUri" to sourceUri,
                "relativePath" to relativeFolderPath
            )
        }
    }
}
