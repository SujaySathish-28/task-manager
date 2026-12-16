import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import '../errors/api_exception.dart';

typedef TokenProvider = Future<String?> Function();

/// Thin, typed wrapper around the existing Express API.
///
/// The client is deliberately small: no retries are hidden from callers, and
/// every failure is converted into an [ApiException] with a safe message.
class ApiClient {
  ApiClient({
    required String baseUrl,
    required this.tokenProvider,
    http.Client? httpClient,
  }) : _baseUri = Uri.parse(baseUrl),
       _httpClient = httpClient ?? http.Client();

  Uri _baseUri;
  final TokenProvider tokenProvider;
  final http.Client _httpClient;

  String get baseUrl => _baseUri.toString();

  /// Switches the API host at runtime (for example after editing the server
  /// address on the sign-in screen).
  void updateBaseUrl(String baseUrl) {
    _baseUri = Uri.parse(baseUrl);
  }

  /// Called only when a request that carried a session token receives 401.
  void Function()? onUnauthorized;

  Future<Map<String, dynamic>> get(String path, {Map<String, String>? query}) {
    return _request('GET', path, query: query);
  }

  Future<Map<String, dynamic>> post(String path, {Object? body}) {
    return _request('POST', path, body: body);
  }

  Future<Map<String, dynamic>> patch(String path, {Object? body}) {
    return _request('PATCH', path, body: body);
  }

  Future<Map<String, dynamic>> delete(String path, {Object? body}) {
    return _request('DELETE', path, body: body);
  }

  void close() => _httpClient.close();

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) async {
    final token = await tokenProvider();
    final uri = _buildUri(path, query);
    final headers = <String, String>{'Accept': 'application/json'};
    if (body != null) headers['Content-Type'] = 'application/json';
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }

    http.Response response;
    try {
      final encodedBody = body == null ? null : jsonEncode(body);
      final request = switch (method) {
        'GET' => _httpClient.get(uri, headers: headers),
        'POST' => _httpClient.post(uri, headers: headers, body: encodedBody),
        'PATCH' => _httpClient.patch(uri, headers: headers, body: encodedBody),
        'DELETE' => _httpClient.delete(
          uri,
          headers: headers,
          body: encodedBody,
        ),
        _ => throw UnsupportedError('Unsupported method: $method'),
      };
      response = await request.timeout(AppConfig.requestTimeout);
    } on TimeoutException {
      throw const ApiException(
        'The server took too long to respond. Please try again.',
        isNetworkError: true,
      );
    } on SocketException {
      throw const ApiException(
        'Could not reach the Taskflow server. Check your connection and API URL.',
        isNetworkError: true,
      );
    } on http.ClientException {
      throw const ApiException(
        'Could not reach the Taskflow server. Check your connection and API URL.',
        isNetworkError: true,
      );
    }

    final payload = _decodeBody(response);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return payload;
    }

    if (response.statusCode == 401 && token != null && token.isNotEmpty) {
      onUnauthorized?.call();
    }
    throw ApiException(
      _extractMessage(payload) ??
          'The request failed (${response.statusCode}).',
      statusCode: response.statusCode,
    );
  }

  Uri _buildUri(String path, Map<String, String>? query) {
    final basePath = _baseUri.path.endsWith('/')
        ? _baseUri.path.substring(0, _baseUri.path.length - 1)
        : _baseUri.path;
    return _baseUri.replace(
      path: '$basePath$path',
      queryParameters: (query == null || query.isEmpty) ? null : query,
    );
  }

  Map<String, dynamic> _decodeBody(http.Response response) {
    if (response.bodyBytes.isEmpty) return const {};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } on FormatException {
      if (response.statusCode >= 200 && response.statusCode < 300) {
        throw const ApiException('The server returned an unexpected response.');
      }
    }
    return const {};
  }

  String? _extractMessage(Map<String, dynamic> payload) {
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
}
