package com.mhasanzare82.audioplayerv2

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioPlaybackCaptureConfiguration
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.provider.MediaStore
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class AudioPlaybackCaptureService : Service() {
    companion object {
        const val ACTION_START = "com.mhasanzare82.audioplayer.RECORD_START"
        const val EXTRA_RESULT_CODE = "projection_result_code"
        const val EXTRA_RESULT_DATA = "projection_result_data"

        @Volatile
        private var activeService: AudioPlaybackCaptureService? = null

        @Volatile
        var lastErrorMessage: String? = null
            private set

        fun stopAndGetSavedUri(): String? = activeService?.finishRecording()
    }

    private val notificationId = 7410
    private val notificationChannelId = "audio_recording"
    private val sampleRate = 44100
    private val channelCount = 2
    private val bytesPerSample = 2
    private val isRecording = AtomicBoolean(false)
    @Volatile private var captureThread: Thread? = null
    @Volatile private var audioRecord: AudioRecord? = null
    @Volatile private var projection: MediaProjection? = null
    @Volatile private var pcmFile: File? = null
    @Volatile private var savedUri: String? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != ACTION_START) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        try {
            lastErrorMessage = null
            startRecording(intent)
        } catch (error: Exception) {
            lastErrorMessage = error.message ?: "راه‌اندازی ضبط صدای خروجی ناموفق بود."
            isRecording.set(false)
            audioRecord?.release()
            audioRecord = null
            projection?.stop()
            projection = null
            pcmFile?.delete()
            pcmFile = null
            activeService = null
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun startRecording(intent: Intent) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            throw IllegalStateException("ضبط صدای خروجی به Android 10 یا بالاتر نیاز دارد.")
        }
        createNotificationChannel()
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                notificationId,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            )
        } else {
            startForeground(notificationId, notification)
        }

        val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, 0)
        val resultData = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(EXTRA_RESULT_DATA, Intent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(EXTRA_RESULT_DATA)
        } ?: throw IllegalStateException("مجوز ضبط اندروید دریافت نشد.")

        val manager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val mediaProjection = manager.getMediaProjection(resultCode, resultData)
            ?: throw IllegalStateException("شروع ضبط صدای خروجی ممکن نشد.")
        projection = mediaProjection
        mediaProjection.registerCallback(object : MediaProjection.Callback() {
            override fun onStop() {
                Thread { finishRecording() }.start()
            }
        }, Handler(Looper.getMainLooper()))

        val captureConfig = AudioPlaybackCaptureConfiguration.Builder(mediaProjection)
            .addMatchingUid(Process.myUid())
            .build()
        val audioFormat = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(sampleRate)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()
        val minimumBuffer = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_STEREO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minimumBuffer <= 0) {
            throw IllegalStateException("تنظیمات ضبط صدا در این دستگاه پشتیبانی نمی‌شود.")
        }
        val recorder = AudioRecord.Builder()
            .setAudioFormat(audioFormat)
            .setBufferSizeInBytes(maxOf(minimumBuffer * 2, sampleRate * channelCount * bytesPerSample))
            .setAudioPlaybackCaptureConfig(captureConfig)
            .build()
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            throw IllegalStateException("راه‌اندازی ضبط‌کنندهٔ صدای خروجی ناموفق بود.")
        }

        val temporaryFile = File(cacheDir, "audio_capture_" + System.currentTimeMillis() + ".pcm")
        pcmFile = temporaryFile
        audioRecord = recorder
        activeService = this
        isRecording.set(true)
        recorder.startRecording()
        captureThread = Thread {
            val buffer = ByteArray(maxOf(minimumBuffer, 8192))
            try {
                BufferedOutputStream(temporaryFile.outputStream()).use { output ->
                    while (isRecording.get()) {
                        val count = recorder.read(buffer, 0, buffer.size)
                        if (count > 0) output.write(buffer, 0, count)
                    }
                }
            } catch (error: Exception) {
                lastErrorMessage = error.message ?: "خواندن صدای خروجی ناموفق بود."
            }
        }.apply {
            name = "AudioPlaybackCapture"
            start()
        }
    }

    @Synchronized
    fun finishRecording(): String? {
        if (!isRecording.getAndSet(false)) return savedUri
        try {
            audioRecord?.let { recorder ->
                try {
                    recorder.stop()
                } catch (_: Exception) {
                }
            }
            captureThread?.join(2500)
            audioRecord?.release()
            audioRecord = null
            captureThread = null
            projection?.stop()
            projection = null

            val source = pcmFile
            if (source != null && source.exists() && source.length() > 0L) {
                savedUri = publishWaveFile(source)
            }
            source?.delete()
        } catch (error: Exception) {
            lastErrorMessage = error.message ?: "ذخیرهٔ فایل ضبط‌شده ناموفق بود."
            savedUri = null
        } finally {
            activeService = null
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        return savedUri
    }

    private fun publishWaveFile(source: File): String? {
        val date = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DISPLAY_NAME, "ضبط_$date.wav")
            put(MediaStore.Audio.Media.MIME_TYPE, "audio/wav")
            put(
                MediaStore.Audio.Media.RELATIVE_PATH,
                Environment.DIRECTORY_MUSIC + "/ضبط‌ها"
            )
            put(MediaStore.Audio.Media.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, values)
            ?: return null
        try {
            contentResolver.openOutputStream(uri, "w")?.use { rawOutput ->
                val output = BufferedOutputStream(rawOutput)
                val dataLength = source.length()
                output.write(createWaveHeader(dataLength))
                BufferedInputStream(FileInputStream(source)).use { input ->
                    input.copyTo(output)
                }
                output.flush()
            } ?: throw IllegalStateException("ذخیرهٔ فایل ضبط‌شده ممکن نشد.")
            val completed = ContentValues().apply {
                put(MediaStore.Audio.Media.IS_PENDING, 0)
            }
            contentResolver.update(uri, completed, null, null)
            return uri.toString()
        } catch (error: Exception) {
            contentResolver.delete(uri, null, null)
            throw error
        }
    }

    private fun createWaveHeader(dataLength: Long): ByteArray {
        val byteRate = sampleRate * channelCount * bytesPerSample
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt((36L + dataLength).coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1)
        header.putShort(channelCount.toShort())
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort((channelCount * bytesPerSample).toShort())
        header.putShort(16)
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(dataLength.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
        return header.array()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    notificationChannelId,
                    "ضبط صدای پلیر",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "نمایش وضعیت ضبط صدای خروجی پلیر"
                }
            )
        }
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, notificationChannelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("ضبط صدای پلیر فعال است")
            .setContentText("صدای خروجی پلیرهای برنامه در حال ضبط است")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()
    }

    override fun onDestroy() {
        if (isRecording.get()) finishRecording()
        super.onDestroy()
    }
}