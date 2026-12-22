import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/act_models.dart';

class KyraApiException implements Exception {
  final String message;
  const KyraApiException(this.message);

  @override
  String toString() => message;
}

/// Talks to kyra-backend (`GET /health`, `POST /act`).
class KyraApiService {
  final http.Client _client;

  KyraApiService([http.Client? client]) : _client = client ?? http.Client();

  Future<HealthResponse> getHealth(String baseUrl) async {
    final resp = await _send(
      () => _client
          .get(Uri.parse('$baseUrl/health'))
          .timeout(const Duration(seconds: 5)),
      baseUrl,
    );
    return HealthResponse.fromJson(_decodeObject(resp));
  }

  Future<ActResponse> act(String baseUrl, ActRequest request) async {
    final resp = await _send(
      () => _client
          .post(
            Uri.parse('$baseUrl/act'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(request.toJson()),
          )
          // Backend inference timeout is 120s; allow margin for model cold-load.
          .timeout(const Duration(seconds: 180)),
      baseUrl,
    );
    return ActResponse.fromJson(_decodeObject(resp));
  }

  /// Asks the backend LLM planner to parse [prompt].
  /// Returns (plan: null, error: reason) on any failure so the caller can log
  /// why and fall back to the raw goal.
  Future<({ActionPlan? plan, String? error})> planGoal(
    String baseUrl,
    String prompt,
  ) async {
    final http.Response resp;
    try {
      resp = await _client
          .post(
            Uri.parse('$baseUrl/plan'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'prompt': prompt}),
          )
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      return (plan: null, error: 'timeout after 15s');
    } catch (e) {
      return (plan: null, error: 'network error: $e');
    }
    if (resp.statusCode != 200) {
      return (plan: null, error: 'HTTP ${resp.statusCode}');
    }
    try {
      return (plan: ActionPlan.fromJson(_decodeObject(resp)), error: null);
    } catch (_) {
      return (plan: null, error: 'invalid plan JSON');
    }
  }

  Future<http.Response> _send(
    Future<http.Response> Function() run,
    String baseUrl,
  ) async {
    try {
      final resp = await run();
      if (resp.statusCode != 200) {
        throw KyraApiException(
          'Backend HTTP ${resp.statusCode}: ${_errorDetail(resp)}',
        );
      }
      return resp;
    } on SocketException {
      throw KyraApiException(
        'Cannot reach backend at $baseUrl — check the laptop is on, its IP is right, '
        'and the phone is on the same Wi-Fi.',
      );
    } on HttpException catch (e) {
      throw KyraApiException('HTTP error talking to $baseUrl: ${e.message}');
    } on KyraApiException {
      rethrow;
    } catch (e) {
      throw KyraApiException('Request to $baseUrl failed: $e');
    }
  }

  Map<String, dynamic> _decodeObject(http.Response resp) {
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw KyraApiException('Unexpected backend response: ${resp.body}');
    }
    return decoded;
  }

  String _errorDetail(http.Response resp) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {
      // fall through to raw body
    }
    return resp.body;
  }
}
