import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../core/config/app_config.dart';
import '../../../core/errors/api_exception.dart';
import '../../../core/network/api_client.dart';
import '../../../core/network/response_data.dart';

class PendingVoiceConfirmation {
  const PendingVoiceConfirmation({
    required this.id,
    required this.tool,
    required this.description,
  });

  final String id;
  final String tool;
  final String description;

  factory PendingVoiceConfirmation.fromJson(Map<String, dynamic> json) {
    return PendingVoiceConfirmation(
      id: json['id']?.toString() ?? '',
      tool: json['tool']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
    );
  }
}

/// A device action queued by the AI backend for on-device execution.
///
/// The backend only supplies an allowlisted action name and validated
/// human-friendly arguments; package names, contacts, and phone numbers are
/// resolved on the Android device.
class PendingDeviceAction {
  const PendingDeviceAction({
    required this.id,
    required this.action,
    required this.arguments,
    required this.description,
    this.requiresConfirmation = false,
  });

  final String id;
  final String action;
  final Map<String, dynamic> arguments;
  final String description;
  final bool requiresConfirmation;

  factory PendingDeviceAction.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['arguments'];
    return PendingDeviceAction(
      id: json['id']?.toString() ?? '',
      action: json['action']?.toString() ?? '',
      arguments: rawArgs is Map
          ? Map<String, dynamic>.from(rawArgs)
          : const <String, dynamic>{},
      description: json['description']?.toString() ?? '',
      requiresConfirmation: json['requiresConfirmation'] == true,
    );
  }
}

class VoiceChatResult {
  const VoiceChatResult({
    required this.reply,
    this.language,
    this.languageName,
    this.pendingConfirmation,
    this.pendingDeviceAction,
  });

  final String reply;
  final String? language;
  final String? languageName;
  final PendingVoiceConfirmation? pendingConfirmation;
  final PendingDeviceAction? pendingDeviceAction;
}

class VoiceAudio {
  const VoiceAudio({required this.bytes, required this.mimeType});

  final Uint8List bytes;
  final String mimeType;
}

/// Contract for the existing voice-service assistant endpoints.
abstract interface class VoiceApi {
  Future<VoiceChatResult> chat({
    required String transcript,
    required List<Map<String, String>> history,
    required String timezone,
    String? language,
  });

  Future<VoiceChatResult> confirm(String pendingId);

  Future<VoiceAudio> synthesizeSpeech(String text, {String? language});

  void close();
}

class HttpVoiceApi implements VoiceApi {
  HttpVoiceApi({
    required String baseUrl,
    required this.tokenProvider,
    http.Client? httpClient,
  }) : _baseUri = Uri.parse(baseUrl),
       _httpClient = httpClient ?? http.Client();

  Uri _baseUri;
  final TokenProvider tokenProvider;
  final http.Client _httpClient;

  void updateBaseUrl(String baseUrl) {
    _baseUri = Uri.parse(baseUrl);
  }

  /// Called when an authenticated request receives 401.
  void Function()? onUnauthorized;

  @override
  Future<VoiceChatResult> chat({
    required String transcript,
    required List<Map<String, String>> history,
    required String timezone,
    String? language,
  }) async {
    final payload = await _postJson('/voice/chat', {
      'transcript': transcript,
      'history': history,
      'timezone': timezone,
      if (language != null && language.isNotEmpty) 'language': language,
    }, timeout: AppConfig.voiceChatTimeout);
    return _chatResult(payload);
  }

  @override
  Future<VoiceChatResult> confirm(String pendingId) async {
    final payload = await _postJson('/voice/chat/confirm', {
      'id': pendingId,
    }, timeout: AppConfig.voiceChatTimeout);
    return _chatResult(payload, allowMissingPending: true);
  }

  @override
  Future<VoiceAudio> synthesizeSpeech(String text, {String? language}) async {
    final token = await tokenProvider();
    final uri = _uri('/voice/speak');
    final headers = <String, String>{
      'Accept': 'audio/mpeg, audio/wav, application/octet-stream',
      'Content-Type': 'application/json',
    };
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    http.Response response;
    try {
      response = await _httpClient
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'text': speakableText(text),
              if (language != null && language.isNotEmpty) 'language': language,
            }),
          )
          .timeout(AppConfig.voiceSpeechTimeout);
    } on TimeoutException {
      throw const ApiException(
        'The spoken reply took too long to prepare.',
        isNetworkError: true,
      );
    } on SocketException {
      throw const ApiException(
        'Could not reach the voice service. Check VOICE_API_URL and your connection.',
        isNetworkError: true,
      );
    } on http.ClientException {
      throw const ApiException(
        'Could not reach the voice service. Check VOICE_API_URL and your connection.',
        isNetworkError: true,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      _handleFailure(response);
    }
    if (response.bodyBytes.isEmpty) {
      throw const ApiException('The voice service returned an empty reply.');
    }
    final contentType = response.headers['content-type'] ?? 'audio/mpeg';
    return VoiceAudio(
      bytes: response.bodyBytes,
      mimeType: contentType.split(';').first.trim(),
    );
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body, {
    required Duration timeout,
  }) async {
    final token = await tokenProvider();
    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
    };
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    http.Response response;
    try {
      response = await _httpClient
          .post(_uri(path), headers: headers, body: jsonEncode(body))
          .timeout(timeout);
    } on TimeoutException {
      throw const ApiException(
        'The assistant took too long to respond. Please try again.',
        isNetworkError: true,
      );
    } on SocketException {
      throw const ApiException(
        'Could not reach the voice service. Check VOICE_API_URL and your connection.',
        isNetworkError: true,
      );
    } on http.ClientException {
      throw const ApiException(
        'Could not reach the voice service. Check VOICE_API_URL and your connection.',
        isNetworkError: true,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      _handleFailure(response);
    }
    final decoded = _decodeJson(response.bodyBytes);
    if (decoded == null) {
      throw const ApiException(
        'The voice service returned an unexpected response.',
      );
    }
    return decoded;
  }

  VoiceChatResult _chatResult(
    Map<String, dynamic> payload, {
    bool allowMissingPending = false,
  }) {
    if (payload['success'] == false) {
      throw ApiException(
        _messageFrom(payload) ?? 'The assistant could not answer.',
      );
    }
    final data = responseData(payload);
    final reply =
        data['reply']?.toString().trim() ??
        payload['message']?.toString().trim() ??
        '';
    if (reply.isEmpty) {
      throw const ApiException('The assistant returned an empty reply.');
    }

    PendingVoiceConfirmation? pending;
    final pendingJson = data['pendingConfirmation'];
    if (pendingJson is Map) {
      final parsed = PendingVoiceConfirmation.fromJson(
        Map<String, dynamic>.from(pendingJson),
      );
      if (parsed.id.isNotEmpty) pending = parsed;
    }

    PendingDeviceAction? deviceAction;
    final deviceJson = data['pendingDeviceAction'];
    if (deviceJson is Map) {
      final parsed = PendingDeviceAction.fromJson(
        Map<String, dynamic>.from(deviceJson),
      );
      if (parsed.action.isNotEmpty) deviceAction = parsed;
    }

    if (!allowMissingPending &&
        pending == null &&
        deviceAction == null &&
        data['requiresConfirmation'] == true) {
      throw const ApiException(
        'The assistant needs confirmation, but no action was returned.',
      );
    }

    return VoiceChatResult(
      reply: reply,
      language: data['language']?.toString(),
      languageName: data['languageName']?.toString(),
      pendingConfirmation: pending,
      pendingDeviceAction: deviceAction,
    );
  }

  Never _handleFailure(http.Response response) {
    final payload = _decodeJson(response.bodyBytes);
    final message = payload == null ? null : _messageFrom(payload);
    if (response.statusCode == 401) {
      onUnauthorized?.call();
    }
    throw ApiException(
      message ?? 'The voice service request failed (${response.statusCode}).',
      statusCode: response.statusCode,
    );
  }

  String? _messageFrom(Map<String, dynamic> payload) {
    final error = payload['error'];
    if (error is Map) {
      final message = error['message'];
      if (message is String && message.trim().isNotEmpty) return message;
    }
    final message = payload['message'];
    if (message is String && message.trim().isNotEmpty) return message;
    final detail = payload['detail'];
    if (detail is String && detail.trim().isNotEmpty) return detail;
    return null;
  }

  Map<String, dynamic>? _decodeJson(Uint8List bytes) {
    if (bytes.isEmpty) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      return null;
    }
    return null;
  }

  Uri _uri(String path) {
    final basePath = _baseUri.path.endsWith('/')
        ? _baseUri.path.substring(0, _baseUri.path.length - 1)
        : _baseUri.path;
    return _baseUri.replace(path: '$basePath$path');
  }

  @override
  void close() => _httpClient.close();
}

/// No-network voice API used by the mobile app's fully on-device assistant.
///
/// The production app always wires a [LocalModelManager] and never depends on
/// the legacy HTTP/cloud voice service. Keeping this fail-closed stub ensures
/// no code path can silently fall back to a remote assistant.
class OnDeviceVoiceApi implements VoiceApi {
  const OnDeviceVoiceApi();

  static const ApiException _unavailable = ApiException(
    'The assistant runs fully on this device. Download its models from the '
    'Assistant screen and try again.',
  );

  @override
  Future<VoiceChatResult> chat({
    required String transcript,
    required List<Map<String, String>> history,
    required String timezone,
    String? language,
  }) async {
    throw _unavailable;
  }

  @override
  Future<VoiceChatResult> confirm(String pendingId) async {
    throw _unavailable;
  }

  @override
  Future<VoiceAudio> synthesizeSpeech(String text, {String? language}) async {
    throw _unavailable;
  }

  @override
  void close() {}
}

/// Trim text to the voice-service TTS limit without cutting mid-sentence when
/// a sensible boundary exists. The backend enforces a 600 character maximum.
String speakableText(String value, {int maxLength = 600}) {
  final text = value.trim();
  if (text.length <= maxLength) return text;
  final clipped = text.substring(0, maxLength - 1);
  final boundary = [
    clipped.lastIndexOf('. '),
    clipped.lastIndexOf('! '),
    clipped.lastIndexOf('? '),
  ].reduce((left, right) => left > right ? left : right);
  if (boundary > maxLength ~/ 2) {
    return clipped.substring(0, boundary + 1).trim();
  }
  return '${clipped.trimRight()}…';
}
