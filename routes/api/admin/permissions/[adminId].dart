import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/repositories/admin_repository.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET/PUT /api/admin/permissions/:adminId`.
Future<Response> onRequest(RequestContext context, String adminId) async {
  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final repo = AdminRepository.instance;

  if (context.request.method == HttpMethod.get) {
    final perms = await repo.getAdminPermissions(adminId);
    return Response.json(
      body: {
        'success': true,
        'permissions':
            perms?.permissions.map((k, v) => MapEntry(k, v.toMap())) ?? {},
      },
    );
  }

  if (context.request.method == HttpMethod.put) {
    final denied = PermissionMiddleware.requireSuperadmin(auth);
    if (denied != null) return denied;

    try {
      final adminObjId = ModelHelpers.toObjectId(adminId);
      if (adminObjId == null) {
        return Response.json(
          statusCode: HttpStatus.badRequest,
          body: {'message': 'Invalid adminId'},
        );
      }

      final raw = await context.request.json();
      final body = raw is Map<String, dynamic>
          ? raw
          : Map<String, dynamic>.from(raw as Map);
      if (body['permissions'] is! Map) {
        return Response.json(
          statusCode: HttpStatus.badRequest,
          body: {'message': 'Permissions are required'},
        );
      }

      final adminExists = await MongoClient.instance
          .collection('admins')
          .findOne(where.id(adminObjId));
      if (adminExists == null) {
        return Response.json(
          statusCode: HttpStatus.notFound,
          body: {'message': 'Subadmin not found'},
        );
      }

      final permsData = Map<String, dynamic>.from(body['permissions'] as Map);

      final updated = await repo.updateAdminPermissions(adminId, permsData);

      if (body.containsKey('assigned_access_codes')) {
        await MongoClient.instance.collection('adminpermissions').updateOne(
              where.eq('adminId', adminObjId),
              modify
                  .set('assigned_access_codes', body['assigned_access_codes'])
                  .set('updatedAt', DateTime.now().toUtc()),
            );
      }

      return Response.json(
        body: {
          'success': true,
          'message': 'Permissions updated',
          'permissions':
              updated.permissions.map((k, v) => MapEntry(k, v.toMap())),
        },
      );
    } catch (e) {
      return Response.json(
        statusCode: HttpStatus.internalServerError,
        body: {'message': 'Failed to update permissions', 'error': e.toString()},
      );
    }
  }

  return Response(statusCode: HttpStatus.methodNotAllowed);
}
