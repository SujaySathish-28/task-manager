package com.taskflow.taskflow_mobile

import ai.picovoice.porcupine.Porcupine
import ai.picovoice.porcupine.PorcupineException
import ai.picovoice.porcupine.PorcupineManager
import android.Manifest
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.ToneGenerator
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Foreground service that owns all microphone work for the assistant.
 *
 * Wake-word detection (Porcupine) only runs while the service is in the
 * `listening` state. When a keyword is detected the engine is paused before
 * Android's SpeechRecognizer starts, so the microphone is only used by one
 * component at a time. Command audio stays inside the platform speech service;
 * only the final transcript is sent to the voice backend by Flutter.
 */
class AssistantService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var notificationManager: NotificationManager
    private val prefs by lazy {
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    @Volatile
    internal var state: String = STATE_OFF
        private set

    @Volatile
    internal var continuous: Boolean = false
        private set

    @Volatile
    internal var profileId: String = "magnus"
        private set

    @Volatile
    internal var keyword: String = "Magnus"
        private set

    private var accessKey: String = ""
    private var localeTag: String = Locale.getDefault().toLanguageTag()
    private var captureTimeoutMs: Long = 20_000L
    private var sensitivity: Float = 0.5f

    private var porcupineManager: PorcupineManager? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var mediaPlayer: MediaPlayer? = null
    private var replyAudioFile: File? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var audioFocusListener: AudioManager.OnAudioFocusChangeListener? = null

    private var isForeground = false
    private var isStopping = false
    private var turnActive = false
    private var captureCancelled = false
    private var preferOffline = true
    private var retriedOnline = false
    private var lastPartial: String = ""
    private var sessionGeneration = 0L
    private var lastWakeNotificationAt = 0L

    private val captureTimeout = Runnable {
        if (state == STATE_CAPTURING) {
            captureCancelled = true
            speechRecognizer?.cancel()
            destroySpeechRecognizer()
            emitSpeechError(
                "noSpeech",
                "I didn't hear anything. Tap Talk and try again.",
            )
            resumeAfterTurn()
        }
    }

    private val turnTimeout = Runnable {
        if (state == STATE_THINKING || state == STATE_SPEAKING) {
            stopAudioInternal()
            emitSpeechError(
                "turnTimeout",
                "The assistant took too long. Please try again.",
            )
            resumeAfterTurn()
        }
    }

    private val recognitionListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) = Unit

        override fun onBeginningOfSpeech() = Unit

        override fun onRmsChanged(rmsdB: Float) = Unit

        override fun onBufferReceived(buffer: ByteArray?) = Unit

        override fun onEndOfSpeech() {
            if (state == STATE_CAPTURING) {
                setState(STATE_THINKING)
            }
        }

        override fun onError(error: Int) {
            if (state != STATE_CAPTURING && state != STATE_THINKING) return
            if (captureCancelled) return

            val partial = lastPartial.trim()
            if (
                (error == SpeechRecognizer.ERROR_NO_MATCH ||
                    error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) &&
                partial.isNotEmpty()
            ) {
                finishCaptureSuccess(partial)
                return
            }

            if (preferOffline && !retriedOnline && shouldRetryOnline(error)) {
                retriedOnline = true
                preferOffline = false
                destroySpeechRecognizer()
                setState(STATE_CAPTURING)
                startSpeechRecognizer(preferOffline = false)
                return
            }

            val code = when (error) {
                SpeechRecognizer.ERROR_AUDIO -> "sttAudio"
                SpeechRecognizer.ERROR_CLIENT -> "sttFailed"
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "microphonePermission"
                SpeechRecognizer.ERROR_NETWORK,
                SpeechRecognizer.ERROR_NETWORK_TIMEOUT,
                SpeechRecognizer.ERROR_SERVER,
                SpeechRecognizer.ERROR_SERVER_DISCONNECTED,
                SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE,
                SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> "sttNetwork"
                SpeechRecognizer.ERROR_NO_MATCH,
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "noSpeech"
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "microphoneBusy"
                SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> "sttBusy"
                else -> "sttFailed"
            }
            val message = messageForSpeechError(code)
            destroySpeechRecognizer()
            if (code == "microphonePermission") {
                failAndStop(code, message, clearEnabled = true)
            } else {
                emitSpeechError(code, message)
                resumeAfterTurn()
            }
        }

        override fun onPartialResults(partialResults: Bundle?) {
            val text = firstResult(partialResults) ?: return
            lastPartial = text
            if (state == STATE_CAPTURING && AssistantBridge.hasEventSink()) {
                AssistantBridge.sendEvent(
                    mapOf("type" to "partial", "text" to text),
                )
            }
        }

        override fun onResults(results: Bundle?) {
            if (captureCancelled) return
            val text = firstResult(results)?.takeIf { it.isNotBlank() }
                ?: lastPartial.takeIf { it.isNotBlank() }
            if (text != null) {
                finishCaptureSuccess(text)
            } else {
                emitSpeechError(
                    "noSpeech",
                    "I didn't hear anything. Tap Talk and try again.",
                )
                resumeAfterTurn()
            }
        }

        override fun onEvent(eventType: Int, params: Bundle?) = Unit
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        notificationManager = getSystemService(NotificationManager::class.java)
        AssistantNotifications.createChannels(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            // The system may recreate a service after process death. Never turn
            // the microphone on from the background: ask the user to reopen.
            if (prefs.getBoolean(KEY_ENABLED, false)) {
                AssistantNotifications.postStatus(
                    this,
                    getString(R.string.assistant_boot_title),
                    getString(R.string.assistant_boot_text),
                )
            }
            stopSelf(startId)
            return START_NOT_STICKY
        }

        when (intent.action) {
            ACTION_START_LISTENING -> startListeningSession(intent)
            ACTION_START_CAPTURE -> startCaptureSession(intent, fromNotification = false)
            ACTION_TALK -> handleTalkAction()
            ACTION_STOP -> stopEverything(clearEnabled = true)
            ACTION_CANCEL -> cancelTurn()
            else -> if (instance == null) stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        isStopping = true
        sessionGeneration++
        mainHandler.removeCallbacksAndMessages(null)
        cancelCaptureInternal()
        stopAudioInternal()
        releasePorcupine()
        if (state != STATE_OFF) {
            state = STATE_OFF
            AssistantBridge.sendEvent(
                mapOf(
                    "type" to "state",
                    "state" to STATE_OFF,
                    "continuous" to false,
                ),
            )
        }
        if (isForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForeground = false
        }
        AssistantNotifications.cancelOngoing(this)
        instance = null
        worker.shutdownNow()
        super.onDestroy()
    }

    // ---------------------------------------------------------------------
    // Session lifecycle
    // ---------------------------------------------------------------------

    private fun startListeningSession(intent: Intent) {
        if (!hasMicrophonePermission()) {
            failWithoutForeground(
                "microphonePermission",
                "Microphone permission is required for wake-word listening.",
            )
            return
        }

        resetTransientWork()
        continuous = true
        profileId = intent.getStringExtra(EXTRA_PROFILE_ID) ?: "magnus"
        keyword = intent.getStringExtra(EXTRA_KEYWORD) ?: "Magnus"
        accessKey = intent.getStringExtra(EXTRA_ACCESS_KEY).orEmpty()
        localeTag = intent.getStringExtra(EXTRA_LOCALE) ?: Locale.getDefault().toLanguageTag()
        sensitivity = (intent.getFloatExtra(EXTRA_SENSITIVITY, 0.5f)).coerceIn(0.1f, 0.9f)
        captureTimeoutMs = intent.getLongExtra(EXTRA_TIMEOUT_MS, 20_000L)
            .coerceIn(5_000L, 60_000L)
        isStopping = false
        turnActive = false
        prefs.edit()
            .putBoolean(KEY_ENABLED, true)
            .putString(KEY_PROFILE, profileId)
            .putString(KEY_KEYWORD, keyword)
            .apply()

        if (!ensureForeground(getString(R.string.assistant_preparing))) {
            failWithoutForeground(
                "serviceUnavailable",
                "The assistant could not start. Keep Taskflow open and try again.",
            )
            return
        }

        setState(STATE_STARTING)
        val generation = ++sessionGeneration
        initializeWakeWordAsync(generation)
    }

    private fun startCaptureSession(intent: Intent, fromNotification: Boolean) {
        if (!hasMicrophonePermission()) {
            failWithoutForeground(
                "microphonePermission",
                "Microphone permission is required to talk to the assistant.",
            )
            return
        }

        if (
            state == STATE_CAPTURING ||
            state == STATE_THINKING ||
            state == STATE_SPEAKING
        ) {
            return
        }

        val wasListening = isForeground && state == STATE_LISTENING
        if (!wasListening) {
            resetTransientWork()
            sessionGeneration++
            continuous = false
            isStopping = false
            turnActive = false
            localeTag = intent.getStringExtra(EXTRA_LOCALE)
                ?: if (fromNotification) Locale.getDefault().toLanguageTag() else localeTag
            captureTimeoutMs = intent.getLongExtra(EXTRA_TIMEOUT_MS, 20_000L)
                .coerceIn(5_000L, 60_000L)
            if (!ensureForeground(getString(R.string.assistant_listening_command))) {
                failWithoutForeground(
                    "serviceUnavailable",
                    "The assistant could not start. Keep Taskflow open and try again.",
                )
                return
            }
        } else {
            stopPorcupine()
        }

        turnActive = true
        beginCapture()
    }

    private fun handleTalkAction() {
        if (!hasMicrophonePermission()) {
            failWithoutForeground(
                "microphonePermission",
                "Microphone permission is required to talk to the assistant.",
            )
            return
        }
        val intent = Intent().apply {
            putExtra(EXTRA_LOCALE, localeTag)
            putExtra(EXTRA_TIMEOUT_MS, captureTimeoutMs)
        }
        startCaptureSession(intent, fromNotification = true)
    }

    private fun resetTransientWork() {
        mainHandler.removeCallbacksAndMessages(null)
        captureCancelled = true
        cancelCaptureInternal()
        stopAudioInternal()
        releasePorcupine()
        state = STATE_OFF
    }

    private fun stopEverything(clearEnabled: Boolean) {
        if (clearEnabled) {
            prefs.edit().putBoolean(KEY_ENABLED, false).apply()
        }
        isStopping = true
        sessionGeneration++
        mainHandler.removeCallbacksAndMessages(null)
        captureCancelled = true
        cancelCaptureInternal()
        stopAudioInternal()
        releasePorcupine()
        if (state != STATE_OFF) {
            setState(STATE_OFF)
        }
        if (isForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForeground = false
        }
        AssistantNotifications.cancelOngoing(this)
        stopSelf()
    }

    private fun failWithoutForeground(code: String, message: String) {
        AssistantBridge.sendEvent(
            mapOf("type" to "speechError", "code" to code, "message" to message),
        )
        AssistantNotifications.postStatus(
            this,
            getString(R.string.assistant_notification_title),
            message,
        )
        prefs.edit().putBoolean(KEY_ENABLED, false).apply()
        stopSelf()
    }

    private fun failAndStop(code: String, message: String, clearEnabled: Boolean) {
        if (isStopping) return
        isStopping = true
        if (clearEnabled) {
            prefs.edit().putBoolean(KEY_ENABLED, false).apply()
        }
        sessionGeneration++
        AssistantBridge.sendEvent(
            mapOf("type" to "speechError", "code" to code, "message" to message),
        )
        if (!AssistantBridge.hasEventSink()) {
            AssistantNotifications.postStatus(
                this,
                getString(R.string.assistant_notification_title),
                message,
            )
        }
        mainHandler.removeCallbacksAndMessages(null)
        captureCancelled = true
        cancelCaptureInternal()
        stopAudioInternal()
        releasePorcupine()
        if (state != STATE_OFF) {
            setState(STATE_OFF)
        }
        if (isForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForeground = false
        }
        AssistantNotifications.cancelOngoing(this)
        stopSelf()
    }

    private fun finishSession() {
        isStopping = true
        sessionGeneration++
        mainHandler.removeCallbacksAndMessages(null)
        captureCancelled = true
        cancelCaptureInternal()
        stopAudioInternal()
        releasePorcupine()
        if (state != STATE_OFF) setState(STATE_OFF)
        if (isForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForeground = false
        }
        AssistantNotifications.cancelOngoing(this)
        stopSelf()
    }

    // ---------------------------------------------------------------------
    // Wake word
    // ---------------------------------------------------------------------

    private fun initializeWakeWordAsync(generation: Long) {
        worker.execute {
            try {
                val model = WakeWordModelStore.resolve(
                    applicationContext,
                    profileId,
                    keyword,
                    accessKey,
                ) { status, message ->
                    if (generation != sessionGeneration || isStopping) return@resolve
                    AssistantBridge.sendEvent(
                        mapOf(
                            "type" to "model",
                            "profileId" to profileId,
                            "status" to status,
                            "message" to message,
                        ),
                    )
                    if (message != null) {
                        mainHandler.post {
                            if (isForeground && state == STATE_STARTING) {
                                updateNotification(message)
                            }
                        }
                    }
                }

                if (generation != sessionGeneration || isStopping) return@execute

                val builder = PorcupineManager.Builder()
                    .setAccessKey(accessKey)
                    .setSensitivity(sensitivity)
                    .setErrorCallback { error ->
                        mainHandler.post {
                            if (generation == sessionGeneration && !isStopping) {
                                val (code, message) = wakeWordError(error)
                                failAndStop(code, message, clearEnabled = true)
                            }
                        }
                    }
                if (model.builtIn) {
                    builder.setKeyword(Porcupine.BuiltInKeyword.JARVIS)
                } else {
                    builder.setKeywordPath(
                        requireNotNull(model.path) { "Missing wake-word model" },
                    )
                }
                val manager = try {
                    builder.build(applicationContext) {
                        mainHandler.post { onWakeWordDetected() }
                    }
                } catch (error: PorcupineException) {
                    val (code, message) = wakeWordError(error)
                    mainHandler.post {
                        if (generation == sessionGeneration) {
                            failAndStop(code, message, clearEnabled = true)
                        }
                    }
                    return@execute
                }

                mainHandler.post {
                    if (generation != sessionGeneration || isStopping) {
                        try {
                            manager.delete()
                        } catch (_: Exception) {
                            // The engine never started; nothing else to release.
                        }
                        return@post
                    }
                    releasePorcupine()
                    porcupineManager = manager
                    try {
                        manager.start()
                        setState(STATE_LISTENING)
                    } catch (error: PorcupineException) {
                        val (code, message) = wakeWordError(error)
                        failAndStop(code, message, clearEnabled = true)
                    }
                }
            } catch (error: WakeWordModelStore.ProvisioningException) {
                if (generation == sessionGeneration && !isStopping) {
                    mainHandler.post {
                        AssistantBridge.sendEvent(
                            mapOf(
                                "type" to "model",
                                "profileId" to profileId,
                                "status" to "failed",
                                "message" to error.message,
                            ),
                        )
                        failAndStop(error.code, error.message, clearEnabled = true)
                    }
                }
            } catch (error: Exception) {
                Log.w(TAG, "Wake-word startup failed (${error.javaClass.simpleName})")
                if (generation == sessionGeneration && !isStopping) {
                    mainHandler.post {
                        failAndStop(
                            "wakeWordStartFailed",
                            "Wake-word listening could not start. Try again.",
                            clearEnabled = true,
                        )
                    }
                }
            }
        }
    }

    private fun onWakeWordDetected() {
        if (state != STATE_LISTENING || isStopping) return

        if (!AssistantBridge.hasEventSink()) {
            val now = System.currentTimeMillis()
            if (now - lastWakeNotificationAt > 10_000L) {
                lastWakeNotificationAt = now
                AssistantNotifications.postStatus(
                    this,
                    getString(R.string.assistant_wake_title),
                    getString(R.string.assistant_wake_text, keyword),
                )
            }
            return
        }

        AssistantBridge.sendEvent(
            mapOf(
                "type" to "wake",
                "profileId" to profileId,
                "keyword" to keyword,
            ),
        )
        turnActive = true
        stopPorcupine()
        beginCapture()
    }

    private fun releasePorcupine() {
        val manager = porcupineManager ?: return
        porcupineManager = null
        try {
            manager.stop()
        } catch (_: Exception) {
            // Best effort: the engine may already be stopped.
        }
        try {
            manager.delete()
        } catch (_: Exception) {
            // Native resources may already be released.
        }
    }

    private fun stopPorcupine() {
        try {
            porcupineManager?.stop()
        } catch (error: Exception) {
            Log.w(TAG, "Could not pause wake word (${error.javaClass.simpleName})")
        }
    }

    private fun wakeWordError(error: PorcupineException): Pair<String, String> {
        val detail = error.message.orEmpty().lowercase(Locale.ROOT)
        return when {
            detail.contains("access key") ||
                detail.contains("invalid key") ||
                detail.contains("key is invalid") ||
                detail.contains("unauthorized") -> "accessKeyRejected" to
                "Picovoice rejected the access key. Check the key and its allowed package name."

            detail.contains("limit") -> "activationLimit" to
                "The Picovoice activation limit has been reached."

            detail.contains("throttl") -> "activationThrottled" to
                "Picovoice is throttling this device. Try again later."

            detail.contains("refused") -> "activationRefused" to
                "Picovoice refused this device. Check the access key."

            detail.contains("microphone") ||
                detail.contains("audio") ||
                detail.contains("record") -> "microphoneBusy" to
                "The microphone is unavailable. Close other recording apps and try again."

            else -> "wakeWordStartFailed" to
                "Wake-word listening could not start. Try again."
        }
    }

    // ---------------------------------------------------------------------
    // Speech capture
    // ---------------------------------------------------------------------

    private fun beginCapture() {
        if (isStopping) return
        captureCancelled = false
        turnActive = true
        lastPartial = ""
        preferOffline = true
        retriedOnline = false
        setState(STATE_CAPTURING)
        playActivationTone()
        mainHandler.postDelayed({
            if (state == STATE_CAPTURING && !isStopping) {
                startSpeechRecognizer(preferOffline = true)
            }
        }, 250L)
    }

    private fun startSpeechRecognizer(preferOffline: Boolean) {
        if (state != STATE_CAPTURING || isStopping) return
        destroySpeechRecognizer()
        if (!SpeechRecognizer.isRecognitionAvailable(this)) {
            emitSpeechError(
                "sttUnavailable",
                "Speech recognition isn't available on this device. Type your command instead.",
            )
            resumeAfterTurn()
            return
        }

        val recognizer = try {
            SpeechRecognizer.createSpeechRecognizer(this)
        } catch (error: Exception) {
            Log.w(TAG, "SpeechRecognizer could not be created (${error.javaClass.simpleName})")
            emitSpeechError(
                "sttUnavailable",
                "Speech recognition isn't available on this device. Type your command instead.",
            )
            resumeAfterTurn()
            return
        }
        speechRecognizer = recognizer
        recognizer.setRecognitionListener(recognitionListener)

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE,
                localeTag.ifBlank { Locale.getDefault().toLanguageTag() },
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, preferOffline)
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                1_500L,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                1_500L,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS,
                800L,
            )
        }

        try {
            recognizer.startListening(intent)
        } catch (error: Exception) {
            Log.w(TAG, "SpeechRecognizer could not start (${error.javaClass.simpleName})")
            destroySpeechRecognizer()
            emitSpeechError(
                "sttUnavailable",
                "Speech recognition could not start. Try again.",
            )
            resumeAfterTurn()
            return
        }
        mainHandler.removeCallbacks(captureTimeout)
        mainHandler.postDelayed(captureTimeout, captureTimeoutMs)
    }

    private fun finishCaptureSuccess(rawText: String) {
        if (!turnActive || isStopping) return
        val text = rawText.trim().take(2_000)
        if (text.isEmpty()) {
            emitSpeechError(
                "noSpeech",
                "I didn't hear anything. Tap Talk and try again.",
            )
            resumeAfterTurn()
            return
        }

        captureCancelled = true
        mainHandler.removeCallbacks(captureTimeout)
        destroySpeechRecognizer()
        lastPartial = ""
        setState(STATE_THINKING)

        if (!AssistantBridge.hasEventSink()) {
            AssistantNotifications.postStatus(
                this,
                getString(R.string.assistant_heard_title),
                getString(R.string.assistant_heard_text),
            )
            resumeAfterTurn()
            return
        }

        AssistantBridge.sendEvent(
            mapOf("type" to "transcript", "text" to text),
        )
        mainHandler.removeCallbacks(turnTimeout)
        mainHandler.postDelayed(turnTimeout, 120_000L)
    }

    /**
     * Stop listening early (the user tapped "Done") while still letting Android
     * deliver a final result. Falls back to the last partial transcript or a
     * no-speech message when nothing arrives.
     */
    fun stopCaptureEarly() {
        mainHandler.post {
            if (state != STATE_CAPTURING) return@post
            try {
                speechRecognizer?.stopListening()
            } catch (_: Exception) {
                // Fall through to the grace-period fallback.
            }
            mainHandler.postDelayed({
                if (state != STATE_CAPTURING) return@postDelayed
                val partial = lastPartial.trim()
                if (partial.isNotEmpty()) {
                    finishCaptureSuccess(partial)
                } else {
                    destroySpeechRecognizer()
                    emitSpeechError(
                        "noSpeech",
                        "I didn't hear anything. Tap Talk and try again.",
                    )
                    resumeAfterTurn()
                }
            }, 2_500L)
        }
    }

    private fun cancelCaptureInternal() {
        captureCancelled = true
        mainHandler.removeCallbacks(captureTimeout)
        try {
            speechRecognizer?.cancel()
        } catch (_: Exception) {
            // The recognizer may already be released.
        }
        destroySpeechRecognizer()
        lastPartial = ""
    }

    private fun destroySpeechRecognizer() {
        val recognizer = speechRecognizer ?: return
        speechRecognizer = null
        try {
            recognizer.setRecognitionListener(null)
        } catch (_: Exception) {
            // Ignore teardown races.
        }
        try {
            recognizer.destroy()
        } catch (_: Exception) {
            // Ignore teardown races.
        }
    }

    private fun shouldRetryOnline(error: Int): Boolean = when (error) {
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT,
        SpeechRecognizer.ERROR_SERVER,
        SpeechRecognizer.ERROR_SERVER_DISCONNECTED,
        SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE,
        SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> true
        else -> false
    }

    private fun firstResult(bundle: Bundle?): String? {
        val values = bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        return values?.firstOrNull { it.isNotBlank() }?.trim()
    }

    private fun messageForSpeechError(code: String): String = when (code) {
        "noSpeech" -> "I didn't hear anything. Tap Talk and try again."
        "sttUnavailable" -> "Speech recognition isn't available. Type your command instead."
        "sttNetwork" -> "Speech recognition needs a connection on this device."
        "sttBusy" -> "Speech recognition is busy. Try again in a moment."
        "microphoneBusy" -> "The microphone is busy. Close other recording apps and try again."
        "microphonePermission" -> "Microphone permission is required."
        else -> "Speech recognition failed. Please try again."
    }

    private fun emitSpeechError(code: String, message: String) {
        AssistantBridge.sendEvent(
            mapOf("type" to "speechError", "code" to code, "message" to message),
        )
    }

    // ---------------------------------------------------------------------
    // Assistant turn / playback
    // ---------------------------------------------------------------------

    fun beginTurn(): Boolean {
        if (state != STATE_LISTENING) return false
        turnActive = true
        stopPorcupine()
        setState(STATE_THINKING)
        mainHandler.removeCallbacks(turnTimeout)
        mainHandler.postDelayed(turnTimeout, 120_000L)
        return true
    }

    fun finishTurn() {
        mainHandler.post {
            if (state == STATE_SPEAKING || state == STATE_CAPTURING) return@post
            if (!turnActive) return@post
            resumeAfterTurn()
        }
    }

    fun cancelTurn() {
        mainHandler.post {
            if (state == STATE_STARTING) {
                stopEverything(clearEnabled = true)
                return@post
            }
            if (
                state != STATE_CAPTURING &&
                state != STATE_THINKING &&
                state != STATE_SPEAKING
            ) {
                return@post
            }
            mainHandler.removeCallbacks(turnTimeout)
            captureCancelled = true
            cancelCaptureInternal()
            stopAudioInternal()
            turnActive = false
            if (continuous && !isStopping) {
                resumeAfterTurn()
            } else {
                finishSession()
            }
        }
    }

    fun playAudio(bytes: ByteArray, mimeType: String): Boolean {
        if (bytes.isEmpty()) return false
        mainHandler.post {
            mainHandler.removeCallbacks(turnTimeout)
            if (state == STATE_LISTENING) {
                stopPorcupine()
                setState(STATE_THINKING)
            }
            val extension = if (mimeType.contains("wav", ignoreCase = true)) "wav" else "mp3"
            worker.execute {
                val file = File(cacheDir, "assistant_reply.$extension")
                try {
                    file.writeBytes(bytes)
                } catch (error: IOException) {
                    Log.w(TAG, "Could not cache spoken reply (${error.javaClass.simpleName})")
                    mainHandler.post { onPlaybackError() }
                    return@execute
                }
                mainHandler.post { startPlayback(file) }
            }
        }
        return true
    }

    fun stopAudioPlayback() {
        mainHandler.post {
            if (state == STATE_SPEAKING) {
                stopAudioInternal()
                resumeAfterTurn()
            }
        }
    }

    private fun startPlayback(file: File) {
        if (isStopping) {
            file.delete()
            return
        }
        stopAudioInternal()
        replyAudioFile = file
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANT)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        val player = MediaPlayer()
        mediaPlayer = player
        try {
            player.setAudioAttributes(attributes)
            player.setDataSource(file.absolutePath)
            player.setOnPreparedListener {
                requestAudioFocus(attributes)
                setState(STATE_SPEAKING)
                it.start()
            }
            player.setOnCompletionListener { completed ->
                completed.release()
                if (mediaPlayer === completed) mediaPlayer = null
                abandonAudioFocus()
                file.delete()
                replyAudioFile = null
                AssistantBridge.sendEvent(
                    mapOf("type" to "playback", "status" to "completed"),
                )
                resumeAfterTurn()
            }
            player.setOnErrorListener { failed, _, _ ->
                failed.release()
                if (mediaPlayer === failed) mediaPlayer = null
                abandonAudioFocus()
                file.delete()
                replyAudioFile = null
                onPlaybackError()
                true
            }
            player.prepareAsync()
        } catch (error: Exception) {
            Log.w(TAG, "Spoken reply could not play (${error.javaClass.simpleName})")
            try {
                player.release()
            } catch (_: Exception) {
                // Ignore teardown races.
            }
            if (mediaPlayer === player) mediaPlayer = null
            file.delete()
            replyAudioFile = null
            onPlaybackError()
        }
    }

    private fun onPlaybackError() {
        AssistantBridge.sendEvent(
            mapOf("type" to "playback", "status" to "error"),
        )
        resumeAfterTurn()
    }

    private fun stopAudioInternal() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            try {
                player.stop()
            } catch (_: Exception) {
                // The player may not have reached the prepared state.
            }
            try {
                player.release()
            } catch (_: Exception) {
                // Ignore teardown races.
            }
        }
        replyAudioFile?.delete()
        replyAudioFile = null
        abandonAudioFocus()
    }

    private fun requestAudioFocus(attributes: AudioAttributes) {
        try {
            val manager = getSystemService(AudioManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val listener = AudioManager.OnAudioFocusChangeListener { change ->
                    if (
                        change == AudioManager.AUDIOFOCUS_LOSS ||
                        change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT ||
                        change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK
                    ) {
                        mainHandler.post {
                            if (state == STATE_SPEAKING) {
                                stopAudioInternal()
                                resumeAfterTurn()
                            }
                        }
                    }
                }
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(attributes)
                    .setOnAudioFocusChangeListener(listener)
                    .build()
                audioFocusListener = listener
                audioFocusRequest = request
                manager.requestAudioFocus(request)
            } else {
                @Suppress("DEPRECATION")
                manager.requestAudioFocus(
                    null,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                )
            }
        } catch (_: Exception) {
            // Audio focus is polite, not required; keep the reply audible.
        }
    }

    private fun abandonAudioFocus() {
        try {
            val manager = getSystemService(AudioManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val request = audioFocusRequest
                if (request != null) manager?.abandonAudioFocusRequest(request)
            } else {
                @Suppress("DEPRECATION")
                manager?.abandonAudioFocus(null)
            }
        } catch (_: Exception) {
            // Ignore teardown races.
        }
        audioFocusRequest = null
        audioFocusListener = null
    }

    private fun resumeAfterTurn() {
        turnActive = false
        mainHandler.removeCallbacks(turnTimeout)
        if (isStopping) return
        if (continuous) {
            setState(STATE_LISTENING)
            mainHandler.postDelayed({
                if (isStopping || state != STATE_LISTENING) return@postDelayed
                try {
                    porcupineManager?.start()
                } catch (error: PorcupineException) {
                    val (code, message) = wakeWordError(error)
                    failAndStop(code, message, clearEnabled = true)
                }
            }, 350L)
        } else {
            finishSession()
        }
    }

    fun onUiDetached() {
        mainHandler.post {
            when (state) {
                STATE_CAPTURING -> {
                    captureCancelled = true
                    cancelCaptureInternal()
                    turnActive = false
                    if (continuous) resumeAfterTurn() else finishSession()
                }
                STATE_THINKING -> {
                    turnActive = false
                    resumeAfterTurn()
                }
                STATE_SPEAKING -> {
                    stopAudioInternal()
                    turnActive = false
                    resumeAfterTurn()
                }
            }
        }
    }

    // ---------------------------------------------------------------------
    // State / notification helpers
    // ---------------------------------------------------------------------

    private fun setState(nextState: String) {
        state = nextState
        if (nextState == STATE_OFF) {
            if (isForeground) {
                stopForeground(STOP_FOREGROUND_REMOVE)
                isForeground = false
            }
            AssistantNotifications.cancelOngoing(this)
        } else {
            updateNotification(notificationText(nextState))
        }
        AssistantBridge.sendEvent(
            mapOf(
                "type" to "state",
                "state" to nextState,
                "continuous" to continuous,
                "profileId" to profileId,
                "keyword" to keyword,
            ),
        )
    }

    private fun notificationText(state: String): String = when (state) {
        STATE_STARTING -> getString(R.string.assistant_preparing)
        STATE_LISTENING -> getString(R.string.assistant_listening, keyword)
        STATE_CAPTURING -> getString(R.string.assistant_listening_command)
        STATE_THINKING -> getString(R.string.assistant_thinking)
        STATE_SPEAKING -> getString(R.string.assistant_speaking)
        else -> getString(R.string.assistant_preparing)
    }

    private fun updateNotification(text: String) {
        if (!isForeground) return
        try {
            notificationManager.notify(
                AssistantNotifications.NOTIFICATION_ASSISTANT,
                AssistantNotifications.ongoing(this, text),
            )
        } catch (error: SecurityException) {
            Log.w(TAG, "Could not update assistant notification", error)
        }
    }

    private fun ensureForeground(text: String): Boolean {
        if (!hasMicrophonePermission()) return false
        AssistantNotifications.createChannels(this)
        return try {
            val notification = AssistantNotifications.ongoing(this, text)
            if (isForeground) {
                notificationManager.notify(AssistantNotifications.NOTIFICATION_ASSISTANT, notification)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    AssistantNotifications.NOTIFICATION_ASSISTANT,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
                )
                isForeground = true
            } else {
                startForeground(AssistantNotifications.NOTIFICATION_ASSISTANT, notification)
                isForeground = true
            }
            true
        } catch (error: Exception) {
            Log.w(TAG, "Could not enter the foreground (${error.javaClass.simpleName})")
            false
        }
    }

    private fun playActivationTone() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_MUSIC, 70)
            tone.startTone(ToneGenerator.TONE_PROP_ACK, 160)
            mainHandler.postDelayed({ tone.release() }, 400L)
        } catch (_: Exception) {
            // A silent activation is better than failing the whole turn.
        }
    }

    private fun hasMicrophonePermission(): Boolean =
        checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    companion object {
        private const val TAG = "AssistantService"

        const val ACTION_START_LISTENING =
            "com.taskflow.taskflow_mobile.action.START_LISTENING"
        const val ACTION_START_CAPTURE =
            "com.taskflow.taskflow_mobile.action.START_CAPTURE"
        const val ACTION_TALK = "com.taskflow.taskflow_mobile.action.TALK"
        const val ACTION_STOP = "com.taskflow.taskflow_mobile.action.STOP"
        const val ACTION_CANCEL = "com.taskflow.taskflow_mobile.action.CANCEL"

        const val EXTRA_PROFILE_ID = "profile_id"
        const val EXTRA_KEYWORD = "keyword"
        const val EXTRA_ACCESS_KEY = "access_key"
        const val EXTRA_LOCALE = "locale"
        const val EXTRA_SENSITIVITY = "sensitivity"
        const val EXTRA_TIMEOUT_MS = "timeout_ms"

        const val PREFS_NAME = "taskflow_assistant"
        const val KEY_ENABLED = "listening_enabled"
        const val KEY_PROFILE = "profile_id"
        const val KEY_KEYWORD = "keyword"

        private const val STATE_OFF = "off"
        private const val STATE_STARTING = "starting"
        private const val STATE_LISTENING = "listening"
        private const val STATE_CAPTURING = "capturing"
        private const val STATE_THINKING = "thinking"
        private const val STATE_SPEAKING = "speaking"

        @Volatile
        internal var instance: AssistantService? = null
            private set

        fun launch(context: Context, action: String, extras: Bundle? = null) {
            val intent = Intent(context, AssistantService::class.java).setAction(action)
            extras?.let { intent.putExtras(it) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun status(context: Context): Map<String, Any?> {
            val service = instance
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            return mapOf(
                "state" to (service?.state ?: STATE_OFF),
                "continuous" to (service?.continuous ?: false),
                "profileId" to (service?.profileId ?: prefs.getString(KEY_PROFILE, "magnus")),
                "keyword" to (service?.keyword ?: prefs.getString(KEY_KEYWORD, "Magnus")),
                "microphoneGranted" to hasMicrophonePermission(context),
                "speechRecognitionAvailable" to speechRecognitionAvailable(context),
                "enabledPreference" to prefs.getBoolean(KEY_ENABLED, false),
            )
        }

        fun hasMicrophonePermission(context: Context): Boolean =
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        private fun speechRecognitionAvailable(context: Context): Boolean = try {
            SpeechRecognizer.isRecognitionAvailable(context)
        } catch (_: Exception) {
            false
        }
    }
}
