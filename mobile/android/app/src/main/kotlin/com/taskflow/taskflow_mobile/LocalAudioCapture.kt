package com.taskflow.taskflow_mobile

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Captures 16 kHz mono PCM16 microphone audio for the on-device Whisper
 * pipeline and writes it to an app-private WAV file.
 *
 * Recording is endpointed locally with an optional Silero VAD model and an
 * adaptive energy detector fallback: capture starts as soon as speech is
 * heard, stops after a short silence, and never exceeds the requested timeout.
 * The captured audio stays in app-private cache storage and is only ever read
 * by the local recognizer. Audio is discarded when listening is cancelled or
 * speech never starts.
 */
internal class LocalAudioCapture(private val context: Context) {
    class CaptureException(val code: String, override val message: String) : Exception(message)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val cancelled = AtomicBoolean(false)
    private val finishRequested = AtomicBoolean(false)
    private val delivered = AtomicBoolean(false)

    @Volatile
    private var recorder: AudioRecord? = null

    @Volatile
    private var started = false

    @Volatile
    private var outputFile: File? = null

    private var worker: Thread? = null
    private var sequence = 0L

    interface Callback {
        fun onCaptured(file: File, durationMs: Long, sampleRate: Int)
        fun onError(code: String, message: String)
    }

    fun start(timeoutMs: Long, callback: Callback) {
        if (started) throw CaptureException("capture_active", "The microphone is already in use.")
        if (
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            throw CaptureException(
                "microphone_permission",
                "Microphone permission is required to talk to the assistant.",
            )
        }
        started = true
        val timeout = timeoutMs.coerceIn(5_000L, 60_000L)
        val session = ++sequence
        val thread = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            var file: File? = null
            var record: AudioRecord? = null
            var stream: FileOutputStream? = null
            var sileroVad: SileroVad? = null
            try {
                val dir = File(context.cacheDir, AUDIO_DIR).apply { mkdirs() }
                sweepOldFiles(dir)
                file = File(dir, "turn_${System.currentTimeMillis()}_$session.wav")
                outputFile = file
                stream = FileOutputStream(file)
                // Reserve the 44-byte RIFF header; it is patched once the
                // exact sample count is known.
                stream.write(ByteArray(WAV_HEADER_SIZE))

                val minBuffer = AudioRecord.getMinBufferSize(
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                )
                val bufferBytes = if (minBuffer > 0) max(minBuffer, FRAME_SAMPLES * 2 * 4) else FRAME_SAMPLES * 8
                record = AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    SAMPLE_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    bufferBytes,
                )
                if (record.state != AudioRecord.STATE_INITIALIZED) {
                    throw CaptureException(
                        "microphoneBusy",
                        "The microphone is unavailable. Close other recording apps and try again.",
                    )
                }
                recorder = record
                if (cancelled.get()) return@Thread
                record.startRecording()
                if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    throw CaptureException(
                        "microphoneBusy",
                        "The microphone is unavailable. Close other recording apps and try again.",
                    )
                }

                val frame = ShortArray(FRAME_SAMPLES)
                val bytes = ByteArray(FRAME_SAMPLES * 2)
                val vadInput = FloatArray(VAD_WINDOW_SIZE)
                var vadFill = 0
                sileroVad = SileroVad.tryCreate(context)
                var totalSamples = 0L
                var speechStarted = false
                var speechStartMs = 0L
                var lastVoiceMs = 0L
                var noiseFloor = 0.0
                var result: Triple<Boolean, String, String>? = null

                while (!cancelled.get() && !finishRequested.get()) {
                    val read = record.read(frame, 0, FRAME_SAMPLES)
                    if (read < 0) {
                        if (finishRequested.get()) break
                        throw CaptureException(
                            "sttAudio",
                            "The microphone stopped unexpectedly. Please try again.",
                        )
                    }
                    if (read == 0) {
                        if (finishRequested.get()) break
                        continue
                    }

                    var sumSquares = 0.0
                    var frameVadMax = -1f
                    for (i in 0 until read) {
                        val sample = frame[i]
                        sumSquares += (sample * sample).toDouble()
                        bytes[i * 2] = (sample.toInt() and 0xFF).toByte()
                        bytes[i * 2 + 1] = ((sample.toInt() shr 8) and 0xFF).toByte()
                        val vad = sileroVad
                        if (vad != null) {
                            vadInput[vadFill++] = sample / 32768f
                            if (vadFill == VAD_WINDOW_SIZE) {
                                val probability = vad.probability(vadInput)
                                if (probability == null) {
                                    vad.close()
                                    sileroVad = null
                                } else if (probability > frameVadMax) {
                                    frameVadMax = probability
                                }
                                vadFill = 0
                            }
                        }
                    }
                    stream.write(bytes, 0, read * 2)
                    totalSamples += read
                    val totalMs = totalSamples * 1000L / SAMPLE_RATE
                    val rms = sqrt(sumSquares / read)
                    val threshold = max(320.0, noiseFloor * 2.4 + 90.0)
                    val vadReady = sileroVad != null && frameVadMax >= 0f
                    // Hybrid endpointing: Silero catches quiet speech while
                    // the adaptive energy check keeps loud speech reliable if
                    // the optional model is missing or misses a syllable.
                    val energySpeech = rms >= threshold
                    val energyContinue = rms >= threshold * 0.8
                    val isVoice = if (vadReady) {
                        frameVadMax >= VAD_START_THRESHOLD || energySpeech
                    } else {
                        energySpeech
                    }
                    val continuesVoice = if (vadReady) {
                        frameVadMax >= VAD_CONTINUE_THRESHOLD || energyContinue
                    } else {
                        energyContinue
                    }

                    if (!speechStarted) {
                        if (isVoice) {
                            speechStarted = true
                            speechStartMs = totalMs
                            lastVoiceMs = totalMs
                        } else {
                            // Track a slow background noise floor so steady
                            // fan/road noise does not keep the mic open.
                            noiseFloor = if (noiseFloor <= 0.0) {
                                rms
                            } else {
                                noiseFloor * 0.97 + rms * 0.03
                            }
                        }
                    } else if (continuesVoice) {
                        lastVoiceMs = totalMs
                    }

                    if (speechStarted) {
                        val sinceVoice = totalMs - lastVoiceMs
                        val speechDuration = totalMs - speechStartMs
                        if (speechDuration >= MIN_SPEECH_MS && sinceVoice >= SILENCE_END_MS) {
                            result = Triple(true, "", "")
                            break
                        }
                    }
                    if (totalMs >= timeout) {
                        if (speechStarted && totalMs - speechStartMs >= MIN_SPEECH_MS) {
                            result = Triple(true, "", "")
                        } else {
                            result = Triple(
                                false,
                                "noSpeech",
                                "I didn't hear anything. Tap Talk and try again.",
                            )
                        }
                        break
                    }
                }

                if (cancelled.get()) return@Thread

                val attemptedFinish = finishRequested.get()
                val outcome = result ?: run {
                    val totalMs = totalSamples * 1000L / SAMPLE_RATE
                    if (totalMs >= MIN_EARLY_FINISH_MS) {
                        Triple(true, "", "")
                    } else {
                        Triple(
                            false,
                            "noSpeech",
                            "I didn't hear anything. Tap Talk and try again.",
                        )
                    }
                }
                if (!outcome.first) {
                    file.delete()
                    file = null
                    deliverError(session, outcome.second, outcome.third, callback)
                    return@Thread
                }
                stream.flush()
                stream.close()
                stream = null
                val durationMs = totalSamples * 1000L / SAMPLE_RATE
                writeWavHeader(file, totalSamples)
                outputFile = null
                if (cancelled.get()) {
                    file.delete()
                    return@Thread
                }
                val finishedFile = file
                file = null
                deliverCaptured(session, finishedFile!!, durationMs, callback)
                if (attemptedFinish) {
                    Log.d(TAG, "Local capture finished early (${durationMs}ms)")
                }
            } catch (error: CaptureException) {
                file?.delete()
                file = null
                deliverError(session, error.code, error.message, callback)
            } catch (error: Exception) {
                if (!cancelled.get()) {
                    Log.w(TAG, "Local capture failed (${error.javaClass.simpleName})")
                    file?.delete()
                    file = null
                    deliverError(
                        session,
                        "sttAudio",
                        "The microphone could not record audio. Please try again.",
                        callback,
                    )
                } else {
                    file?.delete()
                }
            } finally {
                try {
                    stream?.close()
                } catch (_: Exception) {
                    // Ignore teardown races.
                }
                try {
                    record?.stop()
                } catch (_: Exception) {
                    // The recorder may not have started.
                }
                try {
                    record?.release()
                } catch (_: Exception) {
                    // Ignore teardown races.
                }
                try {
                    sileroVad?.close()
                } catch (_: Exception) {
                    // Ignore teardown races.
                }
                if (recorder === record) recorder = null
            }
        }, "LocalAudioCapture")
        worker = thread
        try {
            thread.start()
        } catch (error: Exception) {
            started = false
            worker = null
            callback.onError(
                "sttAudio",
                "The microphone could not start. Please try again.",
            )
        }
    }

    /** Stops recording early and delivers the captured audio if there is any. */
    fun stopEarly() {
        finishRequested.set(true)
        try {
            recorder?.stop()
        } catch (_: Exception) {
            // Read loop also exits via the flag.
        }
    }

    /** Cancels recording and discards any buffered audio. */
    fun cancel() {
        if (!cancelled.compareAndSet(false, true)) return
        try {
            recorder?.stop()
        } catch (_: Exception) {
            // The recorder may not have started.
        }
        outputFile?.delete()
        outputFile = null
        val thread = worker
        worker = null
        if (thread != null && thread !== Thread.currentThread()) {
            try {
                thread.join(400L)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private fun deliverCaptured(
        session: Long,
        file: File,
        durationMs: Long,
        callback: Callback,
    ) {
        if (cancelled.get() || session != sequence) {
            file.delete()
            return
        }
        if (!delivered.compareAndSet(false, true)) {
            file.delete()
            return
        }
        mainHandler.post {
            if (cancelled.get()) {
                file.delete()
                return@post
            }
            callback.onCaptured(file, durationMs, SAMPLE_RATE)
        }
    }

    private fun deliverError(
        session: Long,
        code: String,
        message: String,
        callback: Callback,
    ) {
        if (cancelled.get() || session != sequence) return
        if (!delivered.compareAndSet(false, true)) return
        mainHandler.post {
            if (!cancelled.get()) callback.onError(code, message)
        }
    }

    private fun writeWavHeader(file: File, samples: Long) {
        val dataBytes = samples * 2
        val riffSize = 36 + dataBytes
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.writeBytes("RIFF")
            raf.write(intToLittleEndian(riffSize.toInt()))
            raf.writeBytes("WAVE")
            raf.writeBytes("fmt ")
            raf.write(intToLittleEndian(16))
            raf.write(shortToLittleEndian(1)) // PCM
            raf.write(shortToLittleEndian(1)) // mono
            raf.write(intToLittleEndian(SAMPLE_RATE))
            raf.write(intToLittleEndian(SAMPLE_RATE * 2))
            raf.write(shortToLittleEndian(2))
            raf.write(shortToLittleEndian(16))
            raf.writeBytes("data")
            raf.write(intToLittleEndian(dataBytes.toInt()))
        }
    }

    private fun intToLittleEndian(value: Int): ByteArray = byteArrayOf(
        (value and 0xFF).toByte(),
        ((value shr 8) and 0xFF).toByte(),
        ((value shr 16) and 0xFF).toByte(),
        ((value shr 24) and 0xFF).toByte(),
    )

    private fun shortToLittleEndian(value: Int): ByteArray = byteArrayOf(
        (value and 0xFF).toByte(),
        ((value shr 8) and 0xFF).toByte(),
    )

    private fun sweepOldFiles(dir: File) {
        try {
            val cutoff = System.currentTimeMillis() - AUDIO_RETENTION_MS
            var kept = 0
            val files = dir.listFiles() ?: return
            files.sortByDescending { it.lastModified() }
            for (item in files) {
                if (!item.isFile) continue
                if (item.lastModified() < cutoff || kept >= MAX_RETAINED_FILES) {
                    item.delete()
                } else {
                    kept++
                }
            }
        } catch (_: Exception) {
            // Best-effort cache cleanup.
        }
    }

    companion object {
        private const val TAG = "LocalAudioCapture"
        const val AUDIO_DIR = "assistant_audio"
        const val SAMPLE_RATE = 16_000
        const val WAV_HEADER_SIZE = 44
        private const val FRAME_SAMPLES = 1_600 // 100 ms at 16 kHz
        private const val VAD_WINDOW_SIZE = 512 // Silero VAD window at 16 kHz
        private const val VAD_START_THRESHOLD = 0.5f
        private const val VAD_CONTINUE_THRESHOLD = 0.35f
        private const val SILENCE_END_MS = 700L
        private const val MIN_SPEECH_MS = 220L
        private const val MIN_EARLY_FINISH_MS = 450L
        private const val AUDIO_RETENTION_MS = 60L * 60L * 1000L
        private const val MAX_RETAINED_FILES = 8

        @SuppressLint("Unused")
        fun cleanCache(context: Context) {
            try {
                val dir = File(context.cacheDir, AUDIO_DIR)
                if (!dir.exists()) return
                val cutoff = System.currentTimeMillis() - AUDIO_RETENTION_MS
                dir.listFiles()?.forEach { file ->
                    if (file.isFile && file.lastModified() < cutoff) file.delete()
                }
            } catch (_: Exception) {
                // Best-effort cleanup.
            }
        }

        fun describe(files: File?): String =
            files?.let { String.format(Locale.US, "%s (%d bytes)", it.name, it.length()) }
                ?: "none"
    }
}
