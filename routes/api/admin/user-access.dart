import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/admin/user-access`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireAssignPin(auth, 'user');
  if (denied != null) return denied;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final email = body['email']?.toString().trim() ?? '';
    final userCategory = body['userCategory']?.toString().trim() ?? '';

    if (email.isEmpty || userCategory.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'email and userCategory are required'},
      );
    }

    final col = MongoClient.instance.collection('users');
    final user = await col.findOne(
      where.eq('email', email).eq('userCategory', userCategory).ne('isDeleted', true),
    );
    if (user == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found'},
      );
    }

    await col.updateOne(
      where.id(user['_id'] as ObjectId),
      modify
          .set('isActive', true)
          .set('verified_by_admin', true)
          .set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      body: {'message': 'User access granted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
