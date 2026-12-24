import 'dart:async';
import 'dart:convert';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:http/http.dart' as http;
import '../core/config/env.dart';

/// Production Firebase Cloud Messaging (FCM) HTTP v1 service.
///
/// Key guarantees:
/// - Authenticates via Google Service Account RS256 JWT -> OAuth2 Bearer token exchange
/// - Caches OAuth2 access tokens until 60 seconds before expiry
/// - **Strictly non-blocking & fail-safe**: [sendToDeviceAsync] / [sendMulticastAsync]
///   run fire-and-forget with strict timeouts and never throw or block user requests
class FcmService {
  FcmService({
    EnvConfig? config,
    http.Client? httpClient,
    Duration requestTimeout = const Duration(seconds: 5),
  })  : _config = config ?? EnvConfig.instance,
        _httpClient = httpClient ?? http.Client(),
        _requestTimeout = requestTimeout;

  final EnvConfig _config;
  final http.Client _httpClient;
  final Duration _requestTimeout;

  String? _cachedAccessToken;
  DateTime? _tokenExpiresAt;

  static FcmService? _instance;
  static FcmService get instance => _instance ??= FcmService();

  /// Exchanges Google Service Account credentials for a cached OAuth2 access token.
  /// Returns `null` if credentials are missing or token exchange fails (never throws).
  Future<String?> _getAccessToken() async {
    if (_cachedAccessToken != null &&
        _tokenExpiresAt != null &&
        DateTime.now().isBefore(_tokenExpiresAt!)) {
      return _cachedAccessToken;
    }

    final clientEmail = _config.firebaseClientEmail;
    final rawPrivateKey = _config.firebasePrivateKey;
    if (clientEmail == null ||
        clientEmail.isEmpty ||
        rawPrivateKey == null ||
        rawPrivateKey.isEmpty) {
      return null;
    }

    try {
      final privateKeyPem = rawPrivateKey.replaceAll(r'\n', '\n');
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

      final jwt = JWT({
        'iss': clientEmail,
        'scope': 'https://www.googleapis.com/auth/firebase.messaging',
        'aud': 'https://oauth2.googleapis.com/token',
        'iat': nowSec,
        'exp': nowSec + 3600,
      });

      final assertion = jwt.sign(
        RSAPrivateKey(privateKeyPem),
        algorithm: JWTAlgorithm.RS256,
        noIssueAt: true,
      );

      final resp = await _httpClient
          .post(
            Uri.parse('https://oauth2.googleapis.com/token'),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {
              'grant_type': 'urn:ietf:params:oauth:grant-type:jwt-bearer',
              'assertion': assertion,
            },
          )
          .timeout(_requestTimeout);

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final json = jsonDecode(resp.body) as Map<String, dynamic>;
        final token = json['access_token']?.toString();
        final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 3600;
        if (token != null && token.isNotEmpty) {
          _cachedAccessToken = token;
          _tokenExpiresAt = DateTime.now().add(
            Duration(seconds: (expiresIn - 60).clamp(60, 3540)),
          );
          return token;
        }
      } else {
        print('⚠️ FCM OAuth2 token exchange failed (${resp.statusCode}): ${resp.body}');
      }
    } catch (e) {
      print('⚠️ FCM OAuth2 token error (non-blocking): $e');
    }
    return null;
  }

  /// Sends a push notification to a single FCM device registration token.
  /// Never throws; returns `false` on any failure/timeout.
  Future<bool> sendToDevice({
    required String deviceToken,
    required String title,
    required String body,
    Map<String, String>? data,
  }) async {
    if (deviceToken.isEmpty) return false;

    final projectId = _config.firebaseProjectId;
    if (projectId == null || projectId.isEmpty) {
      // Dev/staging without Firebase configured: skip gracefully
      return false;
    }

    try {
      final accessToken = await _getAccessToken();
      if (accessToken == null || accessToken.isEmpty) {
        print('⚠️ FCM skipped: no OAuth2 access token available.');
        return false;
      }

      final uri = Uri.parse(
        'https://fcm.googleapis.com/v1/projects/$projectId/messages:send',
      );

      final payload = {
        'message': {
          'token': deviceToken,
          'notification': {
            'title': title,
            'body': body,
          },
          if (data != null && data.isNotEmpty) 'data': data,
          'android': {
            'priority': 'high',
            'notification': {
              'sound': 'default',
              'channel_id': 'high_importance_channel',
            },
          },
          'apns': {
            'payload': {
              'aps': {
                'sound': 'default',
                'badge': 1,
              },
            },
          },
        },
      };

      final response = await _httpClient
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $accessToken',
            },
            body: jsonEncode(payload),
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 401) {
        // Clear stale cached token for next attempt
        _cachedAccessToken = null;
        _tokenExpiresAt = null;
      }

      final ok = response.statusCode >= 200 && response.statusCode < 300;
      if (!ok) {
        print('⚠️ FCM send failed (${response.statusCode}): ${response.body}');
      }
      return ok;
    } catch (e) {
      print('⚠️ FCM send error (non-blocking): $e');
      return false;
    }
  }

  /// Fire-and-forget non-blocking notification dispatch.
  /// Guarantees the caller / HTTP response is NEVER delayed or failed by FCM.
  void sendToDeviceAsync({
    required String deviceToken,
    required String title,
    required String body,
    Map<String, String>? data,
  }) {
    unawaited(
      sendToDevice(
        deviceToken: deviceToken,
        title: title,
        body: body,
        data: data,
      ).catchError((Object e) {
        print('⚠️ FCM async error (swallowed): $e');
        return false;
      }),
    );
  }

  /// Sends multicast notifications to multiple devices concurrently with per-call fail-safety.
  Future<int> sendMulticast({
    required List<String> deviceTokens,
    required String title,
    required String body,
    Map<String, String>? data,
  }) async {
    final validTokens = deviceTokens.where((t) => t.isNotEmpty).toSet().toList();
    if (validTokens.isEmpty) return 0;

    final results = await Future.wait(
      validTokens.map(
        (token) => sendToDevice(
          deviceToken: token,
          title: title,
          body: body,
          data: data,
        ).catchError((Object _) => false),
      ),
    );
    return results.where((ok) => ok).length;
  }

  /// Fire-and-forget non-blocking multicast dispatch.
  void sendMulticastAsync({
    required List<String> deviceTokens,
    required String title,
    required String body,
    Map<String, String>? data,
  }) {
    unawaited(
      sendMulticast(
        deviceTokens: deviceTokens,
        title: title,
        body: body,
        data: data,
      ).catchError((Object e) {
        print('⚠️ FCM multicast async error (swallowed): $e');
        return 0;
      }),
    );
  }
}
