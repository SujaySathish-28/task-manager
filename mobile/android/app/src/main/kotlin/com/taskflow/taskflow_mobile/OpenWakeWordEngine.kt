package com.taskflow.taskflow_mobile

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import java.io.IOException
import java.nio.FloatBuffer

/**
 * On-device openWakeWord pipeline (mel spectrogram → speech embedding → wake
 * word classifier) using ONNX Runtime.
 *
 * This is a minimal, session-reusing adaptation of the openWakeWord streaming
 * pipeline and the Apache-2.0 Android ports:
 *  - https://github.com/dscripka/openWakeWord (Apache-2.0; pre-trained model
 *    weights are CC BY-NC-SA 4.0)
 *  - https://github.com/msnilsen/openwakeword-android (Apache-2.0)
 *  - https://github.com/Re-MENTIA/openwakeword-android-kt (Apache-2.0)
 *
 * Only the bundled "Hey Jarvis" model is used by Taskflow. Audio is processed
 * locally on a dedicated thread; no audio ever leaves the device.
 */
internal class OpenWakeWordEngine(
    private val context: Context,
    private val wakeWordAssetPath: String,
    private val threshold: Float = 0.5f,
    private val debounceMs: Long = 2_500L,
) {
    class WakeWordException(
        val code: String,
        override val message: String,
    ) : Exception(message)

    private val mainHandler = Handler(Looper.getMainLooper())

    private var ortEnv: OrtEnvironment? = null
    private var melSpecSession: OrtSession? = null
    private var embeddingSession: OrtSession? = null
    private var wakeWordSession: OrtSession? = null
    private var melSpecInputName: String = "input"
    private var embeddingInputName: String = "input_1"
    private var wakeWordInputName: String = "input"

    private val rawBuffer = FloatArray(SAMPLE_RATE * RAW_BUFFER_SECONDS)
    private var rawWritePos = 0
    private var rawTotalWritten = 0L
    private val melBuffer = ArrayDeque<FloatArray>()
    private val featureBuffer = ArrayDeque<FloatArray>()
    private var predictionCount = 0

    private var audioRecord: android.media.AudioRecord? = null
    private var processingThread: Thread? = null

    @Volatile
    private var isRunning = false

    @Volatile
    private var isReleased = false

    @Volatile
    private var runGeneration = 0L

    private var onDetected: (() -> Unit)? = null
    private var onError: ((String, String) -> Unit)? = null
    private var lastDetectionTime = 0L
    private var windowMaxScore = 0f
    private var lastScoreLogAt = 0L

    init {
        loadModels()
    }

    /**
     * Starts capturing and processing audio. Detection and error callbacks are
     * delivered on the main thread. Can be called again after [stop] to resume
     * with the same loaded models.
     */
    fun start(
        onDetected: () -> Unit,
        onError: (String, String) -> Unit,
    ) {
        if (isReleased) {
            throw WakeWordException(
                "wakeWordUnavailable",
                "The wake-word engine has been released. Start listening again.",
            )
        }
        if (isRunning) return
        if (
            context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            throw WakeWordException(
                "microphone_permission",
                "Microphone permission is required for wake-word listening.",
            )
        }

        this.onDetected = onDetected
        this.onError = onError
        resetBuffers()
        lastDetectionTime = 0L
        isRunning = true
        val generation = ++runGeneration

        val thread = Thread({
            android.os.Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
            try {
                val record = createAudioRecord()
                audioRecord = record
                record.startRecording()
                if (record.recordingState != android.media.AudioRecord.RECORDSTATE_RECORDING) {
                    throw WakeWordException(
                        "microphoneBusy",
                        "The microphone is unavailable. Close other recording apps and try again.",
                    )
                }
                val frame = ShortArray(FRAME_SAMPLES)
                while (isRunning && runGeneration == generation) {
                    val read = record.read(frame, 0, FRAME_SAMPLES)
                    if (read < 0) {
                        if (!isRunning || runGeneration != generation) break
                        throw WakeWordException(
                            "microphoneBusy",
                            "The microphone is unavailable. Close other recording apps and try again.",
                        )
                    }
                    if (read != FRAME_SAMPLES) continue
                    processFrame(frame, generation)
                }
            } catch (error: WakeWordException) {
                failOnWorker(generation, error.code, error.message)
            } catch (error: Throwable) {
                if (isRunning && runGeneration == generation) {
                    Log.w(TAG, "Wake-word engine stopped (${error.javaClass.simpleName})")
                    failOnWorker(
                        generation,
                        "wakeWordStartFailed",
                        "Wake-word listening could not start. Try again.",
                    )
                }
            } finally {
                releaseAudioRecord()
            }
        }, "OpenWakeWordEngine")
        processingThread = thread
        try {
            thread.start()
        } catch (error: Exception) {
            isRunning = false
            processingThread = null
            this.onDetected = null
            this.onError = null
            throw WakeWordException(
                "wakeWordStartFailed",
                "Wake-word listening could not start. Try again.",
            )
        }
    }

    /** Stops capturing audio while keeping the loaded models for a later start. */
    fun stop() {
        isRunning = false
        runGeneration++
        mainHandler.removeCallbacksAndMessages(null)
        try {
            audioRecord?.stop()
        } catch (_: Exception) {
            // The recorder may not have started yet.
        }
        val thread = processingThread
        processingThread = null
        if (thread != null && thread !== Thread.currentThread()) {
            try {
                thread.join(2_000L)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
            if (thread.isAlive) {
                Log.w(TAG, "Wake-word audio thread did not stop in time")
            }
        }
        onDetected = null
        onError = null
        mainHandler.removeCallbacksAndMessages(null)
    }

    /** Stops and frees all ONNX Runtime resources. Cannot be reused afterwards. */
    fun release() {
        if (isReleased) return
        stop()
        isReleased = true
        closeSession(melSpecSession)
        closeSession(embeddingSession)
        closeSession(wakeWordSession)
        melSpecSession = null
        embeddingSession = null
        wakeWordSession = null
        ortEnv = null
    }

    // ---------------------------------------------------------------------
    // Model loading
    // ---------------------------------------------------------------------

    private fun loadModels() {
        val env = try {
            OrtEnvironment.getEnvironment()
        } catch (error: Throwable) {
            Log.w(TAG, "ONNX Runtime unavailable (${error.javaClass.simpleName}: ${error.message})")
            throw WakeWordException(
                "wakeWordUnavailable",
                "The on-device wake-word engine could not start. Reinstall Taskflow and try again.",
            )
        }
        val options = try {
            OrtSession.SessionOptions().apply {
                setIntraOpNumThreads(1)
                setInterOpNumThreads(1)
            }
        } catch (error: Throwable) {
            Log.w(TAG, "ONNX Runtime session options failed (${error.javaClass.simpleName})")
            throw WakeWordException(
                "wakeWordUnavailable",
                "The on-device wake-word engine could not start. Reinstall Taskflow and try again.",
            )
        }
        try {
            val melSpec = createSession(env, options, MEL_MODEL_ASSET)
            val embedding = createSession(env, options, EMBEDDING_MODEL_ASSET)
            val wakeWord = createSession(env, options, wakeWordAssetPath)
            melSpecSession = melSpec
            embeddingSession = embedding
            wakeWordSession = wakeWord
            ortEnv = env
            melSpecInputName = melSpec.inputNames.firstOrNull() ?: "input"
            embeddingInputName = embedding.inputNames.firstOrNull() ?: "input_1"
            wakeWordInputName = wakeWord.inputNames.firstOrNull() ?: "input"
        } catch (error: Throwable) {
            closeSession(melSpecSession)
            closeSession(embeddingSession)
            closeSession(wakeWordSession)
            melSpecSession = null
            embeddingSession = null
            wakeWordSession = null
            Log.w(
                TAG,
                "Could not load openWakeWord assets (${error.javaClass.simpleName}: ${error.message})",
            )
            if (error is WakeWordException) throw error
            throw WakeWordException(
                "wakeWordUnavailable",
                "The wake-word model could not be loaded. Reinstall Taskflow and try again.",
            )
        } finally {
            try {
                options.close()
            } catch (_: Exception) {
                // Best effort.
            }
        }
    }

    private fun createSession(
        env: OrtEnvironment,
        options: OrtSession.SessionOptions,
        assetPath: String,
    ): OrtSession {
        val bytes = try {
            context.assets.open(assetPath).use { it.readBytes() }
        } catch (error: IOException) {
            throw WakeWordException(
                "wakeWordUnavailable",
                "The wake-word model is missing from this build. Reinstall Taskflow and try again.",
            )
        }
        return env.createSession(bytes, options)
    }

    private fun closeSession(session: OrtSession?) {
        if (session == null) return
        try {
            session.close()
        } catch (error: Exception) {
            Log.w(TAG, "Could not close wake-word session (${error.javaClass.simpleName})")
        }
    }

    // ---------------------------------------------------------------------
    // Audio capture
    // ---------------------------------------------------------------------

    private fun createAudioRecord(): android.media.AudioRecord {
        val minBuffer = android.media.AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            android.media.AudioFormat.CHANNEL_IN_MONO,
            android.media.AudioFormat.ENCODING_PCM_16BIT,
        )
        if (
            minBuffer == android.media.AudioRecord.ERROR_BAD_VALUE ||
            minBuffer == android.media.AudioRecord.ERROR
        ) {
            throw WakeWordException(
                "microphoneBusy",
                "The microphone is unavailable. Close other recording apps and try again.",
            )
        }
        val bufferSize = maxOf(minBuffer, FRAME_SAMPLES * 4)
        val sources = intArrayOf(
            android.media.MediaRecorder.AudioSource.VOICE_RECOGNITION,
            android.media.MediaRecorder.AudioSource.MIC,
        )
        for (source in sources) {
            val record = try {
                android.media.AudioRecord(
                    source,
                    SAMPLE_RATE,
                    android.media.AudioFormat.CHANNEL_IN_MONO,
                    android.media.AudioFormat.ENCODING_PCM_16BIT,
                    bufferSize,
                )
            } catch (error: Exception) {
                Log.w(TAG, "AudioRecord init failed for source $source (${error.javaClass.simpleName})")
                continue
            }
            if (record.state == android.media.AudioRecord.STATE_INITIALIZED) {
                return record
            }
            try {
                record.release()
            } catch (_: Exception) {
                // Best effort.
            }
        }
        throw WakeWordException(
            "microphoneBusy",
            "The microphone is unavailable. Close other recording apps and try again.",
        )
    }

    private fun releaseAudioRecord() {
        val record = audioRecord
        audioRecord = null
        if (record == null) return
        try {
            record.stop()
        } catch (_: Exception) {
            // The recorder may not have started.
        }
        try {
            record.release()
        } catch (_: Exception) {
            // Best effort.
        }
    }

    private fun failOnWorker(generation: Long, code: String, message: String) {
        if (!isRunning || runGeneration != generation) return
        isRunning = false
        val callback = onError ?: return
        mainHandler.post {
            if (runGeneration == generation && !isReleased) callback(code, message)
        }
    }

    // ---------------------------------------------------------------------
    // Streaming inference
    // ---------------------------------------------------------------------

    private fun resetBuffers() {
        rawBuffer.fill(0f)
        rawWritePos = 0
        rawTotalWritten = 0L
        predictionCount = 0
        windowMaxScore = 0f
        lastScoreLogAt = 0L

        melBuffer.clear()
        repeat(MEL_WINDOW_FRAMES) { melBuffer.addLast(FloatArray(MEL_BINS) { 1f }) }
        featureBuffer.clear()
        repeat(FEATURE_WINDOW) { featureBuffer.addLast(FloatArray(EMBEDDING_DIM)) }
    }

    private fun processFrame(frame: ShortArray, generation: Long) {
        for (sample in frame) {
            rawBuffer[rawWritePos] = sample.toFloat()
            rawWritePos = (rawWritePos + 1) % rawBuffer.size
        }
        rawTotalWritten += frame.size
        if (rawTotalWritten < FRAME_SAMPLES + MEL_CONTEXT_SAMPLES) return

        val audioSlice = getLastNSamples(FRAME_SAMPLES + MEL_CONTEXT_SAMPLES)
        val newMelFrames = computeMelSpectrogram(audioSlice)
        for (melFrame in newMelFrames) melBuffer.addLast(melFrame)
        while (melBuffer.size > MEL_BUFFER_MAX) melBuffer.removeFirst()

        if (melBuffer.size >= MEL_WINDOW_FRAMES) {
            val melWindow = ArrayList<FloatArray>(MEL_WINDOW_FRAMES)
            for (i in (melBuffer.size - MEL_WINDOW_FRAMES) until melBuffer.size) {
                melWindow.add(melBuffer[i])
            }
            val embedding = computeEmbedding(melWindow)
            featureBuffer.addLast(embedding)
            while (featureBuffer.size > FEATURE_BUFFER_MAX) featureBuffer.removeFirst()
        }

        if (featureBuffer.size < FEATURE_WINDOW) return
        predictionCount++
        if (predictionCount <= SKIP_INITIAL_PREDICTIONS) return

        val features = ArrayList<FloatArray>(FEATURE_WINDOW)
        for (i in (featureBuffer.size - FEATURE_WINDOW) until featureBuffer.size) {
            features.add(featureBuffer[i])
        }
        val score = runWakeWordModel(features)
        if (score > windowMaxScore) windowMaxScore = score
        val now = android.os.SystemClock.elapsedRealtime()
        if (now - lastScoreLogAt >= 1_000L) {
            Log.d(TAG, "max wake score=${"%.3f".format(windowMaxScore)} threshold=$threshold")
            windowMaxScore = 0f
            lastScoreLogAt = now
        }
        if (score < threshold) return

        Log.i(TAG, "Wake word detected (score=${"%.3f".format(score)}, threshold=$threshold)")
        if (now - lastDetectionTime < debounceMs) return
        lastDetectionTime = now
        val callback = onDetected ?: return
        mainHandler.post {
            if (isRunning && runGeneration == generation) callback()
        }
    }

    private fun getLastNSamples(n: Int): FloatArray {
        val result = FloatArray(n)
        val available = minOf(n, rawBuffer.size, rawTotalWritten.toInt())
        var readPos = (rawWritePos - available + rawBuffer.size) % rawBuffer.size
        for (i in 0 until available) {
            result[n - available + i] = rawBuffer[readPos]
            readPos = (readPos + 1) % rawBuffer.size
        }
        return result
    }

    private fun computeMelSpectrogram(audio: FloatArray): List<FloatArray> {
        val env = ortEnv ?: throw inferenceFailure("mel")
        val session = melSpecSession ?: throw inferenceFailure("mel")
        return try {
            OnnxTensor.createTensor(
                env,
                FloatBuffer.wrap(audio),
                longArrayOf(1, audio.size.toLong()),
            ).use { input ->
                session.run(mapOf(melSpecInputName to input)).use { output ->
                    val tensor = output[0] as OnnxTensor
                    val shape = tensor.info.shape
                    if (shape.size < 2) throw inferenceFailure("mel")
                    val numBins = shape[shape.size - 1].toInt()
                    val numFrames = shape[shape.size - 2].toInt()
                    val flat = tensor.floatBuffer
                    ArrayList<FloatArray>(numFrames).also { frames ->
                        for (f in 0 until numFrames) {
                            val melFrame = FloatArray(numBins)
                            for (b in 0 until numBins) {
                                melFrame[b] = flat.get(f * numBins + b) / 10.0f + 2.0f
                            }
                            frames.add(melFrame)
                        }
                    }
                }
            }
        } catch (error: WakeWordException) {
            throw error
        } catch (error: Throwable) {
            Log.w(TAG, "Mel spectrogram inference failed (${error.javaClass.simpleName})")
            throw inferenceFailure("mel")
        }
    }

    private fun computeEmbedding(melWindow: List<FloatArray>): FloatArray {
        val env = ortEnv ?: throw inferenceFailure("embedding")
        val session = embeddingSession ?: throw inferenceFailure("embedding")
        return try {
            val flatData = FloatArray(MEL_WINDOW_FRAMES * MEL_BINS)
            for (i in 0 until MEL_WINDOW_FRAMES) {
                System.arraycopy(melWindow[i], 0, flatData, i * MEL_BINS, MEL_BINS)
            }
            OnnxTensor.createTensor(
                env,
                FloatBuffer.wrap(flatData),
                longArrayOf(1, MEL_WINDOW_FRAMES.toLong(), MEL_BINS.toLong(), 1),
            ).use { input ->
                session.run(mapOf(embeddingInputName to input)).use { output ->
                    val buffer = (output[0] as OnnxTensor).floatBuffer
                    FloatArray(EMBEDDING_DIM) { buffer.get(it) }
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Embedding inference failed (${error.javaClass.simpleName})")
            throw inferenceFailure("embedding")
        }
    }

    private fun runWakeWordModel(features: List<FloatArray>): Float {
        val env = ortEnv ?: throw inferenceFailure("wake")
        val session = wakeWordSession ?: throw inferenceFailure("wake")
        return try {
            val flatData = FloatArray(FEATURE_WINDOW * EMBEDDING_DIM)
            for (i in 0 until FEATURE_WINDOW) {
                System.arraycopy(features[i], 0, flatData, i * EMBEDDING_DIM, EMBEDDING_DIM)
            }
            OnnxTensor.createTensor(
                env,
                FloatBuffer.wrap(flatData),
                longArrayOf(1, FEATURE_WINDOW.toLong(), EMBEDDING_DIM.toLong()),
            ).use { input ->
                session.run(mapOf(wakeWordInputName to input)).use { output ->
                    (output[0] as OnnxTensor).floatBuffer.get(0)
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Wake-word inference failed (${error.javaClass.simpleName})")
            throw inferenceFailure("wake")
        }
    }

    private fun inferenceFailure(stage: String) = WakeWordException(
        "wakeWordInferenceFailed",
        "On-device wake-word detection failed ($stage). Stop and start wake-word listening to try again.",
    )

    companion object {
        private const val TAG = "OpenWakeWordEngine"
        private const val SAMPLE_RATE = 16_000
        private const val FRAME_SAMPLES = 1_280 // 80 ms at 16 kHz
        private const val MEL_CONTEXT_SAMPLES = 480 // 3 mel hops of overlap
        private const val MEL_BINS = 32
        private const val MEL_WINDOW_FRAMES = 76
        private const val EMBEDDING_DIM = 96
        private const val FEATURE_WINDOW = 16
        private const val FEATURE_BUFFER_MAX = 120
        private const val MEL_BUFFER_MAX = 970
        private const val RAW_BUFFER_SECONDS = 10
        private const val SKIP_INITIAL_PREDICTIONS = 24

        const val MEL_MODEL_ASSET = "openwakeword/melspectrogram.onnx"
        const val EMBEDDING_MODEL_ASSET = "openwakeword/embedding_model.onnx"
    }
}
