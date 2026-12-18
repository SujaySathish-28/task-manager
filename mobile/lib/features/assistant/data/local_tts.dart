import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'local_inference_exception.dart';

/// Persistent offline Piper/VITS speech synthesizer.
///
/// The voice model is loaded once in a background isolate and reused for
/// every reply. Synthesis returns 16-bit mono PCM WAV bytes that the native
/// assistant service can play directly from its cache.
class LocalTts {
  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _subscription;
  SendPort? _commandPort;
  Completer<SendPort>? _readyCompleter;
  Future<SendPort>? _startFuture;
  String? _loadedKey;
  final Map<int, Completer<Uint8List>> _pending = {};
  int _nextId = 0;
  bool _disposed = false;

  Future<Uint8List> synthesizeWavBytes({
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
    if (_disposed) {
      throw const LocalInferenceException(
        'tts_disposed',
        'The on-device voice is not available.',
      );
    }
    final port = await _ensureStarted(
      modelPath: modelPath,
      lexiconPath: lexiconPath,
      tokensPath: tokensPath,
    );
    final id = ++_nextId;
    final completer = Completer<Uint8List>();
    _pending[id] = completer;
    port.send({'type': 'synthesize', 'id': id, 'text': trimmed});

    try {
      return await completer.future.timeout(const Duration(seconds: 45));
    } on TimeoutException {
      _pending.remove(id);
      if (identical(_commandPort, port)) {
        _failAll(
          const LocalInferenceException(
            'tts_timeout',
            'On-device speech synthesis took too long.',
          ),
        );
        _resetWorker();
      }
      throw const LocalInferenceException(
        'tts_timeout',
        'On-device speech synthesis took too long.',
      );
    } catch (error) {
      if (error is LocalInferenceException) rethrow;
      throw const LocalInferenceException(
        'tts_failed',
        'On-device speech synthesis failed.',
      );
    }
  }

  Future<void> warmUp({
    required String modelPath,
    required String lexiconPath,
    required String tokensPath,
  }) async {
    if (_disposed) return;
    try {
      await _ensureStarted(
        modelPath: modelPath,
        lexiconPath: lexiconPath,
        tokensPath: tokensPath,
      );
    } catch (_) {
      // Warm-up is opportunistic; synthesis reports errors when needed.
    }
  }

  Future<SendPort> _ensureStarted({
    required String modelPath,
    required String lexiconPath,
    required String tokensPath,
  }) {
    if (_disposed) {
      return Future.error(
        const LocalInferenceException(
          'tts_disposed',
          'The on-device voice is not available.',
        ),
      );
    }
    final key = '$modelPath|$lexiconPath|$tokensPath';
    if (_startFuture != null && _loadedKey == key) {
      return _startFuture!;
    }
    _resetWorker();
    _loadedKey = key;
    final future = _startWorker(
      modelPath: modelPath,
      lexiconPath: lexiconPath,
      tokensPath: tokensPath,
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
    required String modelPath,
    required String lexiconPath,
    required String tokensPath,
  }) async {
    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final ready = Completer<SendPort>();
    _readyCompleter = ready;
    _subscription = receivePort.listen(_handleMessage);

    try {
      final isolate = await Isolate.spawn(
        _ttsIsolateMain,
        [receivePort.sendPort, modelPath, lexiconPath, tokensPath],
        onError: receivePort.sendPort,
        onExit: receivePort.sendPort,
        errorsAreFatal: true,
        debugName: 'taskflow-local-tts',
      );
      _isolate = isolate;
    } catch (_) {
      _cleanupPorts();
      throw const LocalInferenceException(
        'tts_load_failed',
        'The on-device voice could not start.',
      );
    }

    try {
      return await ready.future.timeout(const Duration(seconds: 45));
    } on TimeoutException {
      _resetWorker();
      throw const LocalInferenceException(
        'tts_load_timeout',
        'The on-device voice took too long to load.',
      );
    }
  }

  void _handleMessage(dynamic message) {
    if (_disposed) return;
    if (message == null) {
      _failAll(
        const LocalInferenceException(
          'tts_exited',
          'On-device speech synthesis stopped unexpectedly.',
        ),
      );
      _resetWorker();
      return;
    }
    if (message is List) {
      _failAll(
        const LocalInferenceException(
          'tts_crashed',
          'On-device speech synthesis could not run on this device.',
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
          'tts_load_failed',
          'The on-device voice could not be loaded.',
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
          final raw = map['bytes'];
          if (raw is Uint8List) {
            completer.complete(raw);
          } else {
            completer.complete(Uint8List.fromList(const []));
          }
        } else {
          final code = (map['code'] ?? 'tts_failed').toString();
          final messageText = (map['message'] ?? '').toString();
          completer.completeError(
            LocalInferenceException(
              code,
              messageText.isEmpty
                  ? 'On-device speech synthesis failed.'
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
        'tts_disposed',
        'On-device speech synthesis was closed.',
      ),
    );
    _resetWorker();
  }
}

Future<void> _ttsIsolateMain(List<Object?> args) async {
  final SendPort replyPort = args[0] as SendPort;
  final String modelPath = args[1] as String;
  final String lexiconPath = args[2] as String;
  final String tokensPath = args[3] as String;
  final commandPort = ReceivePort();
  replyPort.send({'type': 'port', 'port': commandPort.sendPort});

  sherpa.OfflineTts? tts;
  try {
    sherpa.initBindings();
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
        tts.free();
      } catch (_) {}
      commandPort.close();
      replyPort.send({'type': 'disposed'});
      return;
    }
    if (type != 'synthesize') continue;
    final id = message['id'];
    try {
      final text = (message['text'] ?? '').toString().trim();
      final audio = tts.generate(text: text, sid: 0, speed: 1.0);
      if (audio.samples.isEmpty || audio.sampleRate <= 0) {
        replyPort.send({
          'type': 'requestError',
          'id': id,
          'code': 'tts_empty_audio',
          'message': 'The on-device voice did not produce any audio.',
        });
        continue;
      }
      replyPort.send({
        'type': 'result',
        'id': id,
        'bytes': _encodeWav16(audio.samples, audio.sampleRate),
      });
    } catch (error) {
      replyPort.send({
        'type': 'requestError',
        'id': id,
        'code': 'tts_failed',
        'message': 'On-device speech synthesis failed.',
      });
    }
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
