import 'dart:math' as math;
import 'dart:typed_data';

/// Prepares captured microphone samples for Whisper.
///
/// The native capture already endpointed the utterance. This pass softly
/// normalizes quiet recordings and trims leading/trailing near-silence so the
/// recognizer sees a focused speech segment instead of padding that can
/// trigger Whisper repetition loops. It never amplifies very low-level noise.
Float32List prepareSpeechSamples(
  Float32List samples, {
  int sampleRate = 16000,
}) {
  if (samples.isEmpty || sampleRate <= 0) return samples;

  var peak = 0.0;
  for (final sample in samples) {
    final magnitude = sample.abs();
    if (magnitude > peak) peak = magnitude;
  }
  if (peak <= 0.006) return samples;

  // Quiet but usable speech (peak between 0.006 and 0.35) gets a bounded
  // boost. Loud recordings stay untouched to avoid clipping.
  Float32List working = samples;
  if (peak < 0.35) {
    final gain = math.min(0.8 / peak, 10.0);
    if (gain > 1.15) {
      working = Float32List(samples.length);
      for (var i = 0; i < samples.length; i++) {
        working[i] = (samples[i] * gain).clamp(-1.0, 1.0);
      }
      peak = peak * gain;
    }
  }

  final frameLength = math.max(1, sampleRate ~/ 100); // 10 ms frames
  final frameCount = working.length ~/ frameLength;
  if (frameCount < 6) return working;

  final threshold = math.max(0.004, peak * 0.06);
  var firstActive = -1;
  var lastActive = -1;
  for (var frame = 0; frame < frameCount; frame++) {
    final start = frame * frameLength;
    var energy = 0.0;
    for (var i = 0; i < frameLength; i++) {
      final sample = working[start + i];
      energy += sample * sample;
    }
    final rms = math.sqrt(energy / frameLength);
    if (rms >= threshold) {
      if (firstActive < 0) firstActive = frame;
      lastActive = frame;
    }
  }
  if (firstActive < 0 || lastActive < firstActive) return working;

  final marginFrames = math.max(1, (sampleRate * 120) ~/ (1000 * frameLength));
  final startFrame = math.max(0, firstActive - marginFrames);
  final endFrame = math.min(frameCount - 1, lastActive + marginFrames);
  final start = startFrame * frameLength;
  final end = (endFrame + 1) * frameLength;
  if (start <= 0 && end >= working.length) return working;
  return Float32List.sublistView(working, start, end);
}
