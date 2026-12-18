import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';

import 'local_inference_exception.dart';

/// Structured response returned by the on-device language model.
class LocalLlmResponse {
  const LocalLlmResponse({required this.reply, this.action, this.arguments = const {}});

  final String reply;
  final String? action;
  final Map<String, dynamic> arguments;
}

/// Persistent on-device llama.cpp worker.
///
/// The GGUF model is loaded once inside a background isolate and reused for
/// every turn. Model loading and generation never touch the UI isolate.
class LocalLlmService {
  Isolate? _isolate;
  ReceivePort? _receivePort;
  StreamSubscription<dynamic>? _subscription;
  SendPort? _commandPort;
  Completer<SendPort>? _readyCompleter;
  Future<SendPort>? _startFuture;
  String? _loadedPath;
  final Map<int, Completer<String>> _pending = {};
  int _nextId = 0;
  bool _disposed = false;

  Future<LocalLlmResponse> generate({
    required String modelPath,
    required String systemPrompt,
    required List<Map<String, String>> history,
    required String userText,
  }) async {
    if (_disposed) {
      throw const LocalInferenceException(
        'llm_disposed',
        'The on-device language model is not available.',
      );
    }
    final port = await _ensureStarted(modelPath);
    final id = ++_nextId;
    final completer = Completer<String>();
    _pending[id] = completer;
    port.send({
      'type': 'generate',
      'id': id,
      'systemPrompt': systemPrompt,
      'history': _trimHistory(history),
      'userText': _truncate(userText, 800),
    });

    String raw;
    try {
      raw = await completer.future.timeout(const Duration(seconds: 120));
    } on TimeoutException {
      _pending.remove(id);
      if (identical(_commandPort, port)) {
        _failAll(
          const LocalInferenceException(
            'llm_timeout',
            'The on-device language model took too long to answer.',
          ),
        );
        _resetWorker();
      }
      throw const LocalInferenceException(
        'llm_timeout',
        'The on-device language model took too long to answer.',
      );
    } catch (error) {
      if (error is LocalInferenceException) rethrow;
      throw LocalInferenceException(
        'llm_failed',
        'The on-device language model could not answer. Please try again.',
      );
    }
    final parsed = _parseResponse(raw);
    if (kDebugMode) {
      debugPrint('[LocalLlm] raw: $raw');
      debugPrint('[LocalLlm] action=${parsed.action} args=${parsed.arguments}');
    }
    return parsed;
  }

  /// Loads the model in the background without generating a reply.
  Future<void> warmUp({required String modelPath}) async {
    if (_disposed) return;
    try {
      await _ensureStarted(modelPath);
    } catch (_) {
      // Warm-up is opportunistic; a real request reports any error.
    }
  }

  List<Map<String, String>> _trimHistory(List<Map<String, String>> history) {
    final entries = history
        .where((entry) => (entry['content'] ?? '').trim().isNotEmpty)
        .map(
          (entry) => {
            'role': entry['role'] == 'user' ? 'user' : 'assistant',
            'content': _truncate(entry['content'] ?? '', 300),
          },
        )
        .toList();
    if (entries.length <= 4) return entries;
    return entries.sublist(entries.length - 4);
  }

  String _truncate(String value, int maxChars) {
    final trimmed = value.trim();
    return trimmed.length <= maxChars
        ? trimmed
        : trimmed.substring(0, maxChars);
  }

  LocalLlmResponse _parseResponse(String raw) {
    var text = raw.trim();
    if (text.startsWith('```')) {
      final firstNewline = text.indexOf('\n');
      if (firstNewline >= 0) {
        text = text.substring(firstNewline + 1);
      }
      if (text.endsWith('```')) {
        text = text.substring(0, text.length - 3);
      }
      text = text.trim();
    }

    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start >= 0 && end > start) {
      try {
        final decoded = jsonDecode(text.substring(start, end + 1));
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          var reply = (map['reply'] ?? '').toString().trim();
          var actionRaw = (map['action'] ?? 'none').toString().trim();
          var appName = (map['app_name'] ?? '').toString().trim();
          var setting = (map['setting'] ?? '').toString().trim().toLowerCase();
          var contactName = (map['contact_name'] ?? '').toString().trim();

          // Small models occasionally pick the wrong enum value and slip the
          // intent into another field (for example setting="call" with a
          // contact name, or action="open_application" with app_name="Phone"
          // for a call request). Normalise recoverable responses before acting.
          if (actionRaw == 'open_system_setting' &&
              !_allowedSettings.contains(setting)) {
            if (contactName.isNotEmpty) {
              actionRaw = 'initiate_call';
            } else if (appName.isNotEmpty &&
                appName.toLowerCase() != 'system_settings' &&
                appName.toLowerCase() != 'settings') {
              actionRaw = 'open_application';
            } else {
              actionRaw = 'none';
            }
          }
          if (actionRaw == 'call' ||
              actionRaw == 'dial' ||
              actionRaw == 'phone_call') {
            actionRaw = 'initiate_call';
          }
          if (actionRaw == 'open_application' && contactName.isNotEmpty) {
            // A contact name means the model intended a call, not an app launch.
            actionRaw = 'initiate_call';
            appName = '';
          }
          if ((actionRaw == 'find_contact' ||
                  actionRaw == 'initiate_call') &&
              contactName.isEmpty &&
              appName.isNotEmpty) {
            contactName = appName;
            appName = '';
          }
          final knownAction =
              actionRaw.isEmpty || _allowedActions.contains(actionRaw);
          final action = knownAction && actionRaw.isNotEmpty
              ? actionRaw
              : 'none';
          if (!knownAction) {
            // Never let a small model claim it performed an unsupported action
            // (for example setting an alarm) after the action was dropped.
            reply =
                "I can't do that on this device. I can open apps, open "
                'settings, or help with contacts and calls offline.';
          }
          final arguments = <String, dynamic>{};
          if (action == 'open_application' ||
              action == 'uninstall_application') {
            arguments['app_name'] = appName;
          } else if (action == 'open_system_setting') {
            arguments['setting'] = setting;
          } else if (action == 'find_contact' || action == 'initiate_call') {
            arguments['contact_name'] = contactName;
          }
          return LocalLlmResponse(
            reply: reply.isEmpty && action == 'none'
                ? 'Sorry, I did not understand that.'
                : reply,
            action: action == 'none' ? null : action,
            arguments: arguments,
          );
        }
      } catch (_) {
        // Fall through to plain text handling.
      }
    }
    if (text.isEmpty) {
      throw const LocalInferenceException(
        'llm_empty',
        'The on-device language model returned an empty response.',
      );
    }
    return LocalLlmResponse(reply: text);
  }

  static const Set<String> _allowedSettings = {
    'settings',
    'wifi',
    'bluetooth',
    'location',
    'sound',
    'display',
    'battery',
    'data_usage',
    'airplane_mode',
    'nfc',
    'device_info',
    'security',
    'accessibility',
    'apps',
    'notifications',
    'date_time',
    'language',
    'storage',
  };

  static const Set<String> _allowedActions = {
    'none',
    'open_application',
    'open_system_setting',
    'find_contact',
    'initiate_call',
    'uninstall_application',
  };

  Future<SendPort> _ensureStarted(String modelPath) {
    if (_disposed) {
      return Future.error(
        const LocalInferenceException(
          'llm_disposed',
          'The on-device language model is not available.',
        ),
      );
    }
    if (_startFuture != null && _loadedPath == modelPath) {
      return _startFuture!;
    }
    _resetWorker();
    _loadedPath = modelPath;
    final future = _startWorker(modelPath);
    _startFuture = future;
    future.then(
      (_) {},
      onError: (_) {
        if (identical(_startFuture, future)) {
          _startFuture = null;
          _loadedPath = null;
          _resetWorker();
        }
      },
    );
    return future;
  }

  Future<SendPort> _startWorker(String modelPath) async {
    final receivePort = ReceivePort();
    _receivePort = receivePort;
    final ready = Completer<SendPort>();
    _readyCompleter = ready;
    _subscription = receivePort.listen(_handleMessage);

    try {
      final isolate = await Isolate.spawn(
        _llmIsolateMain,
        [receivePort.sendPort, modelPath],
        onError: receivePort.sendPort,
        onExit: receivePort.sendPort,
        errorsAreFatal: true,
        debugName: 'taskflow-local-llm',
      );
      _isolate = isolate;
    } catch (_) {
      _cleanupPorts();
      throw const LocalInferenceException(
        'llm_load_failed',
        'The on-device language model could not start.',
      );
    }

    try {
      return await ready.future.timeout(const Duration(seconds: 90));
    } on TimeoutException {
      _resetWorker();
      throw const LocalInferenceException(
        'llm_load_timeout',
        'The on-device language model took too long to load.',
      );
    }
  }

  void _handleMessage(dynamic message) {
    if (_disposed) return;
    if (message == null) {
      _failAll(
        const LocalInferenceException(
          'llm_exited',
          'The on-device language model stopped unexpectedly.',
        ),
      );
      _resetWorker();
      return;
    }
    if (message is List) {
      _failAll(
        const LocalInferenceException(
          'llm_crashed',
          'The on-device language model could not run on this device.',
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
          'llm_load_failed',
          'The on-device language model could not be loaded.',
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
          completer.completeError(
            const LocalInferenceException(
              'llm_failed',
              'The on-device language model could not answer. Please try again.',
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
    _loadedPath = null;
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
        'llm_disposed',
        'The on-device language model was closed.',
      ),
    );
    _resetWorker();
  }
}

Future<void> _llmIsolateMain(List<Object?> args) async {
  final SendPort replyPort = args[0] as SendPort;
  final String modelPath = args[1] as String;
  final commandPort = ReceivePort();
  replyPort.send({'type': 'port', 'port': commandPort.sendPort});

  LlamaEngine? engine;
  try {
    engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(modelPath)),
      params: const ModelParams(
        contextSize: 2048,
        numberOfThreads: 4,
        numberOfThreadsBatch: 4,
        gpuLayers: 0,
        device: ComputeDevice.cpu,
        preferredBackend: GpuBackend.cpu,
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
        await engine.dispose();
      } catch (_) {}
      commandPort.close();
      replyPort.send({'type': 'disposed'});
      return;
    }
    if (type != 'generate') continue;
    final id = message['id'];
    try {
      final text = await _generateInIsolate(engine, message);
      replyPort.send({'type': 'result', 'id': id, 'text': text});
    } catch (error) {
      replyPort.send({
        'type': 'requestError',
        'id': id,
        'message': error.toString(),
      });
    }
  }
}

const Map<String, dynamic> _responseSchema = {
  'type': 'object',
  'properties': {
    'reply': {'type': 'string'},
    'action': {
      'type': 'string',
      'enum': [
        'none',
        'open_application',
        'open_system_setting',
        'find_contact',
        'initiate_call',
        'uninstall_application',
      ],
    },
    'app_name': {'type': 'string'},
    'setting': {
      'type': 'string',
      'enum': [
        '',
        'settings',
        'wifi',
        'bluetooth',
        'location',
        'sound',
        'display',
        'battery',
        'data_usage',
        'airplane_mode',
        'nfc',
        'device_info',
        'security',
        'accessibility',
        'apps',
        'notifications',
        'date_time',
        'language',
        'storage',
      ],
    },
    'contact_name': {'type': 'string'},
  },
  'required': [
    'reply',
    'action',
    'app_name',
    'setting',
    'contact_name',
  ],
  'additionalProperties': false,
};

const Map<String, dynamic> _responseFormat = {
  'type': 'json_schema',
  'json_schema': {
    'name': 'assistant_response',
    'strict': true,
    'schema': _responseSchema,
  },
};

Future<String> _generateInIsolate(
  LlamaEngine engine,
  Map<String, dynamic> request,
) async {
  final messages = <LlamaChatMessage>[
    LlamaChatMessage.fromText(
      role: LlamaChatRole.system,
      text: (request['systemPrompt'] ?? '').toString(),
    ),
  ];
  final history = request['history'];
  if (history is List) {
    for (final entry in history) {
      if (entry is! Map) continue;
      final content = (entry['content'] ?? '').toString().trim();
      if (content.isEmpty) continue;
      messages.add(
        LlamaChatMessage.fromText(
          role: entry['role'] == 'user'
              ? LlamaChatRole.user
              : LlamaChatRole.assistant,
          text: content,
        ),
      );
    }
  }
  messages.add(
    LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: (request['userText'] ?? '').toString(),
    ),
  );

  const params = GenerationParams(
    maxTokens: 160,
    temp: 0.3,
    topK: 40,
    topP: 0.9,
  );

  try {
    return await _collect(engine, messages, params, _responseFormat);
  } on LlamaUnsupportedException {
    return _collect(engine, messages, params, null);
  } on LlamaArgumentException {
    return _collect(engine, messages, params, null);
  }
}

Future<String> _collect(
  LlamaEngine engine,
  List<LlamaChatMessage> messages,
  GenerationParams params,
  Map<String, dynamic>? responseFormat,
) async {
  final buffer = StringBuffer();
  final chunks = responseFormat == null
      ? engine.create(messages, params: params, enableThinking: false)
      : engine.create(
          messages,
          params: params,
          responseFormat: responseFormat,
          enableThinking: false,
        );
  await for (final chunk in chunks) {
    final text = chunk.text;
    if (text.isNotEmpty) buffer.write(text);
  }
  return buffer.toString();
}
