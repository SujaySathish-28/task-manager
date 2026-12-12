package com.taskflow.taskflow_mobile

import ai.picovoice.porcupine.Porcupine
import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.Locale

/**
 * Resolves the on-device wake-word model for a profile.
 *
 * `jarvis` uses Porcupine's built-in keyword. Every other profile is a custom
 * `.ppn` model. A model may be:
 *  - bundled under `assets/wake_words/<profile>.ppn` by the app developer, or
 *  - trained once through the Picovoice Model API and cached in app storage.
 *
 * Once a model exists on disk, detection is fully offline. The access key is
 * only held in memory for the start request and is never persisted or logged.
 */
internal object WakeWordModelStore {
    private const val TAG = "WakeWordModelStore"
    private const val ASSET_DIRECTORY = "wake_words"
    private const val MODEL_DIRECTORY = "wake_words"
    private const val MAX_PHRASE_LENGTH = 64
    private const val TRAINING_LANGUAGE = "en"

    private val builtInKeywords = mapOf(
        "jarvis" to Porcupine.BuiltInKeyword.JARVIS,
    )

    data class Model(val builtIn: Boolean, val path: String?)

    class ProvisioningException(
        val code: String,
        override val message: String,
    ) : Exception(message)

    fun isBuiltIn(profileId: String): Boolean =
        builtInKeywords.containsKey(normalizeId(profileId))

    fun status(context: Context, profileId: String): Map<String, Any?> {
        val id = normalizeId(profileId)
        if (isBuiltIn(id)) {
            return mapOf(
                "status" to "builtIn",
                "kind" to "builtIn",
                "message" to "Built-in offline keyword.",
            )
        }
        val file = modelFile(context, id)
        if (file.isFile && file.length() > 0L) {
            return mapOf(
                "status" to "ready",
                "kind" to "custom",
                "message" to "Custom wake word prepared on this device.",
            )
        }
        if (hasBundledAsset(context, id)) {
            return mapOf(
                "status" to "ready",
                "kind" to "bundled",
                "message" to "Bundled wake word model.",
            )
        }
        return mapOf(
            "status" to "needsProvisioning",
            "kind" to "custom",
            "message" to "This wake word needs a one-time model download.",
        )
    }

    /**
     * Ensure a usable model exists, training one if necessary.
     *
     * This method performs blocking network and disk work and must not be called
     * on the main thread.
     */
    @Synchronized
    fun resolve(
        context: Context,
        profileId: String,
        keyword: String,
        accessKey: String,
        onProgress: (status: String, message: String?) -> Unit = { _, _ -> },
    ): Model {
        val id = normalizeId(profileId)
        if (isBuiltIn(id)) {
            onProgress("ready", "Using the built-in Jarvis keyword.")
            return Model(builtIn = true, path = null)
        }

        val target = modelFile(context, id)
        if (target.isFile && target.length() > 0L) {
            onProgress("ready", "Wake word ready.")
            return Model(builtIn = false, path = target.absolutePath)
        }

        if (hasBundledAsset(context, id)) {
            onProgress("preparing", "Installing the bundled wake word…")
            copyBundledAsset(context, id, target)
            onProgress("ready", "Wake word ready.")
            return Model(builtIn = false, path = target.absolutePath)
        }

        if (accessKey.isBlank()) {
            throw ProvisioningException(
                "access_key_missing",
                "This wake word needs a Picovoice access key before it can be prepared.",
            )
        }

        val phrase = phraseFor(keyword, id)
        onProgress("training", "Preparing your wake word. This can take a moment…")
        train(context, id, phrase, accessKey, target)
        onProgress("ready", "Wake word ready.")
        return Model(builtIn = false, path = target.absolutePath)
    }

    private fun train(
        context: Context,
        id: String,
        phrase: String,
        accessKey: String,
        target: File,
    ) {
        val directory = target.parentFile ?: throw ProvisioningException(
            "storage_unavailable",
            "Wake-word models cannot be stored on this device.",
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw ProvisioningException(
                "storage_unavailable",
                "Wake-word models cannot be stored on this device.",
            )
        }

        val temporary = File(directory, "$id.ppn.tmp")
        if (temporary.exists()) temporary.delete()
        try {
            Porcupine.trainWakeWordFromPhrase(
                accessKey,
                temporary.absolutePath,
                TRAINING_LANGUAGE,
                phrase,
            )
            if (!temporary.isFile || temporary.length() <= 0L) {
                throw ProvisioningException(
                    "provisioning_failed",
                    "The wake-word service returned an empty model. Please try again.",
                )
            }
            if (target.exists()) target.delete()
            if (!temporary.renameTo(target)) {
                temporary.copyTo(target, overwrite = true)
                temporary.delete()
            }
        } catch (error: ProvisioningException) {
            temporary.delete()
            throw error
        } catch (error: Exception) {
            temporary.delete()
            Log.w(TAG, "Wake-word training failed (${error.javaClass.simpleName})")
            throw trainingException(error)
        }
    }

    private fun trainingException(error: Exception): ProvisioningException {
        val detail = error.message.orEmpty().lowercase(Locale.ROOT)
        return when {
            detail.contains("401") ||
                detail.contains("403") ||
                detail.contains("unauthorized") ||
                detail.contains("forbidden") ||
                detail.contains("invalid api key") ||
                detail.contains("invalid access key") -> ProvisioningException(
                "access_key_rejected",
                "Picovoice rejected the access key. Check the key and its allowed package name.",
            )

            detail.contains("429") || detail.contains("throttl") -> ProvisioningException(
                "rate_limited",
                "The wake-word service is busy. Try again in a minute.",
            )

            detail.contains("limit") || detail.contains("quota") -> ProvisioningException(
                "limit_reached",
                "The Picovoice plan has no wake-word training left.",
            )

            detail.contains("network") ||
                detail.contains("timeout") ||
                detail.contains("timed out") ||
                detail.contains("unable to resolve") ||
                detail.contains("failed to connect") ||
                detail.contains("connection") -> ProvisioningException(
                "network",
                "Could not reach Picovoice. Check the connection and try again.",
            )

            else -> ProvisioningException(
                "provisioning_failed",
                "Could not prepare this wake word. Check the access key and try again.",
            )
        }
    }

    private fun phraseFor(keyword: String, profileId: String): String {
        val candidate = keyword.trim().ifBlank {
            profileId.replaceFirstChar { character ->
                if (character.isLowerCase()) character.titlecase(Locale.ROOT) else character.toString()
            }
        }
        if (candidate.isEmpty()) {
            throw ProvisioningException("invalid_wake_word", "Choose a wake word first.")
        }
        if (candidate.length > MAX_PHRASE_LENGTH) {
            throw ProvisioningException(
                "invalid_wake_word",
                "Wake words must be $MAX_PHRASE_LENGTH characters or fewer.",
            )
        }
        return candidate
    }

    private fun modelFile(context: Context, id: String): File =
        File(File(context.filesDir, MODEL_DIRECTORY), "$id.ppn")

    private fun hasBundledAsset(context: Context, id: String): Boolean {
        return try {
            context.assets.open("$ASSET_DIRECTORY/$id.ppn").use { true }
        } catch (_: IOException) {
            false
        }
    }

    private fun copyBundledAsset(context: Context, id: String, target: File) {
        val directory = target.parentFile ?: throw ProvisioningException(
            "storage_unavailable",
            "Wake-word models cannot be stored on this device.",
        )
        if (!directory.exists() && !directory.mkdirs()) {
            throw ProvisioningException(
                "storage_unavailable",
                "Wake-word models cannot be stored on this device.",
            )
        }
        val temporary = File(directory, "$id.ppn.tmp")
        try {
            context.assets.open("$ASSET_DIRECTORY/$id.ppn").use { input ->
                temporary.outputStream().use { output -> input.copyTo(output) }
            }
            if (!temporary.isFile || temporary.length() <= 0L) {
                throw IOException("empty bundled model")
            }
            if (target.exists()) target.delete()
            if (!temporary.renameTo(target)) {
                temporary.copyTo(target, overwrite = true)
                temporary.delete()
            }
        } catch (error: IOException) {
            temporary.delete()
            throw ProvisioningException(
                "bundled_model_failed",
                "The bundled wake-word model could not be installed.",
            )
        }
    }

    private fun normalizeId(profileId: String): String {
        val normalized = profileId
            .trim()
            .lowercase(Locale.ROOT)
            .replace(Regex("[^a-z0-9_]+"), "_")
            .trim('_')
        return normalized.ifBlank { "magnus" }
    }
}
