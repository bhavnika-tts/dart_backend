import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact Dart Frog port of `new_backend/auth/permission_middleware.js`.
///
/// All methods return `null` when authorized, or a ready-to-return `Response`
/// matching Node.js status codes and `{ "error": "..." }` payloads when denied.
class PermissionMiddleware {
  /// Port of `requireSuperadmin`.
  static Response? requireSuperadmin(AuthResult auth) {
    final claims = auth.claims;
    if (claims == null) {
      return Response.json(
        statusCode: HttpStatus.unauthorized,
        body: {'error': 'Authentication required'},
      );
    }
    if (claims.role != 'superadmin') {
      return Response.json(
        statusCode: HttpStatus.forbidden,
        body: {'error': 'Access denied. Superadmin only.'},
      );
    }
    return null;
  }

  /// Port of `requireRead(module)`.
  static Future<Response?> requireRead(AuthResult auth, String module) async {
    try {
      final claims = auth.claims;
      if (claims == null) {
        return Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication required'},
        );
      }
      if (claims.role == 'superadmin') return null;

      final perm = await _getModulePermission(claims.userId, module);
      if (perm == null) {
        return permDeniedNoDoc();
      }
      final canRead = perm['read'] == true || perm['write'] == true;
      if (!canRead) {
        return Response.json(
          statusCode: HttpStatus.forbidden,
          body: {'error': 'No read access to $module'},
        );
      }
      return null;
    } catch (_) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'error': 'Permission check failed'},
      );
    }
  }

  /// Port of `requireWrite(module)`.
  static Future<Response?> requireWrite(AuthResult auth, String module) async {
    try {
      final claims = auth.claims;
      if (claims == null) {
        return Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication required'},
        );
      }
      if (claims.role == 'superadmin') return null;

      final perm = await _getModulePermission(claims.userId, module);
      if (perm == null) {
        return permDeniedNoDoc();
      }
      if (perm['write'] != true) {
        return Response.json(
          statusCode: HttpStatus.forbidden,
          body: {'error': 'No write access to $module'},
        );
      }
      return null;
    } catch (_) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'error': 'Permission check failed'},
      );
    }
  }

  /// Port of `requireAssignPin(module)`.
  static Future<Response?> requireAssignPin(
    AuthResult auth,
    String module,
  ) async {
    try {
      final claims = auth.claims;
      if (claims == null) {
        return Response.json(
          statusCode: HttpStatus.unauthorized,
          body: {'error': 'Authentication required'},
        );
      }
      if (claims.role == 'superadmin') return null;

      final perm = await _getModulePermission(claims.userId, module);
      if (perm == null) {
        return permDeniedNoDoc();
      }
      if (perm['write'] == true || perm['assign_pin'] == true) {
        return null;
      }
      return Response.json(
        statusCode: HttpStatus.forbidden,
        body: {'error': 'No assign pin access to $module'},
      );
    } catch (_) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'error': 'Permission check failed'},
      );
    }
  }

  static Response permDeniedNoDoc() => Response.json(
        statusCode: HttpStatus.forbidden,
        body: {'error': 'No permissions found'},
      );

  static Future<Map<String, dynamic>?> _getModulePermission(
    String adminId,
    String module,
  ) async {
    final adminObjId = ModelHelpers.toObjectId(adminId);
    if (adminObjId == null) return null;

    final mongo = MongoClient.instance;
    if (!mongo.isConnected) await mongo.connect();

    final doc = await mongo
        .collection('adminpermissions')
        .findOne(where.eq('adminId', adminObjId));
    if (doc == null) return null;

    final perms = doc['permissions'];
    if (perms is! Map) return <String, dynamic>{};
    final modulePerm = perms[module];
    if (modulePerm is Map) {
      return Map<String, dynamic>.from(modulePerm);
    }
    return <String, dynamic>{};
  }
}
