package com.taskflow.taskflow_mobile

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
import android.os.StatFs
import android.os.SystemClock
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Foreground service that owns all microphone work for the assistant.
 *
 * Wake-word detection (openWakeWord) only runs while the service is in the
 * `wake_word_listening` state. When a keyword is detected the engine is paused
 * and the microphone is never used by two components at once. Command audio is
 * captured by [LocalAudioCapture] into an app-private 16 kHz WAV file and
 * handed to Flutter for fully on-device Whisper transcription. The service
 * also owns interruption/cancellation, foreground notification, activation
 * cue, and native playback of locally synthesized Piper audio.
 *
 * Pipeline states mirror the Dart controller's central state machine:
 * idle, wake_word_listening, wake_word_detected, activating, listening,
 * transcribing, thinking, executing_action, speaking, waiting_for_follow_up,
 * error.
 */
class AssistantService : Service() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var notificationManager: NotificationManager
    private val prefs by lazy {
        getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    @Volatile
    internal var state: String = STATE_IDLE
        private set

    @Volatile
    internal var continuous: Boolean = false
        private set

    @Volatile
    internal var profileId: String = WakeWordModelStore.DEFAULT_PROFILE
        private set

    @Volatile
    internal var keyword: String = WakeWordModelStore.KEYWORD
        private set

    private var localeTag: String = Locale.getDefault().toLanguageTag()
    private var captureTimeoutMs: Long = 20_000L
    private var sensitivity: Float = 0.5f

    private var wakeWordEngine: OpenWakeWordEngine? = null
    private var localCapture: LocalAudioCapture? = null
    private var mediaPlayer: MediaPlayer? = null
    private var replyAudioFile: File? = null
    private var capturedAudioFile: File? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var audioFocusListener: AudioManager.OnAudioFocusChangeListener? = null

    private var isForeground = false
    private var isStopping = false
    private var turnActive = false
    private var playbackPending = false
    private var followUpAfterPlayback = false
    private var awaitingGreeting = false
    private var greetingExpected = false
    private var lastPartial: String = ""
    private var sessionGeneration = 0L
    private var lastWakeNotificationAt = 0L
    private var lastWakeAtElapsed = 0L
    private var playbackSequence = 0
    private var captureAttempt = 0

    private val captureTimeout = Runnable {
        if (state == STATE_LISTENING) {
            val capture = localCapture
            localCapture = null
            capture?.cancel()
            emitSpeechError(
                "noSpeech",
                "I didn't hear anything. Tap Talk and try again.",
            )
            finishTurnWithError()
        }
    }

    private val turnTimeout = Runnable {
        if (
            state == STATE_TRANSCRIBING ||
            state == STATE_THINKING ||
            state == STATE_EXECUTING_ACTION ||
            state == STATE_SPEAKING ||
            state == STATE_WAITING_FOR_FOLLOW_UP
        ) {
            cancelCaptureInternal()
            stopAudioInternal()
            emitSpeechError(
                "turnTimeout",
                "The assistant took too long. Please try again.",
            )
            turnActive = false
            resumeAfterTurn()
        }
    }

    private val greetingFallback = Runnable {
        if (awaitingGreeting && state == STATE_ACTIVATING && !isStopping) {
            awaitingGreeting = false
            beginCapture()
        }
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
        deleteCapturedAudio()
        releaseWakeWordEngine()
        if (state != STATE_IDLE) {
            state = STATE_IDLE
            AssistantBridge.sendEvent(
                mapOf(
                    "type" to "state",
                    "state" to STATE_IDLE,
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
        profileId = WakeWordModelStore.normalizeProfileId(
            intent.getStringExtra(EXTRA_PROFILE_ID).orEmpty(),
        )
        keyword = WakeWordModelStore.KEYWORD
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

        setState(STATE_ACTIVATING)
        val generation = ++sessionGeneration
        initializeWakeWordAsync(generation)
    }

    /**
     * Reopens the microphone for a follow-up answer (or after a greeting when
     * local speech synthesis failed). When spoken audio is still being
     * prepared or played, the request is deferred until playback finishes so
     * the reply is not talked over.
     */
    fun startFollowUpCapture(timeoutMs: Long? = null): Boolean {
        mainHandler.post {
            if (isStopping) return@post
            if (timeoutMs != null) {
                captureTimeoutMs = timeoutMs.coerceIn(5_000L, 60_000L)
            }
            if (playbackPending || state == STATE_SPEAKING) {
                followUpAfterPlayback = true
                return@post
            }
            if (awaitingGreeting) {
                awaitingGreeting = false
                mainHandler.removeCallbacks(greetingFallback)
            }
            if (localCapture != null) return@post
            if (state == STATE_WAKE_WORD_LISTENING) {
                pauseWakeWord()
            }
            if (
                state != STATE_ACTIVATING &&
                state != STATE_WAKE_WORD_LISTENING &&
                state != STATE_TRANSCRIBING &&
                state != STATE_THINKING &&
                state != STATE_EXECUTING_ACTION &&
                state != STATE_WAITING_FOR_FOLLOW_UP
            ) {
                return@post
            }
            turnActive = true
            beginCapture()
        }
        return true
    }

    private fun startCaptureSession(intent: Intent, fromNotification: Boolean) {
        if (!hasMicrophonePermission()) {
            failWithoutForeground(
                "microphonePermission",
                "Microphone permission is required to talk to the assistant.",
            )
            return
        }

        if (localCapture != null) return

        val wasListening = isForeground && state == STATE_WAKE_WORD_LISTENING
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
            pauseWakeWord()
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
        awaitingGreeting = false
        greetingExpected = false
        cancelCaptureInternal()
        stopAudioInternal()
        releaseWakeWordEngine()
        followUpAfterPlayback = false
        playbackPending = false
        deleteCapturedAudio()
        state = STATE_IDLE
    }

    private fun stopEverything(clearEnabled: Boolean) {
        if (clearEnabled) {
            prefs.edit().putBoolean(KEY_ENABLED, false).apply()
        }
        isStopping = true
        continuous = false
        sessionGeneration++
        mainHandler.removeCallbacksAndMessages(null)
        awaitingGreeting = false
        greetingExpected = false
        cancelCaptureInternal()
        followUpAfterPlayback = false
        playbackPending = false
        stopAudioInternal()
        deleteCapturedAudio()
        releaseWakeWordEngine()
        turnActive = false
        if (state != STATE_IDLE) {
            setState(STATE_IDLE)
        }
        if (isForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForeground = false
        }
        AssistantNotifications.cancelOngoing(this)
        stopSelf()
    }

    private fun failWithoutForeground(code: String, message: String) {
        isStopping = true
        continuous = false
        turnActive = false
        AssistantBridge.sendEvent(
            mapOf("type" to "speechError", "code" to code, "message" to message),
        )
        AssistantBridge.sendEvent(
            mapOf(
                "type" to "state",
                "state" to STATE_IDLE,
                "continuous" to false,
                "profileId" to profileId,
                "keyword" to keyword,
            ),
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
        continuous = false
        if (clearEnabled) {
            prefs.edit().putBoolean(KEY_ENABLED, false).apply()
        }
        sessionGeneration++
        awaitingGreeting = false
        greetingExpected = false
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
        cancelCaptureInternal()
        stopAudioInternal()
        deleteCapturedAudio()
        releaseWakeWordEngine()
        turnActive = false
        if (state != STATE_ERROR && state != STATE_IDLE) {
            setState(STATE_ERROR)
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
        awaitingGreeting = false
        greetingExpected = false
        cancelCaptureInternal()
        stopAudioInternal()
        deleteCapturedAudio()
        releaseWakeWordEngine()
        turnActive = false
        if (state != STATE_IDLE) setState(STATE_IDLE)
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
                val model = WakeWordModelStore.resolve(applicationContext, profileId)
                if (generation != sessionGeneration || isStopping) return@execute

                val engine = OpenWakeWordEngine(
                    context = applicationContext,
                    wakeWordAssetPath = model.assetPath,
                    threshold = thresholdForSensitivity(sensitivity),
                )

                if (generation != sessionGeneration || isStopping) {
                    engine.release()
                    return@execute
                }

                mainHandler.post {
                    if (generation != sessionGeneration || isStopping) {
                        engine.release()
                        return@post
                    }
                    releaseWakeWordEngine()
                    wakeWordEngine = engine
                    AssistantBridge.sendEvent(
                        mapOf(
                            "type" to "model",
                            "profileId" to profileId,
                            "status" to "builtIn",
                            "message" to WakeWordModelStore.READY_MESSAGE,
                        ),
                    )
                    try {
                        startWakeWordEngine()
                    } catch (error: OpenWakeWordEngine.WakeWordException) {
                        AssistantBridge.sendEvent(
                            mapOf(
                                "type" to "model",
                                "profileId" to profileId,
                                "status" to "unavailable",
                                "message" to error.message,
                            ),
                        )
                        releaseWakeWordEngine()
                        failAndStop(error.code, error.message, clearEnabled = true)
                    } catch (error: Throwable) {
                        Log.w(TAG, "Wake-word startup failed (${error.javaClass.simpleName})")
                        releaseWakeWordEngine()
                        failAndStop(
                            "wakeWordStartFailed",
                            "Wake-word listening could not start. Try again.",
                            clearEnabled = true,
                        )
                    }
                }
            } catch (error: WakeWordModelStore.ModelUnavailableException) {
                onWakeWordInitializationFailure(generation, error.code, error.message)
            } catch (error: OpenWakeWordEngine.WakeWordException) {
                onWakeWordInitializationFailure(generation, error.code, error.message)
            } catch (error: Throwable) {
                Log.w(TAG, "Wake-word startup failed (${error.javaClass.simpleName})")
                onWakeWordInitializationFailure(
                    generation,
                    "wakeWordStartFailed",
                    "Wake-word listening could not start. Try again.",
                )
            }
        }
    }

    private fun onWakeWordInitializationFailure(
        generation: Long,
        code: String,
        message: String,
    ) {
        if (generation != sessionGeneration || isStopping) return
        mainHandler.post {
            if (generation != sessionGeneration || isStopping) return@post
            AssistantBridge.sendEvent(
                mapOf(
                    "type" to "model",
                    "profileId" to profileId,
                    "status" to "unavailable",
                    "message" to message,
                ),
            )
            failAndStop(code, message, clearEnabled = true)
        }
    }

    private fun startWakeWordEngine() {
        val engine = wakeWordEngine ?: throw OpenWakeWordEngine.WakeWordException(
            "wakeWordUnavailable",
            "Wake-word listening is not available. Open Taskflow and try again.",
        )
        engine.start(
            onDetected = { onWakeWordDetected() },
            onError = { code, message ->
                mainHandler.post {
                    if (
                        !isStopping &&
                        (state == STATE_ACTIVATING || state == STATE_WAKE_WORD_LISTENING)
                    ) {
                        AssistantBridge.sendEvent(
                            mapOf(
                                "type" to "model",
                                "profileId" to profileId,
                                "status" to "unavailable",
                                "message" to message,
                            ),
                        )
                        failAndStop(code, message, clearEnabled = true)
                    }
                }
            },
        )
        if (state != STATE_WAKE_WORD_LISTENING) {
            setState(STATE_WAKE_WORD_LISTENING)
        }
    }

    private fun thresholdForSensitivity(value: Float): Float {
        val clamped = value.coerceIn(0.1f, 0.9f)
        // The bundled Hey Jarvis model is calibrated around 0.5, but real
        // phone microphones (handheld distance, accents, mobile mic processing)
        // often peak lower than desk/laptop recordings. A 0.3 default keeps
        // false triggers low while catching normal handheld speech.
        return (0.3f + (0.5f - clamped) * 0.4f).coerceIn(0.2f, 0.5f)
    }

    private fun onWakeWordDetected() {
        mainHandler.post {
            if (state != STATE_WAKE_WORD_LISTENING || isStopping) return@post

            // Debounce: ignore repeat activations from the same utterance or
            // while a previous activation is still settling.
            val now = SystemClock.elapsedRealtime()
            if (now - lastWakeAtElapsed < WAKE_COOLDOWN_MS) return@post
            lastWakeAtElapsed = now

            if (!AssistantBridge.hasEventSink()) {
                val wallNow = System.currentTimeMillis()
                if (wallNow - lastWakeNotificationAt > 10_000L) {
                    lastWakeNotificationAt = wallNow
                    AssistantNotifications.postStatus(
                        this,
                        getString(R.string.assistant_wake_title),
                        getString(R.string.assistant_wake_text, keyword),
                    )
                }
                return@post
            }

            AssistantBridge.sendEvent(
                mapOf(
                    "type" to "wake",
                    "profileId" to profileId,
                    "keyword" to keyword,
                ),
            )
            turnActive = true
            awaitingGreeting = true
            greetingExpected = true
            pauseWakeWord()
            playActivationTone()
            setState(STATE_WAKE_WORD_DETECTED)
            setState(STATE_ACTIVATING)
            mainHandler.removeCallbacks(greetingFallback)
            // Dart answers the wake word with a local Piper greeting and calls
            // playAudio(followUp = true). If synthesis is unavailable or slow,
            // fall back to opening the microphone so the user is never stuck.
            mainHandler.postDelayed(greetingFallback, GREETING_FALLBACK_MS)
        }
    }

    private fun releaseWakeWordEngine() {
        val engine = wakeWordEngine ?: return
        wakeWordEngine = null
        try {
            engine.release()
        } catch (error: Exception) {
            Log.w(TAG, "Could not release wake word engine (${error.javaClass.simpleName})")
        }
    }

    private fun pauseWakeWord() {
        try {
            wakeWordEngine?.stop()
        } catch (error: Exception) {
            Log.w(TAG, "Could not pause wake word (${error.javaClass.simpleName})")
        }
    }

    // ---------------------------------------------------------------------
    // Local audio capture
    // ---------------------------------------------------------------------

    private fun beginCapture() {
        if (isStopping) return
        mainHandler.removeCallbacks(captureTimeout)
        if (localCapture != null) return
        if (playbackPending || state == STATE_SPEAKING) {
            followUpAfterPlayback = true
            return
        }
        awaitingGreeting = false
        mainHandler.removeCallbacks(greetingFallback)
        deleteCapturedAudio()
        turnActive = true
        val attempt = ++captureAttempt
        val capture = LocalAudioCapture(applicationContext)
        localCapture = capture
        setState(STATE_LISTENING)
        try {
            capture.start(
                captureTimeoutMs,
                object : LocalAudioCapture.Callback {
                    override fun onCaptured(file: File, durationMs: Long, sampleRate: Int) {
                        mainHandler.post {
                            if (capture !== localCapture || attempt != captureAttempt) {
                                file.delete()
                                return@post
                            }
                            localCapture = null
                            onAudioCaptured(file, durationMs, sampleRate, attempt)
                        }
                    }

                    override fun onError(code: String, message: String) {
                        mainHandler.post {
                            if (capture !== localCapture || attempt != captureAttempt) return@post
                            localCapture = null
                            if (isStopping) return@post
                            emitSpeechError(code, message)
                            finishTurnWithError()
                        }
                    }
                },
            )
            mainHandler.postDelayed(captureTimeout, captureTimeoutMs + 1_500L)
        } catch (error: LocalAudioCapture.CaptureException) {
            localCapture = null
            emitSpeechError(error.code, error.message)
            finishTurnWithError()
        } catch (error: Exception) {
            localCapture = null
            emitSpeechError("sttAudio", "The microphone could not start. Please try again.")
            finishTurnWithError()
        }
    }

    private fun finishTurnWithError() {
        turnActive = false
        if (continuous) {
            resumeAfterTurn()
        } else {
            finishSession()
        }
    }

    private fun onAudioCaptured(
        file: File,
        durationMs: Long,
        sampleRate: Int,
        captureId: Int,
    ) {
        if (isStopping || !turnActive) {
            file.delete()
            return
        }
        if (state != STATE_LISTENING) {
            file.delete()
            return
        }
        if (file.length() <= LocalAudioCapture.WAV_HEADER_SIZE) {
            file.delete()
            emitSpeechError("noSpeech", "I didn't hear anything. Tap Talk and try again.")
            finishTurnWithError()
            return
        }
        capturedAudioFile = file
        mainHandler.removeCallbacks(captureTimeout)
        setState(STATE_TRANSCRIBING)
        lastPartial = ""
        if (!AssistantBridge.hasEventSink()) {
            file.delete()
            capturedAudioFile = null
            emitSpeechError(
                "sttUnavailable",
                "Open Taskflow to transcribe your command. Tap Talk and try again.",
            )
            finishTurnWithError()
            return
        }
        mainHandler.removeCallbacks(turnTimeout)
        mainHandler.postDelayed(turnTimeout, TURN_TIMEOUT_MS)
        AssistantBridge.sendEvent(
            mapOf(
                "type" to "audioCaptured",
                "path" to file.absolutePath,
                "durationMs" to durationMs,
                "sampleRate" to sampleRate,
                "mimeType" to "audio/wav",
                "captureId" to "$sessionGeneration:$captureId",
            ),
        )
    }

    /**
     * Stop listening early (the user tapped "Done") while keeping the audio
     * captured so far. Local endpointing/Dart decides if there was speech.
     */
    fun stopCaptureEarly() {
        mainHandler.post {
            if (state != STATE_LISTENING) return@post
            val capture = localCapture ?: return@post
            capture.stopEarly()
        }
    }

    private fun cancelCaptureInternal() {
        mainHandler.removeCallbacks(captureTimeout)
        captureAttempt++
        val capture = localCapture
        localCapture = null
        capture?.cancel()
        lastPartial = ""
        deleteCapturedAudio()
    }

    private fun deleteCapturedAudio() {
        capturedAudioFile?.delete()
        capturedAudioFile = null
    }

    private fun emitSpeechError(code: String, message: String) {
        AssistantBridge.sendEvent(
            mapOf("type" to "speechError", "code" to code, "message" to message),
        )
    }

    private fun messageForSpeechError(code: String): String = when (code) {
        "noSpeech" -> "I didn't hear anything. Tap Talk and try again."
        "sttUnavailable" -> "On-device speech recognition isn't ready. Download the speech model in Settings."
        "sttAudio" -> "The microphone could not record audio. Please try again."
        "microphoneBusy" -> "The microphone is busy. Close other recording apps and try again."
        "microphonePermission" -> "Microphone permission is required."
        else -> "Speech recognition failed. Please try again."
    }

    // ---------------------------------------------------------------------
    // Assistant turn / stage / playback
    // ---------------------------------------------------------------------

    fun beginTurn(): Boolean {
        if (state == STATE_WAKE_WORD_LISTENING) {
            turnActive = true
            awaitingGreeting = false
            greetingExpected = false
            pauseWakeWord()
            setState(STATE_THINKING)
            mainHandler.removeCallbacks(turnTimeout)
            mainHandler.postDelayed(turnTimeout, TURN_TIMEOUT_MS)
            return true
        }
        return false
    }

    fun finishTurn() {
        mainHandler.post {
            if (
                state == STATE_SPEAKING ||
                state == STATE_LISTENING ||
                state == STATE_WAITING_FOR_FOLLOW_UP
            ) {
                return@post
            }
            if (!turnActive) return@post
            resumeAfterTurn()
        }
    }

    /** Lets Flutter mirror local pipeline stages (thinking/action/spoken). */
    fun setStage(stage: String) {
        mainHandler.post {
            if (isStopping || !turnActive) return@post
            if (
                stage != STATE_TRANSCRIBING &&
                stage != STATE_THINKING &&
                stage != STATE_EXECUTING_ACTION &&
                stage != STATE_WAITING_FOR_FOLLOW_UP
            ) {
                return@post
            }
            if (state == STATE_SPEAKING || state == STATE_LISTENING) return@post
            if (state != stage) setState(stage)
        }
    }

    fun cancelTurn() {
        mainHandler.post {
            if (state == STATE_ACTIVATING || state == STATE_WAKE_WORD_DETECTED) {
                awaitingGreeting = false
                greetingExpected = false
                mainHandler.removeCallbacks(greetingFallback)
                stopAudioInternal()
                turnActive = false
                if (continuous) {
                    resumeAfterTurn()
                } else {
                    finishSession()
                }
                return@post
            }
            if (
                state != STATE_LISTENING &&
                state != STATE_TRANSCRIBING &&
                state != STATE_THINKING &&
                state != STATE_EXECUTING_ACTION &&
                state != STATE_SPEAKING &&
                state != STATE_WAITING_FOR_FOLLOW_UP
            ) {
                return@post
            }
            mainHandler.removeCallbacks(turnTimeout)
            mainHandler.removeCallbacks(greetingFallback)
            awaitingGreeting = false
            greetingExpected = false
            cancelCaptureInternal()
            followUpAfterPlayback = false
            playbackPending = false
            stopAudioInternal()
            turnActive = false
            if (continuous && !isStopping) {
                resumeAfterTurn()
            } else {
                finishSession()
            }
        }
    }

    fun playAudio(bytes: ByteArray, mimeType: String, followUp: Boolean = false): Boolean {
        if (bytes.isEmpty()) return false
        mainHandler.post {
            if (isStopping) return@post
            playbackPending = true
            followUpAfterPlayback = followUp
            mainHandler.removeCallbacks(turnTimeout)
            mainHandler.removeCallbacks(greetingFallback)
            if (awaitingGreeting) {
                awaitingGreeting = false
            }
            greetingExpected = false
            // If the greeting arrives just as the fallback opened the mic,
            // stop that capture so the greeting is not recorded back.
            if (localCapture != null) {
                cancelCaptureInternal()
                turnActive = true
                setState(STATE_ACTIVATING)
            }
            if (state == STATE_WAKE_WORD_LISTENING) {
                pauseWakeWord()
                setState(STATE_THINKING)
            }
            val extension = if (mimeType.contains("wav", ignoreCase = true)) "wav" else "mp3"
            val sequence = ++playbackSequence
            worker.execute {
                val file = File(cacheDir, "assistant_reply_$sequence.$extension")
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
                followUpAfterPlayback = false
                playbackPending = false
                stopAudioInternal()
                turnActive = false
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
                mainHandler.removeCallbacks(turnTimeout)
                mainHandler.postDelayed(turnTimeout, TURN_TIMEOUT_MS)
                it.start()
            }
            player.setOnCompletionListener { completed ->
                completed.release()
                if (mediaPlayer === completed) mediaPlayer = null
                abandonAudioFocus()
                file.delete()
                if (replyAudioFile === file) replyAudioFile = null
                AssistantBridge.sendEvent(
                    mapOf("type" to "playback", "status" to "completed"),
                )
                val wantsFollowUp = followUpAfterPlayback
                followUpAfterPlayback = false
                playbackPending = false
                Log.i(TAG, "Playback completed (followUp=$wantsFollowUp)")
                if (wantsFollowUp && turnActive && !isStopping) {
                    // The assistant asked a question, gave a greeting, or is
                    // waiting for missing details; reopen the mic after a short
                    // beat so the reply is not recorded while it still plays.
                    setState(STATE_WAITING_FOR_FOLLOW_UP)
                    mainHandler.removeCallbacks(captureTimeout)
                    mainHandler.postDelayed({
                        if (state == STATE_WAITING_FOR_FOLLOW_UP && !isStopping) {
                            beginCapture()
                        }
                    }, FOLLOW_UP_DELAY_MS)
                } else {
                    turnActive = false
                    resumeAfterTurn()
                }
            }
            player.setOnErrorListener { failed, _, _ ->
                try {
                    failed.release()
                } catch (_: Exception) {
                    // Ignore teardown races.
                }
                if (mediaPlayer === failed) mediaPlayer = null
                abandonAudioFocus()
                file.delete()
                if (replyAudioFile === file) replyAudioFile = null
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
            if (replyAudioFile === file) replyAudioFile = null
            onPlaybackError()
        }
    }

    private fun onPlaybackError() {
        followUpAfterPlayback = false
        playbackPending = false
        AssistantBridge.sendEvent(
            mapOf("type" to "playback", "status" to "error"),
        )
        if (turnActive) {
            turnActive = false
            resumeAfterTurn()
        }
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
                                followUpAfterPlayback = false
                                playbackPending = false
                                turnActive = false
                                AssistantBridge.sendEvent(
                                    mapOf("type" to "playback", "status" to "interrupted"),
                                )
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
        followUpAfterPlayback = false
        playbackPending = false
        awaitingGreeting = false
        greetingExpected = false
        mainHandler.removeCallbacks(turnTimeout)
        mainHandler.removeCallbacks(captureTimeout)
        mainHandler.removeCallbacks(greetingFallback)
        deleteCapturedAudio()
        if (isStopping) return
        if (continuous) {
            setState(STATE_WAKE_WORD_LISTENING)
            mainHandler.postDelayed({
                if (isStopping || state != STATE_WAKE_WORD_LISTENING) return@postDelayed
                try {
                    startWakeWordEngine()
                } catch (error: OpenWakeWordEngine.WakeWordException) {
                    AssistantBridge.sendEvent(
                        mapOf(
                            "type" to "model",
                            "profileId" to profileId,
                            "status" to "unavailable",
                            "message" to error.message,
                        ),
                    )
                    failAndStop(error.code, error.message, clearEnabled = true)
                } catch (error: Throwable) {
                    Log.w(TAG, "Wake-word resume failed (${error.javaClass.simpleName})")
                    failAndStop(
                        "wakeWordStartFailed",
                        "Wake-word listening could not start. Try again.",
                        clearEnabled = true,
                    )
                }
            }, WAKE_RESUME_DELAY_MS)
        } else {
            finishSession()
        }
    }

    fun onUiDetached() {
        mainHandler.post {
            if (isStopping) return@post
            if (localCapture != null || turnActive || state == STATE_SPEAKING) {
                mainHandler.removeCallbacks(turnTimeout)
                mainHandler.removeCallbacks(greetingFallback)
                awaitingGreeting = false
                greetingExpected = false
                cancelCaptureInternal()
                stopAudioInternal()
                followUpAfterPlayback = false
                playbackPending = false
                turnActive = false
                if (continuous) {
                    resumeAfterTurn()
                } else {
                    finishSession()
                }
            }
        }
    }

    // ---------------------------------------------------------------------
    // State / notification helpers
    // ---------------------------------------------------------------------

    private fun setState(nextState: String) {
        state = nextState
        if (nextState == STATE_IDLE) {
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
        STATE_ACTIVATING, STATE_WAKE_WORD_DETECTED -> getString(R.string.assistant_preparing)
        STATE_WAKE_WORD_LISTENING -> getString(R.string.assistant_listening, keyword)
        STATE_LISTENING, STATE_TRANSCRIBING -> getString(R.string.assistant_listening_command)
        STATE_THINKING, STATE_EXECUTING_ACTION -> getString(R.string.assistant_thinking)
        STATE_SPEAKING, STATE_WAITING_FOR_FOLLOW_UP -> getString(R.string.assistant_speaking)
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
        private const val TURN_TIMEOUT_MS = 120_000L
        private const val WAKE_COOLDOWN_MS = 2_000L
        private const val GREETING_FALLBACK_MS = 4_000L
        private const val FOLLOW_UP_DELAY_MS = 250L
        private const val WAKE_RESUME_DELAY_MS = 450L

        const val ACTION_START_LISTENING =
            "com.taskflow.taskflow_mobile.action.START_LISTENING"
        const val ACTION_START_CAPTURE =
            "com.taskflow.taskflow_mobile.action.START_CAPTURE"
        const val ACTION_TALK = "com.taskflow.taskflow_mobile.action.TALK"
        const val ACTION_STOP = "com.taskflow.taskflow_mobile.action.STOP"
        const val ACTION_CANCEL = "com.taskflow.taskflow_mobile.action.CANCEL"

        const val EXTRA_PROFILE_ID = "profile_id"
        const val EXTRA_KEYWORD = "keyword"
        const val EXTRA_LOCALE = "locale"
        const val EXTRA_SENSITIVITY = "sensitivity"
        const val EXTRA_TIMEOUT_MS = "timeout_ms"

        const val PREFS_NAME = "taskflow_assistant"
        const val KEY_ENABLED = "listening_enabled"
        const val KEY_PROFILE = "profile_id"
        const val KEY_KEYWORD = "keyword"

        private const val STATE_IDLE = "idle"
        private const val STATE_WAKE_WORD_LISTENING = "wake_word_listening"
        private const val STATE_WAKE_WORD_DETECTED = "wake_word_detected"
        private const val STATE_ACTIVATING = "activating"
        private const val STATE_LISTENING = "listening"
        private const val STATE_TRANSCRIBING = "transcribing"
        private const val STATE_THINKING = "thinking"
        private const val STATE_EXECUTING_ACTION = "executing_action"
        private const val STATE_SPEAKING = "speaking"
        private const val STATE_WAITING_FOR_FOLLOW_UP = "waiting_for_follow_up"
        private const val STATE_ERROR = "error"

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
                "state" to (service?.state ?: STATE_IDLE),
                "continuous" to (service?.continuous ?: false),
                "profileId" to (service?.profileId ?: prefs.getString(KEY_PROFILE, WakeWordModelStore.DEFAULT_PROFILE)),
                "keyword" to (service?.keyword ?: prefs.getString(KEY_KEYWORD, WakeWordModelStore.KEYWORD)),
                "microphoneGranted" to hasMicrophonePermission(context),
                "speechRecognitionAvailable" to speechRecognitionAvailable(context),
                "enabledPreference" to prefs.getBoolean(KEY_ENABLED, false),
            )
        }

        /** App-private storage headroom used before large model downloads. */
        fun storageInfo(context: Context): Map<String, Any?> = try {
            val stat = StatFs(context.filesDir.absolutePath)
            mapOf(
                "availableBytes" to stat.availableBlocksLong * stat.blockSizeLong,
                "totalBytes" to stat.blockCountLong * stat.blockSizeLong,
            )
        } catch (_: Exception) {
            emptyMap()
        }

        fun hasMicrophonePermission(context: Context): Boolean =
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED

        private fun speechRecognitionAvailable(context: Context): Boolean = try {
            android.speech.SpeechRecognizer.isRecognitionAvailable(context)
        } catch (_: Exception) {
            false
        }
    }
}
