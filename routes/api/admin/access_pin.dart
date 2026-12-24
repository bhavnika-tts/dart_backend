import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/admin/access_pin`.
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
    final code = body['code']?.toString().trim() ?? '';

    if (email.isEmpty || userCategory.isEmpty || code.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'email, userCategory, and code are required'},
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
          .set('pin', code)
          .set('isPinVerified', false)
          .set('assignedByAdmin', ModelHelpers.toObjectId(auth.claims!.userId))
          .set('updatedAt', DateTime.now().toUtc()),
    );

    final uid = ModelHelpers.idToString(user['_id']);
    if (uid != null) await AuthMiddleware.invalidateUserCache(uid);

    return Response.json(
      body: {'message': 'Access PIN assigned successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
