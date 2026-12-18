package com.taskflow.taskflow_mobile

import android.content.Context
import android.util.Log
import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import java.io.File
import java.nio.FloatBuffer

/**
 * On-device Silero VAD used by [LocalAudioCapture] for speech/noise
 * endpointing. The optional model is downloaded by the Flutter model manager
 * into app-private storage. If it is missing or cannot run, callers fall back
 * to the existing energy detector without interrupting capture.
 *
 * The sherpa-onnx `silero_vad.onnx` release exposes the LSTM variant:
 * inputs `x [1, 512]`, `h [2, 1, 64]`, `c [2, 1, 64]`; outputs `prob`,
 * `new_h`, `new_c`. Input/output names and shapes are resolved from model
 * metadata so compatible Silero exports keep working.
 */
internal class SileroVad private constructor(
    private val session: OrtSession,
    private val inputName: String,
    private val hName: String,
    private val cName: String,
    private val probName: String,
    private val hOutName: String,
    private val cOutName: String,
    private val windowSize: Int,
    private val hShape: LongArray,
    private val cShape: LongArray,
) : AutoCloseable {
    private val env = OrtEnvironment.getEnvironment()
    private val hState = FloatArray(shapeElements(hShape))
    private val cState = FloatArray(shapeElements(cShape))

    fun probability(window: FloatArray): Float? {
        if (window.size != windowSize) return null
        return try {
            OnnxTensor.createTensor(
                env,
                FloatBuffer.wrap(window),
                longArrayOf(1, windowSize.toLong()),
            ).use { inputTensor ->
                OnnxTensor.createTensor(
                    env,
                    FloatBuffer.wrap(hState),
                    hShape,
                ).use { hTensor ->
                    OnnxTensor.createTensor(
                        env,
                        FloatBuffer.wrap(cState),
                        cShape,
                    ).use { cTensor ->
                        session.run(
                            mapOf(
                                inputName to inputTensor,
                                hName to hTensor,
                                cName to cTensor,
                            ),
                        ).use { result ->
                            val probability = (result.get(probName).orElse(null) as? OnnxTensor)
                                ?.floatBuffer
                                ?.let { if (it.hasRemaining()) it.get(0) else null }
                            val nextH = (result.get(hOutName).orElse(null) as? OnnxTensor)
                                ?.floatBuffer
                            val nextC = (result.get(cOutName).orElse(null) as? OnnxTensor)
                                ?.floatBuffer
                            if (nextH != null && nextH.remaining() >= hState.size) {
                                nextH.position(0)
                                nextH.get(hState, 0, hState.size)
                            }
                            if (nextC != null && nextC.remaining() >= cState.size) {
                                nextC.position(0)
                                nextC.get(cState, 0, cState.size)
                            }
                            probability
                        }
                    }
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "Silero VAD inference failed (${error.javaClass.simpleName})")
            null
        }
    }

    override fun close() {
        try {
            session.close()
        } catch (_: Exception) {
            // Best effort.
        }
    }

    companion object {
        private const val TAG = "SileroVad"
        private const val DEFAULT_WINDOW_SIZE = 512
        private const val MODEL_RELATIVE_PATH = "local_models/vad/silero_vad.onnx"

        private fun shapeElements(shape: LongArray): Int {
            if (shape.isEmpty()) return 0
            var total = 1L
            for (dim in shape) {
                if (dim <= 0) return 0
                total *= dim
                if (total > Int.MAX_VALUE) return 0
            }
            return total.toInt()
        }

        fun tryCreate(context: Context): SileroVad? {
            val model = File(context.filesDir, MODEL_RELATIVE_PATH)
            if (!model.isFile) return null
            var options: OrtSession.SessionOptions? = null
            var session: OrtSession? = null
            try {
                val env = OrtEnvironment.getEnvironment()
                options = OrtSession.SessionOptions().apply {
                    setIntraOpNumThreads(1)
                    setInterOpNumThreads(1)
                }
                session = env.createSession(model.absolutePath, options)

                val floatInputs = mutableListOf<Triple<String, TensorInfo, LongArray>>()
                for ((name, nodeInfo) in session.inputInfo) {
                    val tensor = nodeInfo.info as? TensorInfo ?: continue
                    if (tensor.type != OnnxJavaType.FLOAT) continue
                    val shape = tensor.shape
                    if (shape.isEmpty()) continue
                    floatInputs.add(Triple(name, tensor, shape))
                }

                var inputName: String? = null
                var windowSize = DEFAULT_WINDOW_SIZE
                var hName: String? = null
                var cName: String? = null
                var hShape: LongArray? = null
                var cShape: LongArray? = null
                val unnamedStateInputs = mutableListOf<Pair<String, LongArray>>()
                for ((name, _, shape) in floatInputs) {
                    val lower = name.lowercase()
                    when {
                        lower == "x" || lower == "input" || lower == "audio" -> {
                            inputName = name
                            windowSize = shape.last().toInt().takeIf { it > 0 }
                                ?: DEFAULT_WINDOW_SIZE
                        }
                        lower == "h" -> {
                            hName = name
                            hShape = shape
                        }
                        lower == "c" -> {
                            cName = name
                            cShape = shape
                        }
                        shape.size >= 2 && shape.last() == DEFAULT_WINDOW_SIZE.toLong() -> {
                            inputName = name
                            windowSize = DEFAULT_WINDOW_SIZE
                        }
                        else -> unnamedStateInputs.add(name to shape)
                    }
                }
                if (inputName == null) {
                    val candidate = floatInputs.maxByOrNull { it.third.last() }
                    if (candidate != null) {
                        inputName = candidate.first
                        windowSize = candidate.third.last().toInt().takeIf { it > 0 }
                            ?: DEFAULT_WINDOW_SIZE
                    }
                }
                if (hName == null || cName == null) {
                    for ((name, shape) in unnamedStateInputs) {
                        if (hName == null) {
                            hName = name
                            hShape = shape
                        } else if (cName == null) {
                            cName = name
                            cShape = shape
                        }
                    }
                }
                if (
                    inputName == null ||
                    hName == null ||
                    cName == null ||
                    hShape == null ||
                    cShape == null ||
                    shapeElements(hShape) == 0 ||
                    shapeElements(cShape) == 0
                ) {
                    session.close()
                    return null
                }

                var probName: String? = null
                var hOutName: String? = null
                var cOutName: String? = null
                val remainingOutputs = mutableListOf<String>()
                for ((name, nodeInfo) in session.outputInfo) {
                    val tensor = nodeInfo.info as? TensorInfo ?: continue
                    if (tensor.type != OnnxJavaType.FLOAT) continue
                    val lower = name.lowercase()
                    when {
                        lower == "prob" || lower == "output" || lower == "probability" -> {
                            probName = name
                        }
                        lower == "new_h" || lower == "hn" || lower == "h" ||
                            lower.contains("state_h") || lower.contains("_h") -> {
                            hOutName = name
                        }
                        lower == "new_c" || lower == "cn" || lower == "c" ||
                            lower.contains("state_c") || lower.contains("_c") -> {
                            cOutName = name
                        }
                        else -> remainingOutputs.add(name)
                    }
                }
                if (probName == null) probName = remainingOutputs.firstOrNull()
                if (hOutName == null) hOutName = remainingOutputs.getOrNull(1)
                if (cOutName == null) cOutName = remainingOutputs.getOrNull(2)
                if (probName == null || hOutName == null || cOutName == null) {
                    session.close()
                    return null
                }

                return SileroVad(
                    session = session,
                    inputName = inputName,
                    hName = hName,
                    cName = cName,
                    probName = probName,
                    hOutName = hOutName,
                    cOutName = cOutName,
                    windowSize = windowSize,
                    hShape = hShape,
                    cShape = cShape,
                )
            } catch (error: Exception) {
                Log.w(TAG, "Silero VAD unavailable (${error.javaClass.simpleName})")
                try {
                    session?.close()
                } catch (_: Exception) {
                    // Best effort.
                }
                return null
            } finally {
                try {
                    options?.close()
                } catch (_: Exception) {
                    // Best effort.
                }
            }
        }
    }
}
