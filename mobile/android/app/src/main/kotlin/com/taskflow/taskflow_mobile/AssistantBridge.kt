package com.taskflow.taskflow_mobile

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Flutter <-> native bridge for the assistant.
 *
 * The service is owned by Android, not by the Flutter activity, so wake-word
 * listening can continue while the UI is backgrounded. The bridge only relays
 * commands and events; it never touches the microphone itself.
 */
internal object AssistantBridge {
    private const val METHOD_CHANNEL = "com.taskflow.taskflow_mobile/assistant"
    private const val EVENT_CHANNEL = "com.taskflow.taskflow_mobile/assistant_events"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    fun register(context: Context, messenger: BinaryMessenger) {
        val application = context.applicationContext
        appContext = application
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)

        methodChannel = MethodChannel(messenger, METHOD_CHANNEL).apply {
            setMethodCallHandler { call, result ->
                handleMethodCall(application, call, result)
            }
        }
        eventChannel = EventChannel(messenger, EVENT_CHANNEL).apply {
            setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    eventSink = events
                    try {
                        val snapshot = AssistantService.status(application).toMutableMap()
                        snapshot["type"] = "status"
                        events.success(snapshot)
                    } catch (_: Exception) {
                        // The engine can be torn down while the snapshot is sent.
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    AssistantService.instance?.onUiDetached()
                }
            })
        }
    }

    fun detach() {
        eventSink = null
        methodChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        AssistantService.instance?.onUiDetached()
    }

    fun hasEventSink(): Boolean = eventSink != null

    fun sendEvent(event: Map<String, Any?>) {
        mainHandler.post {
            try {
                eventSink?.success(event)
            } catch (_: Exception) {
                // A detached engine must never crash the microphone service.
            }
        }
    }

    private fun handleMethodCall(
        context: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        try {
            when (call.method) {
                "getStatus" -> result.success(AssistantService.status(context))

                "modelStatus" -> {
                    val profileId = call.argument<String>("profileId")
                    if (profileId.isNullOrBlank()) {
                        result.error("invalid_profile", "Choose a wake-word profile first.", null)
                        return
                    }
                    result.success(WakeWordModelStore.status(context, profileId))
                }

                "provisionModel" -> provisionModel(context, call, result)

                "startListening" -> {
                    val profileId = call.argument<String>("profileId")
                    val keyword = call.argument<String>("keyword")
                    val accessKey = call.argument<String>("accessKey")
                    if (profileId.isNullOrBlank() || keyword.isNullOrBlank()) {
                        result.error("invalid_profile", "Choose a wake-word profile first.", null)
                        return
                    }
                    if (accessKey.isNullOrBlank()) {
                        result.error(
                            "access_key_missing",
                            "Wake-word listening needs a Picovoice access key at build time.",
                            null,
                        )
                        return
                    }
                    if (!AssistantService.hasMicrophonePermission(context)) {
                        result.error(
                            "microphone_permission",
                            "Microphone permission is required for wake-word listening.",
                            null,
                        )
                        return
                    }
                    val extras = Bundle().apply {
                        putString(AssistantService.EXTRA_PROFILE_ID, profileId)
                        putString(AssistantService.EXTRA_KEYWORD, keyword.take(64))
                        putString(AssistantService.EXTRA_ACCESS_KEY, accessKey)
                        putString(
                            AssistantService.EXTRA_LOCALE,
                            call.argument<String>("locale") ?: "en",
                        )
                        putFloat(
                            AssistantService.EXTRA_SENSITIVITY,
                            (call.argument<Double>("sensitivity") ?: 0.5).toFloat(),
                        )
                        putLong(
                            AssistantService.EXTRA_TIMEOUT_MS,
                            (call.argument<Int>("timeoutMs") ?: 20_000).toLong(),
                        )
                    }
                    AssistantService.launch(
                        context,
                        AssistantService.ACTION_START_LISTENING,
                        extras,
                    )
                    result.success(true)
                }

                "startCapture" -> {
                    if (!AssistantService.hasMicrophonePermission(context)) {
                        result.error(
                            "microphone_permission",
                            "Microphone permission is required to talk to the assistant.",
                            null,
                        )
                        return
                    }
                    val extras = Bundle().apply {
                        putString(
                            AssistantService.EXTRA_LOCALE,
                            call.argument<String>("locale") ?: "en",
                        )
                        putLong(
                            AssistantService.EXTRA_TIMEOUT_MS,
                            (call.argument<Int>("timeoutMs") ?: 20_000).toLong(),
                        )
                    }
                    AssistantService.launch(
                        context,
                        AssistantService.ACTION_START_CAPTURE,
                        extras,
                    )
                    result.success(true)
                }

                "stopListening" -> {
                    context.getSharedPreferences(
                        AssistantService.PREFS_NAME,
                        Context.MODE_PRIVATE,
                    ).edit().putBoolean(AssistantService.KEY_ENABLED, false).apply()
                    val service = AssistantService.instance
                    if (service == null) {
                        context.stopService(
                            android.content.Intent(context, AssistantService::class.java),
                        )
                    } else {
                        AssistantService.launch(context, AssistantService.ACTION_STOP)
                    }
                    result.success(true)
                }

                "cancelTurn" -> {
                    AssistantService.instance?.cancelTurn()
                    result.success(true)
                }

                "finishTurn" -> {
                    AssistantService.instance?.finishTurn()
                    result.success(true)
                }

                "beginTurn" -> {
                    result.success(AssistantService.instance?.beginTurn() ?: false)
                }

                "stopCaptureEarly" -> {
                    AssistantService.instance?.stopCaptureEarly()
                    result.success(true)
                }

                "playAudio" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val mimeType = call.argument<String>("mimeType") ?: "audio/mpeg"
                    if (bytes == null || bytes.isEmpty()) {
                        result.error("invalid_audio", "The spoken reply was empty.", null)
                        return
                    }
                    if (bytes.size > 8 * 1024 * 1024) {
                        result.error("audio_too_large", "The spoken reply was too large.", null)
                        return
                    }
                    val service = AssistantService.instance
                    if (service == null) {
                        result.error(
                            "service_not_running",
                            "The assistant is not running. Tap Talk and try again.",
                            null,
                        )
                        return
                    }
                    result.success(service.playAudio(bytes, mimeType))
                }

                "stopAudio" -> {
                    AssistantService.instance?.stopAudioPlayback()
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error(
                "assistant_error",
                "The assistant could not complete that action.",
                null,
            )
        }
    }

    private fun provisionModel(
        context: Context,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        val profileId = call.argument<String>("profileId")
        val keyword = call.argument<String>("keyword")
        val accessKey = call.argument<String>("accessKey")
        if (profileId.isNullOrBlank() || keyword.isNullOrBlank()) {
            result.error("invalid_profile", "Choose a wake-word profile first.", null)
            return
        }
        worker.execute {
            try {
                val model = WakeWordModelStore.resolve(
                    context,
                    profileId,
                    keyword,
                    accessKey.orEmpty(),
                ) { status, message ->
                    sendEvent(
                        mapOf(
                            "type" to "model",
                            "profileId" to profileId,
                            "status" to status,
                            "message" to message,
                        ),
                    )
                }
                mainHandler.post {
                    val status = WakeWordModelStore.status(context, profileId).toMutableMap()
                    status["profileId"] = profileId
                    status["builtIn"] = model.builtIn
                    result.success(status)
                }
            } catch (error: WakeWordModelStore.ProvisioningException) {
                sendEvent(
                    mapOf(
                        "type" to "model",
                        "profileId" to profileId,
                        "status" to "failed",
                        "message" to error.message,
                    ),
                )
                mainHandler.post {
                    result.error(error.code, error.message, null)
                }
            } catch (error: Exception) {
                mainHandler.post {
                    result.error(
                        "provisioning_failed",
                        "Could not prepare this wake word. Try again.",
                        null,
                    )
                }
            }
        }
    }
}
