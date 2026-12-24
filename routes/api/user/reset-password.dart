import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/security/crypto.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/user/reset-password`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final userId = body['userId']?.toString().trim() ?? '';
    final oldPassword = body['oldPassword']?.toString() ?? '';
    final newPassword = body['newPassword']?.toString() ?? '';

    if (userId.isEmpty || oldPassword.isEmpty || newPassword.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'userId, oldPassword, and newPassword are required'},
      );
    }

    final objId = ModelHelpers.toObjectId(userId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid userId'},
      );
    }

    final col = MongoClient.instance.collection('users');
    final user = await col.findOne(where.id(objId));
    if (user == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found'},
      );
    }

    final storedHash = user['password']?.toString() ?? '';
    final ok = await CryptoService.instance.verifyPassword(oldPassword, storedHash);
    if (!ok) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Incorrect old password'},
      );
    }

    final hashed = await CryptoService.instance.hashPassword(newPassword);
    final curVersion = (user['tokenVersion'] as num?)?.toInt() ?? 0;
    await col.updateOne(
      where.id(objId),
      modify
          .set('password', hashed)
          .set('tokenVersion', curVersion + 1)
          .set('updatedAt', DateTime.now().toUtc()),
    );
    await AuthMiddleware.invalidateUserCache(userId);

    return Response.json(
      body: {'message': 'Password reset successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
