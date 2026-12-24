import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/config/env.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';
import 'package:dart_frog_backend/core/security/jwt_service.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_jsonwebtoken/dart_jsonwebtoken.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Result returned by `AuthMiddleware.authenticate` / `AuthMiddleware.authenticateAdmin`.
class AuthResult {
  const AuthResult.ok({
    required this.claims,
    required this.doc,
  }) : errorResponse = null;

  const AuthResult.fail(Response response)
      : claims = null,
        doc = null,
        errorResponse = response;

  final UserAuth? claims;
  final Map<String, dynamic>? doc;
  final Response? errorResponse;

  bool get isOk => errorResponse == null;
}

/// Exact Dart Frog port of `new_backend/auth/middle.js`.
///
/// Enforces:
/// - Bearer token presence & JWT verification
/// - `tokenVersion` check (`401 TOKEN_EXPIRED`)
/// - `sessionToken` check with Redis cache + stale-cache DB re-fetch (`401 SESSION_INVALID`, skipped on `/logout`)
/// - `isDeleted` check (`403 ACCOUNT_DELETED`)
/// - `isActive` check (`423 ACCOUNT_LOCKED`)
/// - Exact Node.js `{ "error": "...", "code": "..." }` JSON envelope
class AuthMiddleware {
  static const int _userCacheTtlSeconds = 60;

  /// Port of `authenticate` (allows both users and admins).
  static Future<AuthResult> authenticate(RequestContext context) async {
    try {
      final tokenHeader = context.request.headers['authorization'];
      if (tokenHeader == null || !tokenHeader.startsWith('Bearer ')) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.unauthorized,
            body: {'error': 'Invalid or missing Authorization token.'},
          ),
        );
      }

      final tokenWithoutBearer = tokenHeader.substring(7).trim();
      final secretKey = EnvConfig.instance.jwtSecret;
      if (secretKey.isEmpty) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.internalServerError,
            body: {'error': 'Server error: Missing secret key.'},
          ),
        );
      }

      final jwt = JWT.verify(tokenWithoutBearer, SecretKey(secretKey));
      final payload = jwt.payload is Map
          ? Map<String, dynamic>.from(jwt.payload as Map)
          : <String, dynamic>{};

      final id = payload['id']?.toString() ?? payload['_id']?.toString();
      final role = payload['role']?.toString();
      if (id == null || id.isEmpty || role == null || role.isEmpty) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.unauthorized,
            body: {'error': 'Invalid token data.'},
          ),
        );
      }

      final claims = UserAuth.fromJwtPayload(payload);
      final mongo = MongoClient.instance;
      if (!mongo.isConnected) await mongo.connect();

      if (role == 'superadmin' || role == 'subadmin') {
        final adminObjId = ModelHelpers.toObjectId(id);
        final admin = adminObjId == null
            ? null
            : await mongo.collection('admins').findOne(where.id(adminObjId));
        if (admin == null) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.unauthorized,
              body: {'error': 'Admin not found.'},
            ),
          );
        }

        final dbTokenVersion = _asInt(admin['tokenVersion']) ?? 0;
        if (claims.tokenVersion != null && dbTokenVersion != claims.tokenVersion) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.unauthorized,
              body: {
                'code': 'TOKEN_EXPIRED',
                'error': 'Password has been changed. Please log in again.',
              },
            ),
          );
        }

        return AuthResult.ok(claims: claims, doc: admin);
      }

      if (role == 'user') {
        final userObjId = ModelHelpers.toObjectId(id);
        if (userObjId == null) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.unauthorized,
              body: {'error': 'User not authenticated.'},
            ),
          );
        }

        final cacheKey = 'user_doc:$id';
        final redis = RedisService.instance;
        final usersCol = mongo.collection('users');

        var user = await _getCachedUser(redis, cacheKey);
        if (user == null) {
          user = await usersCol.findOne(where.id(userObjId));
          if (user != null) {
            await _cacheUser(redis, cacheKey, user);
          }
        }

        if (user == null) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.unauthorized,
              body: {'error': 'User not authenticated.'},
            ),
          );
        }

        // Skip sessionToken check on logout route (matching Node.js middle.js)
        final reqPath = context.request.uri.path;
        final isLogoutRoute = reqPath == '/logout' || reqPath.endsWith('/logout');
        if (!isLogoutRoute &&
            claims.sessionToken != null &&
            claims.sessionToken!.isNotEmpty &&
            user['sessionToken']?.toString() != claims.sessionToken) {
          // Stale cache fallback: re-fetch fresh doc directly from MongoDB
          final freshUser = await usersCol.findOne(where.id(userObjId));
          if (freshUser == null ||
              freshUser['sessionToken']?.toString() != claims.sessionToken) {
            await redis.del(cacheKey);
            return AuthResult.fail(
              Response.json(
                statusCode: HttpStatus.unauthorized,
                body: {
                  'code': 'SESSION_INVALID',
                  'error':
                      'This account is logged in on another device. Please log in again.',
                },
              ),
            );
          }
          await _cacheUser(redis, cacheKey, freshUser);
          user = freshUser;
        }

        final dbTokenVersion = _asInt(user['tokenVersion']) ?? 0;
        if (claims.tokenVersion != null && dbTokenVersion != claims.tokenVersion) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.unauthorized,
              body: {
                'code': 'TOKEN_EXPIRED',
                'error': 'Password has been changed. Please log in again.',
              },
            ),
          );
        }

        if (user['isDeleted'] == true) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.forbidden,
              body: {
                'code': 'ACCOUNT_DELETED',
                'error': 'User account is deleted.',
              },
            ),
          );
        }

        if (user['isActive'] == false) {
          return AuthResult.fail(
            Response.json(
              statusCode: HttpStatus.locked,
              body: {
                'code': 'ACCOUNT_LOCKED',
                'error': 'User account is not active.',
              },
            ),
          );
        }

        return AuthResult.ok(claims: claims, doc: user);
      }

      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.forbidden,
          body: {'error': 'Invalid role.'},
        ),
      );
    } on JWTExpiredException {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication failed. Please try again.'},
        ),
      );
    } on JWTException {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication failed. Please try again.'},
        ),
      );
    } catch (_) {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.internalServerError,
          body: {'error': 'Internal server error during authentication.'},
        ),
      );
    }
  }

  /// Port of `authenticateUser` (alias of `authenticate` in Node.js).
  static Future<AuthResult> authenticateUser(RequestContext context) =>
      authenticate(context);

  /// Port of `authenticateAdmin` from `new_backend/auth/middle.js`.
  static Future<AuthResult> authenticateAdmin(RequestContext context) async {
    try {
      final tokenHeader = context.request.headers['authorization'];
      if (tokenHeader == null || !tokenHeader.startsWith('Bearer ')) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.badRequest,
            body: {'error': 'Missing Authorization token'},
          ),
        );
      }

      final tokenWithoutBearer = tokenHeader.substring(7).trim();
      final secretKey = EnvConfig.instance.jwtSecret;
      final jwt = JWT.verify(tokenWithoutBearer, SecretKey(secretKey));
      final payload = jwt.payload is Map
          ? Map<String, dynamic>.from(jwt.payload as Map)
          : <String, dynamic>{};

      final id = payload['id']?.toString() ?? payload['_id']?.toString();
      final role = payload['role']?.toString();

      if (id == null ||
          id.isEmpty ||
          (role != 'superadmin' && role != 'subadmin')) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.forbidden,
            body: {'error': 'Access denied. Admin only.'},
          ),
        );
      }

      final claims = UserAuth.fromJwtPayload(payload);
      final mongo = MongoClient.instance;
      if (!mongo.isConnected) await mongo.connect();

      final adminObjId = ModelHelpers.toObjectId(id);
      final admin = adminObjId == null
          ? null
          : await mongo.collection('admins').findOne(where.id(adminObjId));
      if (admin == null) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.unauthorized,
            body: {'error': 'Admin not found'},
          ),
        );
      }

      final dbTokenVersion = _asInt(admin['tokenVersion']) ?? 0;
      if (claims.tokenVersion != null && dbTokenVersion != claims.tokenVersion) {
        return AuthResult.fail(
          Response.json(
            statusCode: HttpStatus.unauthorized,
            body: {
              'code': 'TOKEN_EXPIRED',
              'error': 'Password has been changed. Please log in again.',
            },
          ),
        );
      }

      return AuthResult.ok(claims: claims, doc: admin);
    } on JWTExpiredException {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication failed.'},
        ),
      );
    } on JWTException {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication failed.'},
        ),
      );
    } catch (_) {
      return AuthResult.fail(
        Response.json(
          statusCode: HttpStatus.internalServerError,
          body: {'error': 'Internal server error during authentication.'},
        ),
      );
    }
  }

  /// Invalidate cached user document (call on login/logout/password-change/update).
  static Future<void> invalidateUserCache(String userId) async {
    await RedisService.instance.del('user_doc:$userId');
  }

  static Future<Map<String, dynamic>?> _getCachedUser(
    RedisService redis,
    String key,
  ) async {
    try {
      final cached = await redis.getJson<Map<String, dynamic>>(key);
      return cached;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _cacheUser(
    RedisService redis,
    String key,
    Map<String, dynamic> user,
  ) async {
    try {
      final safe = <String, dynamic>{
        '_id': ModelHelpers.idToString(user['_id']),
        'role': user['role']?.toString(),
        'sessionToken': user['sessionToken']?.toString(),
        'tokenVersion': _asInt(user['tokenVersion']) ?? 0,
        'isDeleted': user['isDeleted'] == true,
        'isActive': user['isActive'] != false,
        'userCategory': user['userCategory']?.toString(),
        'userCategoryId': ModelHelpers.idToString(user['userCategoryId']),
        'email': user['email']?.toString(),
        'phone': user['phone']?.toString(),
        'assignedByAdmin': ModelHelpers.idToString(user['assignedByAdmin']),
      };
      await redis.setExJson(key, safe, _userCacheTtlSeconds);
    } catch (_) {
      // Cache write failure is non-fatal
    }
  }

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }
}
