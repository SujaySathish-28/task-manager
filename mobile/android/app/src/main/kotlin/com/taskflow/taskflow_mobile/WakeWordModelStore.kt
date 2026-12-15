package com.taskflow.taskflow_mobile

import android.content.Context
import java.io.IOException
import java.util.Locale

/**
 * Resolves the bundled openWakeWord model for a wake-word profile.
 *
 * Only the "jarvis" profile is bundled for now. It uses openWakeWord's
 * "Hey Jarvis" ONNX model plus the shared mel-spectrogram and embedding
 * models. Detection runs fully on-device; no access key or network is needed.
 */
internal object WakeWordModelStore {
    const val DEFAULT_PROFILE = "jarvis"
    const val KEYWORD = "Hey Jarvis"
    const val READY_MESSAGE =
        "OpenWakeWord detects “Hey Jarvis” fully on-device. No key or download needed."
    private const val SUPPORTED_PROFILES_MESSAGE =
        "Only the “Hey Jarvis” wake word is available in this build."

    private val profiles = mapOf(
        "jarvis" to Profile(
            id = "jarvis",
            assetPath = "openwakeword/hey_jarvis_v0.1.onnx",
        ),
    )

    private val sharedAssets = listOf(
        OpenWakeWordEngine.MEL_MODEL_ASSET,
        OpenWakeWordEngine.EMBEDDING_MODEL_ASSET,
    )

    data class Profile(val id: String, val assetPath: String)

    data class Model(
        val profileId: String,
        val keyword: String,
        val assetPath: String,
    )

    class ModelUnavailableException(
        val code: String,
        override val message: String,
    ) : Exception(message)

    fun status(context: Context, profileId: String): Map<String, Any?> {
        val id = normalizeId(profileId)
        val profile = profiles[id]
        if (profile == null) {
            return mapOf(
                "status" to "unavailable",
                "kind" to "none",
                "message" to SUPPORTED_PROFILES_MESSAGE,
            )
        }
        if (missingAsset(context, profile) != null) {
            return mapOf(
                "status" to "unavailable",
                "kind" to "bundled",
                "message" to
                    "The on-device wake-word model is missing from this build.",
            )
        }
        return mapOf(
            "status" to "builtIn",
            "kind" to "bundled",
            "message" to READY_MESSAGE,
        )
    }

    /**
     * Verifies the bundled assets and returns the model for [profileId].
     *
     * This method performs disk I/O and should be called from a worker thread.
     */
    @Synchronized
    fun resolve(context: Context, profileId: String): Model {
        val id = normalizeId(profileId)
        val profile = profiles[id] ?: throw ModelUnavailableException(
            "wakeWordUnavailable",
            SUPPORTED_PROFILES_MESSAGE,
        )
        val missing = missingAsset(context, profile)
        if (missing != null) {
            throw ModelUnavailableException(
                "wakeWordUnavailable",
                "The wake-word model is missing from this build. Reinstall Taskflow and try again.",
            )
        }
        return Model(
            profileId = profile.id,
            keyword = KEYWORD,
            assetPath = profile.assetPath,
        )
    }

    private fun missingAsset(context: Context, profile: Profile): String? {
        val required = sharedAssets + profile.assetPath
        return required.firstOrNull { !assetExists(context, it) }
    }

    private fun assetExists(context: Context, path: String): Boolean {
        return try {
            context.assets.open(path).use { true }
        } catch (_: IOException) {
            false
        }
    }

    fun normalizeProfileId(profileId: String): String = normalizeId(profileId)

    private fun normalizeId(profileId: String): String =
        profileId.trim().lowercase(Locale.ROOT).ifBlank { DEFAULT_PROFILE }
}
