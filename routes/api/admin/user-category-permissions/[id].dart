import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `PUT/DELETE /api/admin/user-category-permissions/:id`.
Future<Response> onRequest(RequestContext context, String id) async {
  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = PermissionMiddleware.requireSuperadmin(auth);
  if (denied != null) return denied;

  final objId = ModelHelpers.toObjectId(id);
  if (objId == null) {
    return Response.json(
      statusCode: HttpStatus.badRequest,
      body: {'message': 'Invalid permission ID'},
    );
  }

  final col = MongoClient.instance.collection('usercategorypermissions');

  if (context.request.method == HttpMethod.put) {
    try {
      final raw = await context.request.json();
      final body = raw is Map<String, dynamic>
          ? raw
          : Map<String, dynamic>.from(raw as Map);
      if (body['read'] is! List || body['write'] is! List) {
        return Response.json(
          statusCode: HttpStatus.badRequest,
          body: {'message': 'read and write must be arrays'},
        );
      }
      final existing = await col.findOne(where.id(objId));
      if (existing == null) {
        return Response.json(
          statusCode: HttpStatus.notFound,
          body: {'message': 'User category permission not found'},
        );
      }
      final updates = modify
          .set('updatedAt', DateTime.now().toUtc())
          .set('updatedBy', ModelHelpers.toObjectId(auth.claims!.userId));

      for (final k in [
        'displayName',
        'isHidden',
        'label',
        'read',
        'requiresAdminVerification',
        'verificationType',
        'write',
      ]) {
        if (body.containsKey(k)) {
          updates.set(k, body[k]);
        }
      }

      await col.updateOne(where.id(objId), updates);
      final updated = await col.findOne(where.id(objId));

      return Response.json(
        body: {
          'message': 'User category permission updated successfully',
          'data': _serialize(updated ?? existing),
        },
      );
    } catch (error) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'message': 'Internal server error', 'error': error.toString()},
      );
    }
  }

  if (context.request.method == HttpMethod.delete) {
    try {
      final existing = await col.findOne(where.id(objId));
      if (existing == null) {
        return Response.json(
          statusCode: HttpStatus.notFound,
          body: {'message': 'User category permission not found'},
        );
      }
      await col.deleteOne(where.id(objId));
      return Response.json(
        body: {'message': 'User category permission deleted successfully'},
      );
    } catch (error) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'message': 'Internal server error', 'error': error.toString()},
      );
    }
  }

  return Response(statusCode: HttpStatus.methodNotAllowed);
}

dynamic _serialize(dynamic v) {
  if (v is ObjectId) return v.toHexString();
  if (v is DateTime) return v.toUtc().toIso8601String();
  if (v is Map) {
    final out = <String, dynamic>{};
    v.forEach((k, val) => out[k.toString()] = _serialize(val));
    return out;
  }
  if (v is List) return v.map(_serialize).toList();
  return v;
}
