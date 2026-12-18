import 'dart:async';
import 'dart:isolate';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_inference_exception.dart';
import 'speech_audio_processor.dart';

/// Persistent on-device Whisper recognizer.
///
/// The int8 encoder/decoder are loaded once inside a background isolate and
/// reused for every utterance. A recording still lives only in app-private
/// storage and is discarded after transcription.
class LocalSpeechRecognizer {
  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _subscription;
  SendPort? _commandPort;
  Completer<SendPort>? _readyCompleter;
  Future<SendPort>? _startFuture;
  String? _loadedKey;
  final Map<int, Completer<String>> _pending = {};
  int _nextId = 0;
  bool _disposed = false;

  Future<String> transcribeWavFile({
    required String wavPath,
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    String language = 'en',
  }) async {
    if (_disposed) {
      throw const LocalInferenceException(
        'stt_disposed',
        'On-device speech recognition is not available.',
      );
    }
    final port = await _ensureStarted(
      encoderPath: encoderPath,
      decoderPath: decoderPath,
      tokensPath: tokensPath,
      language: language,
    );
    final id = ++_nextId;
    final completer = Completer<String>();
    _pending[id] = completer;
    port.send({
      'type': 'transcribe',
      'id': id,
      'wavPath': wavPath,
      'language': language,
    });

    try {
      final text = await completer.future.timeout(const Duration(seconds: 45));
      return text.trim();
    } on TimeoutException {
      _pending.remove(id);
      if (identical(_commandPort, port)) {
        _failAll(
          const LocalInferenceException(
            'stt_timeout',
            'On-device speech recognition took too long.',
          ),
        );
        _resetWorker();
      }
      throw const LocalInferenceException(
        'stt_timeout',
        'On-device speech recognition took too long.',
      );
    } catch (error) {
      if (error is LocalInferenceException) rethrow;
      throw const LocalInferenceException(
        'stt_failed',
        'On-device speech recognition failed. Please try again.',
      );
    }
  }

  /// Loads the recognizer in the background without transcribing anything.
  Future<void> warmUp({
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    String language = 'en',
  }) async {
    if (_disposed) return;
    try {
      await _ensureStarted(
        encoderPath: encoderPath,
        decoderPath: decoderPath,
        tokensPath: tokensPath,
        language: language,
      );
    } catch (_) {
      // Warm-up is opportunistic; the real request reports any error.
    }
  }

  Future<SendPort> _ensureStarted({
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    required String language,
  }) {
    if (_disposed) {
      return Future.error(
        const LocalInferenceException(
          'stt_disposed',
          'On-device speech recognition is not available.',
        ),
      );
    }
    final key = '$encoderPath|$decoderPath|$tokensPath|$language';
    if (_startFuture != null && _loadedKey == key) {
      return _startFuture!;
    }
    _resetWorker();
    _loadedKey = key;
    final future = _startWorker(
      encoderPath: encoderPath,
      decoderPath: decoderPath,
      tokensPath: tokensPath,
      language: language,
    );
    _startFuture = future;
    future.then(
      (_) {},
      onError: (_) {
        if (identical(_startFuture, future)) {
          _startFuture = null;
          _loadedKey = null;
          _resetWorker();
        }
      },
    );
    return future;
  }

  Future<SendPort> _startWorker({
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    required String language,
  }) async {
    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final ready = Completer<SendPort>();
    _readyCompleter = ready;
    _subscription = receivePort.listen(_handleMessage);

    try {
      final isolate = await Isolate.spawn(
        _speechIsolateMain,
        [
          receivePort.sendPort,
          encoderPath,
          decoderPath,
          tokensPath,
          language,
        ],
        onError: receivePort.sendPort,
        onExit: receivePort.sendPort,
        errorsAreFatal: true,
        debugName: 'taskflow-local-stt',
      );
      _isolate = isolate;
    } catch (_) {
      _cleanupPorts();
      throw const LocalInferenceException(
        'stt_load_failed',
        'The on-device speech model could not start.',
      );
    }

    try {
      return await ready.future.timeout(const Duration(seconds: 60));
    } on TimeoutException {
      _resetWorker();
      throw const LocalInferenceException(
        'stt_load_timeout',
        'The on-device speech model took too long to load.',
      );
    }
  }

  void _handleMessage(dynamic message) {
    if (_disposed) return;
    if (message == null) {
      _failAll(
        const LocalInferenceException(
          'stt_exited',
          'On-device speech recognition stopped unexpectedly.',
        ),
      );
      _resetWorker();
      return;
    }
    if (message is List) {
      _failAll(
        const LocalInferenceException(
          'stt_crashed',
          'On-device speech recognition could not run on this device.',
        ),
      );
      _resetWorker();
      return;
    }
    if (message is! Map) return;
    final map = Map<String, dynamic>.from(message);
    switch (map['type']) {
      case 'port':
        _commandPort = map['port'] as SendPort?;
        return;
      case 'ready':
        final port = _commandPort;
        final ready = _readyCompleter;
        _readyCompleter = null;
        if (port != null && ready != null && !ready.isCompleted) {
          ready.complete(port);
        }
        return;
      case 'error':
        final ready = _readyCompleter;
        _readyCompleter = null;
        final error = LocalInferenceException(
          'stt_load_failed',
          'The on-device speech model could not be loaded.',
        );
        if (ready != null && !ready.isCompleted) {
          ready.completeError(error);
        }
        _failAll(error);
        _resetWorker();
        return;
      case 'result':
      case 'requestError':
        final id = (map['id'] as num?)?.toInt();
        final completer = _pending.remove(id);
        if (completer == null || completer.isCompleted) return;
        if (map['type'] == 'result') {
          completer.complete((map['text'] ?? '').toString());
        } else {
          final code = (map['code'] ?? 'stt_failed').toString();
          final messageText = (map['message'] ?? '').toString();
          completer.completeError(
            LocalInferenceException(
              code,
              messageText.isEmpty
                  ? 'On-device speech recognition failed. Please try again.'
                  : messageText,
            ),
          );
        }
        return;
    }
  }

  void _failAll(LocalInferenceException error) {
    final ready = _readyCompleter;
    _readyCompleter = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(error);
    }
    final pending = _pending.values.toList(growable: false);
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }

  void _resetWorker() {
    final isolate = _isolate;
    final port = _commandPort;
    _isolate = null;
    _commandPort = null;
    _readyCompleter = null;
    _startFuture = null;
    _loadedKey = null;
    if (isolate != null) {
      try {
        port?.send({'type': 'dispose'});
      } catch (_) {}
    }
    _cleanupPorts();
  }

  void _cleanupPorts() {
    final subscription = _subscription;
    _subscription = null;
    subscription?.cancel();
    final receivePort = _receivePort;
    _receivePort = null;
    receivePort?.close();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _failAll(
      const LocalInferenceException(
        'stt_disposed',
        'On-device speech recognition was closed.',
      ),
    );
    _resetWorker();
  }
}

Future<void> _speechIsolateMain(List<Object?> args) async {
  final SendPort replyPort = args[0] as SendPort;
  final String encoderPath = args[1] as String;
  final String decoderPath = args[2] as String;
  final String tokensPath = args[3] as String;
  final String language = args[4] as String;
  final commandPort = ReceivePort();
  replyPort.send({'type': 'port', 'port': commandPort.sendPort});

  sherpa.OfflineRecognizer? recognizer;
  try {
    sherpa.initBindings();
    recognizer = sherpa.OfflineRecognizer(
      sherpa.OfflineRecognizerConfig(
        feat: const sherpa.FeatureConfig(sampleRate: 16000, featureDim: 80),
        model: sherpa.OfflineModelConfig(
          whisper: sherpa.OfflineWhisperModelConfig(
            encoder: encoderPath,
            decoder: decoderPath,
            language: language.isEmpty ? 'en' : language,
            task: 'transcribe',
          ),
          tokens: tokensPath,
          numThreads: 4,
          debug: false,
          provider: 'cpu',
          modelType: 'whisper',
        ),
        decodingMethod: 'greedy_search',
      ),
    );
  } catch (error) {
    replyPort.send({'type': 'error', 'message': error.toString()});
    commandPort.close();
    return;
  }
  replyPort.send({'type': 'ready'});

  await for (final raw in commandPort) {
    if (raw is! Map) continue;
    final message = Map<String, dynamic>.from(raw);
    final type = message['type'];
    if (type == 'dispose') {
      try {
        recognizer.free();
      } catch (_) {}
      commandPort.close();
      replyPort.send({'type': 'disposed'});
      return;
    }
    if (type != 'transcribe') continue;
    final id = message['id'];
    sherpa.OfflineStream? stream;
    try {
      final wavPath = (message['wavPath'] ?? '').toString();
      final wave = sherpa.readWave(wavPath);
      final prepared = prepareSpeechSamples(
        wave.samples,
        sampleRate: wave.sampleRate,
      );
      if (prepared.isEmpty || wave.sampleRate <= 0) {
        replyPort.send({
          'type': 'requestError',
          'id': id,
          'code': 'stt_empty_audio',
          'message': 'I did not catch any speech in that recording.',
        });
        continue;
      }
      stream = recognizer.createStream();
      stream.acceptWaveform(
        samples: prepared,
        sampleRate: wave.sampleRate,
      );
      recognizer.decode(stream);
      final text = recognizer.getResult(stream).text;
      replyPort.send({'type': 'result', 'id': id, 'text': text});
    } catch (error) {
      replyPort.send({
        'type': 'requestError',
        'id': id,
        'code': 'stt_failed',
        'message': 'On-device speech recognition failed. Please try again.',
      });
    } finally {
      try {
        stream?.free();
      } catch (_) {}
    }
  }
}
