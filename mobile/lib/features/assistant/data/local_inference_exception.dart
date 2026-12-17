/// Error raised by an on-device inference component (STT, TTS, or LLM).
class LocalInferenceException implements Exception {
  const LocalInferenceException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => message;
}
