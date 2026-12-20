# ONNX Runtime's JNI bridge resolves Java model/result classes by name at
# runtime (for example ai.onnxruntime.TensorInfo and OrtSession.run). R8 in
# release builds must not rename or remove these classes or their members.
-keep class ai.onnxruntime.** { *; }
