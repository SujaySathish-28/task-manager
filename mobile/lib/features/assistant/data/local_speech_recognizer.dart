import 'dart:isolate';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_inference_exception.dart';

/// Thin wrapper around the sherpa-onnx offline Whisper recognizer.
///
/// Recognition runs in a short-lived background isolate so loading the
/// int8 encoder/decoder never blocks the UI thread. The temporary WAV file is
/// only read from app-private storage and is never uploaded anywhere.
class LocalSpeechRecognizer {
  const LocalSpeechRecognizer._();

  static Future<String> transcribeWavFile({
    required String wavPath,
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    String language = 'en',
  }) async {
    try {
      final text = await Isolate.run(
        () => _transcribeSync(
          wavPath: wavPath,
          encoderPath: encoderPath,
          decoderPath: decoderPath,
          tokensPath: tokensPath,
          language: language,
        ),
      );
      return text.trim();
    } on LocalInferenceException {
      rethrow;
    } catch (error) {
      throw LocalInferenceException(
        'stt_failed',
        'On-device speech recognition failed. Please try again.',
      );
    }
  }
}

String _transcribeSync({
  required String wavPath,
  required String encoderPath,
  required String decoderPath,
  required String tokensPath,
  required String language,
}) {
  sherpa.initBindings();
  final wave = sherpa.readWave(wavPath);
  if (wave.samples.isEmpty || wave.sampleRate <= 0) {
    throw const LocalInferenceException(
      'stt_empty_audio',
      'I did not catch any speech in that recording.',
    );
  }

  sherpa.OfflineRecognizer? recognizer;
  sherpa.OfflineStream? stream;
  try {
    recognizer = sherpa.OfflineRecognizer(
      sherpa.OfflineRecognizerConfig(
        feat: const sherpa.FeatureConfig(sampleRate: 16000, featureDim: 80),
        model: sherpa.OfflineModelConfig(
          whisper: sherpa.OfflineWhisperModelConfig(
            encoder: encoderPath,
            decoder: decoderPath,
            language: language,
            task: 'transcribe',
          ),
          tokens: tokensPath,
          numThreads: 2,
          debug: false,
          provider: 'cpu',
          modelType: 'whisper',
        ),
        decodingMethod: 'greedy_search',
      ),
    );
    stream = recognizer.createStream();
    stream.acceptWaveform(samples: wave.samples, sampleRate: wave.sampleRate);
    recognizer.decode(stream);
    return recognizer.getResult(stream).text;
  } finally {
    try {
      stream?.free();
    } catch (_) {}
    try {
      recognizer?.free();
    } catch (_) {}
  }
}
