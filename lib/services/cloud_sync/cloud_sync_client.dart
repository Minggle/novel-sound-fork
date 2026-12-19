import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'cloud_sync_models.dart';

class CloudSyncException implements Exception {
  const CloudSyncException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Lightweight REST client talking to the Cloudflare Workers + D1 sync backend.
class CloudSyncClient {
  CloudSyncClient({
    required String endpoint,
    required String token,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 20),
  }) : _baseUrl = _normalizeBaseUrl(endpoint),
       _token = token.trim(),
       _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  final String _baseUrl;
  final String _token;
  final http.Client _http;
  final bool _ownsClient;
  final Duration timeout;

  static String _normalizeBaseUrl(String endpoint) {
    var trimmed = endpoint.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      throw const CloudSyncException('请输入正确的服务器地址，例如 https://sync.example.com');
    }
    return trimmed;
  }

  Map<String, String> _headers({bool jsonBody = false}) => {
    'Authorization': 'Bearer $_token',
    'Accept': 'application/json',
    if (jsonBody) 'Content-Type': 'application/json; charset=utf-8',
  };

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = Uri.parse('$_baseUrl$path');
    return query == null ? base : base.replace(queryParameters: query);
  }

  Future<Map<String, dynamic>> _decodeResponse(http.Response response) async {
    Map<String, dynamic>? body;
    try {
      final parsed = jsonDecode(utf8.decode(response.bodyBytes));
      if (parsed is Map) {
        body = Map<String, dynamic>.from(parsed);
      }
    } catch (_) {
      // Fall through to status code handling.
    }

    if (response.statusCode == 401) {
      throw const CloudSyncException('访问密钥 (API Token) 校验失败，请检查密钥是否正确', statusCode: 401);
    }
    if (response.statusCode == 404) {
      throw const CloudSyncException('同步接口不存在，请确认服务器地址是否正确', statusCode: 404);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final serverError = body?['error']?.toString();
      throw CloudSyncException(
        serverError != null && serverError.isNotEmpty
            ? '云端同步失败：$serverError (HTTP ${response.statusCode})'
            : '云端同步服务返回异常 (HTTP ${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    if (body == null || body['ok'] != true) {
      throw CloudSyncException(
        body?['error']?.toString() ?? '云端返回了无效的同步数据',
        statusCode: response.statusCode,
      );
    }
    return body;
  }

  Future<CloudSyncStatusSnapshot> fetchStatus() async {
    try {
      final res = await _http
          .get(_uri('/api/v1/sync/status'), headers: _headers())
          .timeout(timeout);
      final json = await _decodeResponse(res);
      return CloudSyncStatusSnapshot.fromJson(json);
    } on CloudSyncException {
      rethrow;
    } on TimeoutException {
      throw const CloudSyncException('连接同步服务器超时，请检查网络或自定义域名解析');
    } catch (e) {
      throw CloudSyncException('无法连接同步服务器：$e');
    }
  }

  Future<CloudSyncPullResponse> pull({
    required int since,
    int limit = 500,
  }) async {
    try {
      final res = await _http
          .get(
            _uri('/api/v1/sync/pull', {
              'since': '$since',
              'limit': '$limit',
            }),
            headers: _headers(),
          )
          .timeout(timeout);
      final json = await _decodeResponse(res);
      return CloudSyncPullResponse.fromJson(json);
    } on CloudSyncException {
      rethrow;
    } on TimeoutException {
      throw const CloudSyncException('拉取云端增量数据超时');
    } catch (e) {
      throw CloudSyncException('拉取云端增量数据失败：$e');
    }
  }

  Future<CloudSyncPushResponse> push({
    required String deviceId,
    required String deviceName,
    required String platform,
    required List<CloudSyncChange> changes,
  }) async {
    try {
      final res = await _http
          .post(
            _uri('/api/v1/sync/push'),
            headers: _headers(jsonBody: true),
            body: jsonEncode({
              'deviceId': deviceId,
              'deviceName': deviceName,
              'platform': platform,
              'changes': changes.map((c) => c.toJson()).toList(growable: false),
            }),
          )
          .timeout(timeout);
      final json = await _decodeResponse(res);
      return CloudSyncPushResponse.fromJson(json);
    } on CloudSyncException {
      rethrow;
    } on TimeoutException {
      throw const CloudSyncException('上传本地同步记录超时');
    } catch (e) {
      throw CloudSyncException('上传本地同步记录失败：$e');
    }
  }

  void close() {
    if (_ownsClient) {
      _http.close();
    }
  }
}
