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

                "startListening" -> {
                    val profileId = call.argument<String>("profileId")
                    val keyword = call.argument<String>("keyword")
                    if (profileId.isNullOrBlank() || keyword.isNullOrBlank()) {
                        result.error("invalid_profile", "Choose a wake-word profile first.", null)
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
                        putString(AssistantService.EXTRA_KEYWORD, WakeWordModelStore.KEYWORD)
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

                "followUpCapture" -> {
                    val service = AssistantService.instance
                    if (service == null) {
                        result.error(
                            "service_not_running",
                            "The assistant is not running. Tap Talk and try again.",
                            null,
                        )
                        return
                    }
                    val timeout = call.argument<Int>("timeoutMs")?.toLong()
                    result.success(service.startFollowUpCapture(timeout))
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

                "setStage" -> {
                    val stage = call.argument<String>("stage").orEmpty()
                    AssistantService.instance?.setStage(stage)
                    result.success(true)
                }

                "storageInfo" -> result.success(AssistantService.storageInfo(context))

                "playAudio" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val mimeType = call.argument<String>("mimeType") ?: "audio/mpeg"
                    val followUp = call.argument<Boolean>("followUp") ?: false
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
                    result.success(service.playAudio(bytes, mimeType, followUp))
                }

                "stopAudio" -> {
                    AssistantService.instance?.stopAudioPlayback()
                    result.success(true)
                }

                "openApplication" -> {
                    val appName = call.argument<String>("appName").orEmpty()
                    result.success(DeviceActions.openApplication(context, appName))
                }

                "findUninstallableApplication" -> {
                    val appName = call.argument<String>("appName").orEmpty()
                    result.success(
                        DeviceActions.findUninstallableApplication(context, appName),
                    )
                }

                "requestUninstall" -> {
                    val packageName = call.argument<String>("packageName").orEmpty()
                    result.success(DeviceActions.requestUninstall(context, packageName))
                }

                "searchContacts" -> {
                    val query = call.argument<String>("query").orEmpty()
                    result.success(DeviceActions.searchContacts(context, query))
                }

                "listContacts" -> {
                    result.success(DeviceActions.listContacts(context))
                }

                "dialNumber" -> {
                    val number = call.argument<String>("number").orEmpty()
                    result.success(DeviceActions.dialNumber(context, number))
                }

                "openSystemSetting" -> {
                    val setting = call.argument<String>("setting").orEmpty()
                    result.success(DeviceActions.openSystemSetting(context, setting))
                }

                else -> result.notImplemented()
            }
        } catch (error: DeviceActions.DeviceActionException) {
            result.error(error.code, error.message, null)
        } catch (error: Exception) {
            result.error(
                "assistant_error",
                "The assistant could not complete that action.",
                null,
            )
        }
    }
}
