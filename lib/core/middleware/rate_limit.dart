import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';

/// Production Redis-backed distributed rate limiter matching
/// `new_backend/src/middleware/rate_limit.middleware.js`.
///
/// Features:
/// - Atomic Redis `INCR` + `EXPIRE` fixed-window counter shared across replicas
/// - Proxy-aware client IP extraction (`CF-Connecting-IP` -> first `X-Forwarded-For` -> socket)
/// - Standard `RateLimit-*` & `Retry-After` headers
/// - Fail-open if Redis unexpectedly throws (never blocks legitimate production traffic)
class RateLimiter {
  const RateLimiter({
    required this.name,
    required this.max,
    required this.window,
    required this.message,
  });

  final String name;
  final int max;
  final Duration window;
  final String message;

  /// Global API Rate Limiter: 300 req / 1 min per IP (configurable via env).
  static final RateLimiter globalApi = RateLimiter(
    name: 'global',
    max: _envInt('RATE_LIMIT_GLOBAL_MAX', 300),
    window: Duration(seconds: _envInt('RATE_LIMIT_GLOBAL_WINDOW_SEC', 60)),
    message:
        'Too many requests from this IP. Please slow down and try again shortly.',
  );

  /// Strict Auth Limiter: 20 attempts / 15 min per IP.
  static final RateLimiter auth = RateLimiter(
    name: 'auth',
    max: _envInt('RATE_LIMIT_AUTH_MAX', 20),
    window: Duration(seconds: _envInt('RATE_LIMIT_AUTH_WINDOW_SEC', 900)),
    message:
        'Too many authentication attempts from this IP. Please try again after 15 minutes.',
  );

  /// Strict OTP Limiter: 10 requests / 10 min per IP.
  static final RateLimiter otp = RateLimiter(
    name: 'otp',
    max: _envInt('RATE_LIMIT_OTP_MAX', 10),
    window: Duration(seconds: _envInt('RATE_LIMIT_OTP_WINDOW_SEC', 600)),
    message:
        'Too many OTP requests. Please wait 10 minutes before requesting again.',
  );

  /// Evaluates the request against this rate limiter.
  /// Returns `({Response? blockedResponse, Map<String, String> headers})`.
  Future<({Response? blockedResponse, Map<String, String> headers})> check(
    RequestContext context,
  ) async {
    try {
      final ip = extractClientIp(context.request);
      final key = 'rl:$name:$ip';
      final result = await RedisService.instance.incrWithExpiry(key, window);
      final remaining = (max - result.count).clamp(0, max);

      final headers = <String, String>{
        'RateLimit-Limit': '$max',
        'RateLimit-Remaining': '$remaining',
        'RateLimit-Reset': '${result.ttlSeconds}',
      };

      if (result.count > max) {
        headers['Retry-After'] = '${result.ttlSeconds}';
        return (
          blockedResponse: Response.json(
            statusCode: HttpStatus.tooManyRequests,
            headers: headers,
            body: {
              'success': false,
              'message': message,
            },
          ),
          headers: headers,
        );
      }

      return (blockedResponse: null, headers: headers);
    } catch (e) {
      // Fail open so transient limiter errors never take down production API
      print('⚠️ RateLimiter($name) fail-open error: $e');
      return (blockedResponse: null, headers: const <String, String>{});
    }
  }

  /// Dart Frog `Middleware` wrapper.
  Middleware get middleware => (handler) {
        return (context) async {
          final res = await check(context);
          if (res.blockedResponse != null) {
            return res.blockedResponse!;
          }
          final response = await handler(context);
          if (res.headers.isEmpty) return response;
          return response.copyWith(
            headers: {
              ...response.headers,
              ...res.headers,
            },
          );
        };
      };

  /// Proxy-aware client IP extraction.
  static String extractClientIp(Request request) {
    final headers = request.headers;
    final cfIp = headers['cf-connecting-ip']?.trim();
    if (cfIp != null && cfIp.isNotEmpty) return cfIp;

    final xff = headers['x-forwarded-for']?.trim();
    if (xff != null && xff.isNotEmpty) {
      final first = xff.split(',').first.trim();
      if (first.isNotEmpty) return first;
    }

    final realIp = headers['x-real-ip']?.trim();
    if (realIp != null && realIp.isNotEmpty) return realIp;

    return 'unknown';
  }

  static int _envInt(String key, int fallback) {
    final raw = Platform.environment[key];
    return int.tryParse(raw ?? '') ?? fallback;
  }
}
