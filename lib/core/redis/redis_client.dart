import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:resp_client/resp_client.dart';
import 'package:resp_client/resp_commands.dart';
import 'package:resp_client/resp_server.dart';

/// Redis client service supporting distributed caching, TTL expiration,
/// and automatic in-memory fallback if Redis is unreachable.
class RedisService {
  RedisService({String? url}) : _overrideUrl = url;

  final String? _overrideUrl;
  RespCommandsTier2? _client;
  RespServerConnection? _subConnection;
  bool _isConnected = false;
  bool _isConnecting = false;
  bool _loggedMissingUrl = false;
  DateTime? _lastAttemptAt;
  static const Duration _retryCooldown = Duration(seconds: 60);
  final Map<String, List<void Function(String)>> _channelListeners = {};

  // In-memory fallback cache with TTL expiration
  final Map<String, _CacheEntry> _memoryCache = {};

  bool get isConnected => _isConnected;

  /// Connect to Redis instance (safe to call multiple times; backs off when unreachable)
  Future<void> connect() async {
    if (_isConnected || _isConnecting) return;

    final envRedisUrl = _overrideUrl ?? Platform.environment['REDIS_URL']?.trim();
    if (envRedisUrl == null || envRedisUrl.isEmpty) {
      if (!_loggedMissingUrl) {
        _loggedMissingUrl = true;
        print('ℹ️ REDIS_URL not configured — using in-memory cache & single-instance Socket.IO.');
      }
      return;
    }

    if (_lastAttemptAt != null &&
        DateTime.now().difference(_lastAttemptAt!) < _retryCooldown) {
      return;
    }

    _isConnecting = true;
    _lastAttemptAt = DateTime.now();
    try {
      final uri = Uri.parse(envRedisUrl);
      final host = uri.host.isNotEmpty ? uri.host : 'localhost';
      final port = uri.port != 0 ? uri.port : 6379;

      final connection = await connectSocket(
        host,
        port: port,
        timeout: const Duration(seconds: 3),
      );
      final respClient = RespClient(connection);
      _client = RespCommandsTier2(respClient);
      await _authenticate(uri, _client!.tier1.tier0);
      _isConnected = true;
      print('✅ Redis Client Connected ($host:$port)');
    } catch (e) {
      _isConnected = false;
      print('⚠️ Could not connect to Redis (falling back to in-memory store, retrying in 60s): $e');
    } finally {
      _isConnecting = false;
    }
  }

  /// Get value by key
  Future<String?> get(String key) async {
    if (_isConnected && _client != null) {
      try {
        final result = await _client!.get(key);
        return result?.toString();
      } catch (_) {
        // Fall through to in-memory on error
      }
    }

    final entry = _memoryCache[key];
    if (entry == null) return null;
    if (entry.isExpired) {
      _memoryCache.remove(key);
      return null;
    }
    return entry.value;
  }

  /// Get JSON parsed value
  Future<T?> getJson<T>(String key) async {
    final raw = await get(key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as T;
    } catch (_) {
      return null;
    }
  }

  /// Set value with optional TTL duration
  Future<void> set(String key, String value, {Duration? ttl}) async {
    if (_isConnected && _client != null) {
      try {
        if (ttl != null) {
          await _client!.set(key, value, expire: ExpireMode.time(ttl));
        } else {
          await _client!.set(key, value);
        }
        return;
      } catch (_) {
        // Fall through to in-memory on error
      }
    }

    _memoryCache[key] = _CacheEntry(
      value: value,
      expiresAt: ttl != null ? DateTime.now().add(ttl) : null,
    );
  }

  /// Set value with TTL in seconds
  Future<void> setEx(String key, String value, int seconds) async {
    await set(key, value, ttl: Duration(seconds: seconds));
  }

  /// Set JSON value with TTL in seconds
  Future<void> setExJson(String key, Object value, int seconds) async {
    await set(key, jsonEncode(value), ttl: Duration(seconds: seconds));
  }

  /// Returns remaining TTL in seconds (or 0 if expired/not found, -1 if no expiry)
  Future<int> ttl(String key) async {
    if (_isConnected && _client != null) {
      try {
        final raw = await _client!.tier1.tier0.execute(['TTL', key]);
        final parsed = _parseRespInt(raw);
        if (parsed != null) {
          return parsed >= 0 ? parsed : (parsed == -1 ? -1 : 0);
        }
      } catch (_) {}
    }
    final entry = _memoryCache[key];
    if (entry != null) {
      if (entry.expiresAt == null) return -1;
      final remainingMs = entry.expiresAt!.difference(DateTime.now()).inMilliseconds;
      return remainingMs > 0 ? (remainingMs / 1000).ceil() : 0;
    }
    return 0;
  }

  /// Atomically increments a counter for fixed-window rate limiting and returns
  /// the new count along with remaining TTL in seconds.
  /// Falls back to in-memory tracking if Redis is unavailable.
  Future<({int count, int ttlSeconds})> incrWithExpiry(
    String key,
    Duration window,
  ) async {
    final windowSeconds = window.inSeconds.clamp(1, 86400 * 30);

    if (_isConnected && _client != null) {
      try {
        final rawCount = await _client!.tier1.tier0.execute(['INCR', key]);
        final count = _parseRespInt(rawCount) ?? 1;
        int ttlSec;
        if (count == 1) {
          await _client!.tier1.tier0.execute(['EXPIRE', key, '$windowSeconds']);
          ttlSec = windowSeconds;
        } else {
          final rawTtl = await _client!.tier1.tier0.execute(['TTL', key]);
          ttlSec = _parseRespInt(rawTtl) ?? windowSeconds;
          if (ttlSec < 0) {
            await _client!.tier1.tier0.execute(['EXPIRE', key, '$windowSeconds']);
            ttlSec = windowSeconds;
          }
        }
        return (count: count, ttlSeconds: ttlSec);
      } catch (_) {
        // Fall through to in-memory fallback
      }
    }

    final now = DateTime.now();
    final existing = _memoryCache[key];
    if (existing == null || existing.isExpired) {
      _memoryCache[key] = _CacheEntry(
        value: '1',
        expiresAt: now.add(window),
      );
      return (count: 1, ttlSeconds: windowSeconds);
    }

    final nextCount = (int.tryParse(existing.value) ?? 0) + 1;
    final expiresAt = existing.expiresAt ?? now.add(window);
    _memoryCache[key] = _CacheEntry(
      value: '$nextCount',
      expiresAt: expiresAt,
    );
    final rem = (expiresAt.difference(now).inMilliseconds / 1000).ceil();
    return (count: nextCount, ttlSeconds: rem > 0 ? rem : 1);
  }

  /// Delete key
  Future<void> del(String key) async {
    if (_isConnected && _client != null) {
      try {
        await _client!.del([key]);
      } catch (_) {}
    }
    _memoryCache.remove(key);
  }

  /// Check if key exists
  Future<bool> exists(String key) async {
    if (_isConnected && _client != null) {
      try {
        final count = await _client!.exists([key]);
        return count > 0;
      } catch (_) {}
    }
    final entry = _memoryCache[key];
    if (entry == null) return false;
    if (entry.isExpired) {
      _memoryCache.remove(key);
      return false;
    }
    return true;
  }

  /// Publishes a message to a Redis Pub/Sub channel (no-op if disconnected).
  Future<void> publish(String channel, String message) async {
    if (!_isConnected || _client == null) return;
    try {
      await _client!.tier1.tier0.execute(['PUBLISH', channel, message]);
    } catch (_) {
      // Fail-open: never block requests or socket emits on Pub/Sub errors
    }
  }

  /// Subscribes to a Redis Pub/Sub channel using a dedicated TCP connection.
  /// Safe to call multiple times; silently falls back if Redis is unreachable.
  Future<void> subscribe(
    String channel,
    void Function(String message) onMessage,
  ) async {
    _channelListeners.putIfAbsent(channel, () => []).add(onMessage);

    if (_subConnection != null) {
      try {
        final subClient = RespClient(_subConnection!);
        await subClient.writeType(
          RespArray([const RespBulkString('SUBSCRIBE'), RespBulkString(channel)]),
        );
      } catch (_) {}
      return;
    }

    final envRedisUrl = _overrideUrl ?? Platform.environment['REDIS_URL']?.trim();
    if (envRedisUrl == null || envRedisUrl.isEmpty) {
      return;
    }

    try {
      final uri = Uri.parse(envRedisUrl);
      final host = uri.host.isNotEmpty ? uri.host : 'localhost';
      final port = uri.port != 0 ? uri.port : 6379;
      final conn = await connectSocket(
        host,
        port: port,
        timeout: const Duration(seconds: 3),
      );
      _subConnection = conn;
      final subClient = RespClient(conn);
      if (uri.userInfo.isNotEmpty) {
        final parts = uri.userInfo.split(':');
        final username = parts.length >= 2 ? Uri.decodeComponent(parts[0]) : '';
        final password = parts.length >= 2
            ? Uri.decodeComponent(parts.sublist(1).join(':'))
            : Uri.decodeComponent(parts[0]);
        if (password.isNotEmpty) {
          final authCmd = username.isNotEmpty
              ? [const RespBulkString('AUTH'), RespBulkString(username), RespBulkString(password)]
              : [const RespBulkString('AUTH'), RespBulkString(password)];
          await subClient.writeType(RespArray(authCmd));
        }
      }
      unawaited(
        subClient.writeType(
          RespArray([const RespBulkString('SUBSCRIBE'), RespBulkString(channel)]),
        ),
      );

      // Listen indefinitely for pushed Pub/Sub message arrays:
      // ['message', '<channel>', '<payload>']
      unawaited(() async {
        try {
          await for (final item in conn.inputStream) {
            final parsed = _tryDecodeRespArray(item);
            if (parsed != null && parsed.length >= 3 && parsed[0] == 'message') {
              final ch = parsed[1];
              final msg = parsed[2];
              final listeners = _channelListeners[ch];
              if (listeners != null) {
                for (final fn in List<void Function(String)>.from(listeners)) {
                  try {
                    fn(msg);
                  } catch (_) {}
                }
              }
            }
          }
        } catch (_) {
          _subConnection = null;
        }
      }());
      print('✅ Redis Pub/Sub subscribed to "$channel" ($host:$port)');
    } catch (e) {
      _subConnection = null;
      print('⚠️ Redis Pub/Sub unavailable for "$channel" (single-instance mode): $e');
    }
  }

  /// Authenticates against Redis if `userInfo` contains credentials.
  /// Supports both ACL (`AUTH <user> <pass>`) and legacy (`AUTH <pass>`).
  static Future<void> _authenticate(Uri uri, RespCommandsTier0 tier0) async {
    if (uri.userInfo.isEmpty) return;
    final parts = uri.userInfo.split(':');
    final username = parts.length >= 2 ? Uri.decodeComponent(parts[0]) : '';
    final password = parts.length >= 2
        ? Uri.decodeComponent(parts.sublist(1).join(':'))
        : Uri.decodeComponent(parts[0]);
    if (password.isEmpty) return;

    if (username.isNotEmpty) {
      await tier0.execute(['AUTH', username, password]);
    } else {
      await tier0.execute(['AUTH', password]);
    }
  }

  /// Decodes simple RESP array messages of bulk strings `["message", ch, payload]`.
  static List<String>? _tryDecodeRespArray(List<int> bytes) {
    try {
      final text = utf8.decode(bytes, allowMalformed: true);
      if (!text.startsWith('*')) return null;
      final lines = text.split('\r\n');
      final count = int.tryParse(lines[0].substring(1));
      if (count == null || count < 3) return null;
      final out = <String>[];
      var i = 1;
      while (i + 1 < lines.length && out.length < count) {
        if (lines[i].startsWith(r'$')) {
          out.add(lines[i + 1]);
          i += 2;
        } else {
          i++;
        }
      }
      return out.length == count ? out : null;
    } catch (_) {
      return null;
    }
  }

  /// Flush in-memory cache
  void clearMemoryCache() {
    _memoryCache.clear();
  }

  static int? _parseRespInt(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is RespInteger) return raw.payload;
    return int.tryParse(raw.toString());
  }

  static RedisService? _instance;
  static RedisService get instance => _instance ??= RedisService();
}

class _CacheEntry {
  _CacheEntry({required this.value, this.expiresAt});

  final String value;
  final DateTime? expiresAt;

  bool get isExpired => expiresAt != null && DateTime.now().isAfter(expiresAt!);
}
