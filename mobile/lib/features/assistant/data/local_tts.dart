import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_inference_exception.dart';

/// Offline Piper/VITS speech synthesis backed by sherpa-onnx.
///
/// Synthesis runs in a short-lived isolate and returns 16-bit mono PCM WAV
/// bytes that the native assistant service can play directly from its cache.
class LocalTts {
  const LocalTts._();

  static Future<Uint8List> synthesizeWavBytes({
    required String modelPath,
    required String lexiconPath,
    required String tokensPath,
    required String text,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      throw const LocalInferenceException(
        'tts_empty',
        'There is nothing to say.',
      );
    }
    try {
      return await Isolate.run(
        () => _synthesizeSync(
          modelPath: modelPath,
          lexiconPath: lexiconPath,
          tokensPath: tokensPath,
          text: trimmed,
        ),
      );
    } on LocalInferenceException {
      rethrow;
    } catch (_) {
      throw const LocalInferenceException(
        'tts_failed',
        'On-device speech synthesis failed.',
      );
    }
  }
}

Uint8List _synthesizeSync({
  required String modelPath,
  required String lexiconPath,
  required String tokensPath,
  required String text,
}) {
  sherpa.initBindings();
  sherpa.OfflineTts? tts;
  try {
    tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: modelPath,
            lexicon: lexiconPath,
            tokens: tokensPath,
          ),
          numThreads: 2,
          debug: false,
          provider: 'cpu',
        ),
      ),
    );
    final audio = tts.generate(text: text, sid: 0, speed: 1.0);
    if (audio.samples.isEmpty || audio.sampleRate <= 0) {
      throw const LocalInferenceException(
        'tts_empty_audio',
        'The on-device voice did not produce any audio.',
      );
    }
    return _encodeWav16(audio.samples, audio.sampleRate);
  } finally {
    try {
      tts?.free();
    } catch (_) {}
  }
}

/// Encodes normalized mono float samples into a standard PCM16 WAV container.
Uint8List _encodeWav16(Float32List samples, int sampleRate) {
  final dataBytes = samples.length * 2;
  final bytes = Uint8List(44 + dataBytes);
  final view = ByteData.sublistView(bytes);

  void writeAscii(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      bytes[offset + i] = value.codeUnitAt(i);
    }
  }

  writeAscii(0, 'RIFF');
  view.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  view.setUint32(16, 16, Endian.little); // PCM chunk size
  view.setUint16(20, 1, Endian.little); // PCM format
  view.setUint16(22, 1, Endian.little); // mono
  view.setUint32(24, sampleRate, Endian.little);
  view.setUint32(28, sampleRate * 2, Endian.little); // byte rate
  view.setUint16(32, 2, Endian.little); // block align
  view.setUint16(34, 16, Endian.little); // bits per sample
  writeAscii(36, 'data');
  view.setUint32(40, dataBytes, Endian.little);

  var offset = 44;
  for (final sample in samples) {
    final clamped = sample.isNaN ? 0.0 : sample.clamp(-1.0, 1.0);
    final pcm = (clamped * 32767.0).round().clamp(-32768, 32767);
    bytes[offset++] = pcm & 0xff;
    bytes[offset++] = (pcm >> 8) & 0xff;
  }
  return bytes;
}
