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
import android.os.SystemClock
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
 * Wake-word detection (openWakeWord) only runs while the service is in the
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
    internal var profileId: String = WakeWordModelStore.DEFAULT_PROFILE
        private set

    @Volatile
    internal var keyword: String = WakeWordModelStore.KEYWORD
        private set

    private var localeTag: String = Locale.getDefault().toLanguageTag()
    private var captureTimeoutMs: Long = 20_000L
    private var sensitivity: Float = 0.5f

    private var wakeWordEngine: OpenWakeWordEngine? = null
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
    private var captureAttemptId = 0
    private var recognizerStartedAt = 0L
    private var noSpeechRetries = 0
    private var captureStopRequested = false
    private var followUpAfterPlayback = false
    private var playbackPending = false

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

    private fun createRecognitionListener(attemptId: Int): RecognitionListener =
        object : RecognitionListener {
            private fun isCurrentAttempt(): Boolean =
                attemptId == captureAttemptId && !captureCancelled

            override fun onReadyForSpeech(params: Bundle?) = Unit

            override fun onBeginningOfSpeech() = Unit

            override fun onRmsChanged(rmsdB: Float) = Unit

            override fun onBufferReceived(buffer: ByteArray?) = Unit

            override fun onEndOfSpeech() {
                if (!isCurrentAttempt()) return
                if (state == STATE_CAPTURING) {
                    setState(STATE_THINKING)
                }
            }

            override fun onError(error: Int) {
                if (!isCurrentAttempt()) return
                if (state != STATE_CAPTURING && state != STATE_THINKING) return

                val partial = lastPartial.trim()
                if (
                    (error == SpeechRecognizer.ERROR_NO_MATCH ||
                        error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) &&
                    partial.isNotEmpty()
                ) {
                    finishCaptureSuccess(partial)
                    return
                }

                Log.i(
                    TAG,
                    "Speech recognition error $error " +
                        "(partial=${partial.length}, retries=$noSpeechRetries)",
                )

                // Some on-device recognizers end a silent session almost
                // immediately, ignoring the requested minimum length. Retry a
                // few times so a wake-word turn always gives the user several
                // seconds to start speaking.
                if (noSpeechDetected(error, partial) && canRetryNoSpeech()) {
                    noSpeechRetries++
                    destroySpeechRecognizer()
                    setState(STATE_CAPTURING)
                    mainHandler.postDelayed({
                        if (state == STATE_CAPTURING && !isStopping) {
                            startSpeechRecognizer(preferOffline)
                        }
                    }, NO_SPEECH_RETRY_DELAY_MS)
                    return
                }

                if (preferOffline && !retriedOnline && shouldRetryOnline(error)) {
                    retriedOnline = true
                    preferOffline = false
                    destroySpeechRecognizer()
                    setState(STATE_CAPTURING)
                    // Let the old service connection finish tearing down before
                    // binding a fresh recognizer. Stale callbacks from the old
                    // attempt are ignored by the attempt-id check above.
                    mainHandler.postDelayed({
                        if (state == STATE_CAPTURING && !isStopping) {
                            startSpeechRecognizer(preferOffline = false)
                        }
                    }, ONLINE_RETRY_DELAY_MS)
                    return
                }

                // Google's recognizer starts its offline (Soda) engine even
                // for online requests. A missing on-device language pack must
                // not abort an otherwise healthy online session.
                if (
                    !preferOffline &&
                    (error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE ||
                        error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED)
                ) {
                    Log.w(TAG, "Ignoring offline language error $error during online recognition")
                    return
                }

                val code = when (error) {
                    SpeechRecognizer.ERROR_AUDIO -> "sttAudio"
                    SpeechRecognizer.ERROR_CLIENT -> "sttFailed"
                    SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "microphonePermission"
                    SpeechRecognizer.ERROR_NETWORK,
                    SpeechRecognizer.ERROR_NETWORK_TIMEOUT,
                    SpeechRecognizer.ERROR_SERVER,
                    SpeechRecognizer.ERROR_SERVER_DISCONNECTED -> "sttNetwork"
                    SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE,
                    SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED -> "sttLanguage"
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
                if (!isCurrentAttempt()) return
                val text = firstResult(partialResults) ?: return
                lastPartial = text
                if (state == STATE_CAPTURING && AssistantBridge.hasEventSink()) {
                    AssistantBridge.sendEvent(
                        mapOf("type" to "partial", "text" to text),
                    )
                }
            }

            override fun onResults(results: Bundle?) {
                if (!isCurrentAttempt()) return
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
        releaseWakeWordEngine()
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

        setState(STATE_STARTING)
        val generation = ++sessionGeneration
        initializeWakeWordAsync(generation)
    }

    /**
     * Reopens the microphone after an assistant reply that expects an answer.
     * When spoken audio is still being prepared or played, the request is
     * deferred until playback finishes so the reply is not talked over.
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
            if (
                state == STATE_CAPTURING ||
                state == STATE_STARTING ||
                state == STATE_OFF
            ) {
                return@post
            }
            if (state == STATE_LISTENING) {
                pauseWakeWord()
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
        captureCancelled = true
        cancelCaptureInternal()
        stopAudioInternal()
        releaseWakeWordEngine()
        followUpAfterPlayback = false
        playbackPending = false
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
        followUpAfterPlayback = false
        playbackPending = false
        stopAudioInternal()
        releaseWakeWordEngine()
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
        releaseWakeWordEngine()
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
        releaseWakeWordEngine()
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
                    } catch (error: Exception) {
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
            } catch (error: Exception) {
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
                        (state == STATE_STARTING || state == STATE_LISTENING)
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
        if (state != STATE_LISTENING) setState(STATE_LISTENING)
    }

    private fun thresholdForSensitivity(value: Float): Float {
        val clamped = value.coerceIn(0.1f, 0.9f)
        return (0.5f + (0.5f - clamped) * 0.4f).coerceIn(0.25f, 0.75f)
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
        pauseWakeWord()
        beginCapture()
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
    // Speech capture
    // ---------------------------------------------------------------------

    private fun beginCapture() {
        if (isStopping) return
        captureAttemptId++
        captureCancelled = false
        captureStopRequested = false
        noSpeechRetries = 0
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
        }, ACTIVATION_SETTLE_MS)
    }

    /**
     * Android's speech recognizers expect a region-qualified BCP-47 tag for
     * on-device language packs. Profiles store short tags such as `en`, so
     * fill in the device region (en -> en-US) when it is missing.
     */
    private fun resolvedSpeechLocale(): String {
        val requested = localeTag.trim()
        val locale = if (requested.isEmpty()) {
            Locale.getDefault()
        } else {
            Locale.forLanguageTag(requested)
        }
        if (locale.language.isBlank()) return Locale.getDefault().toLanguageTag()
        if (locale.country.isNotBlank() || locale.script.isNotBlank()) {
            return locale.toLanguageTag()
        }
        val defaultLocale = Locale.getDefault()
        val region = when {
            defaultLocale.language.equals(locale.language, ignoreCase = true) &&
                defaultLocale.country.isNotBlank() -> defaultLocale.country
            locale.language.equals("en", ignoreCase = true) -> "US"
            locale.language.equals("hi", ignoreCase = true) -> "IN"
            else -> ""
        }
        return if (region.isBlank()) {
            locale.toLanguageTag()
        } else {
            Locale.Builder()
                .setLanguage(locale.language)
                .setRegion(region)
                .build()
                .toLanguageTag()
        }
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
        val attemptId = ++captureAttemptId
        recognizer.setRecognitionListener(createRecognitionListener(attemptId))

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE,
                resolvedSpeechLocale(),
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, preferOffline)
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                SPEECH_SILENCE_MS,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                SPEECH_SILENCE_MS,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS,
                SPEECH_MIN_LISTEN_MS,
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
        recognizerStartedAt = SystemClock.elapsedRealtime()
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
            captureStopRequested = true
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
        captureAttemptId++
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

    private fun noSpeechDetected(error: Int, partial: String): Boolean {
        if (partial.isNotEmpty()) return false
        return when (error) {
            SpeechRecognizer.ERROR_NO_MATCH,
            SpeechRecognizer.ERROR_SPEECH_TIMEOUT,
            SpeechRecognizer.ERROR_CLIENT -> true
            else -> false
        }
    }

    private fun canRetryNoSpeech(): Boolean {
        if (captureStopRequested || !turnActive || isStopping) return false
        if (noSpeechRetries >= NO_SPEECH_RETRY_LIMIT) return false
        if (recognizerStartedAt == 0L) return false
        val sessionMs = SystemClock.elapsedRealtime() - recognizerStartedAt
        return sessionMs in 0 until NO_SPEECH_EARLY_END_MS
    }

    private fun firstResult(bundle: Bundle?): String? {
        val values = bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
        return values?.firstOrNull { it.isNotBlank() }?.trim()
    }

    private fun messageForSpeechError(code: String): String = when (code) {
        "noSpeech" -> "I didn't hear anything. Tap Talk and try again."
        "sttUnavailable" -> "Speech recognition isn't available. Type your command instead."
        "sttNetwork" -> "Speech recognition needs a connection on this device."
        "sttLanguage" -> "English speech isn't installed on this device. Download the offline speech pack in Google settings or type your command."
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
        pauseWakeWord()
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
            playbackPending = true
            followUpAfterPlayback = followUp
            mainHandler.removeCallbacks(turnTimeout)
            if (state == STATE_LISTENING) {
                pauseWakeWord()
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
                followUpAfterPlayback = false
                playbackPending = false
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
                val wantsFollowUp = followUpAfterPlayback
                followUpAfterPlayback = false
                playbackPending = false
                Log.i(TAG, "Playback completed (followUp=$wantsFollowUp)")
                if (wantsFollowUp && turnActive && !isStopping) {
                    // The assistant asked a question or is waiting for more
                    // details; reopen the mic for the answer instead of
                    // dropping back to wake-word detection.
                    beginCapture()
                } else {
                    resumeAfterTurn()
                }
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
        followUpAfterPlayback = false
        playbackPending = false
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
        followUpAfterPlayback = false
        mainHandler.removeCallbacks(turnTimeout)
        if (isStopping) return
        if (continuous) {
            setState(STATE_LISTENING)
            mainHandler.postDelayed({
                if (isStopping || state != STATE_LISTENING) return@postDelayed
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
                } catch (error: Exception) {
                    Log.w(TAG, "Wake-word resume failed (${error.javaClass.simpleName})")
                    failAndStop(
                        "wakeWordStartFailed",
                        "Wake-word listening could not start. Try again.",
                        clearEnabled = true,
                    )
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
        private const val ONLINE_RETRY_DELAY_MS = 400L
        private const val ACTIVATION_SETTLE_MS = 400L
        private const val SPEECH_SILENCE_MS = 1_800
        private const val SPEECH_MIN_LISTEN_MS = 4_000
        private const val NO_SPEECH_RETRY_LIMIT = 3
        private const val NO_SPEECH_RETRY_DELAY_MS = 150L
        private const val NO_SPEECH_EARLY_END_MS = 2_500L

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
                "profileId" to (service?.profileId ?: prefs.getString(KEY_PROFILE, WakeWordModelStore.DEFAULT_PROFILE)),
                "keyword" to (service?.keyword ?: prefs.getString(KEY_KEYWORD, WakeWordModelStore.KEYWORD)),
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
