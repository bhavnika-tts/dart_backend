import 'dart:io';
import 'dart:math';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/admin/access_otp`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireAssignPin(auth, 'user');
  if (denied != null) return denied;

  try {
    final queryUserId = context.request.uri.queryParameters['userId']?.trim();
    var email = '';
    var userCategory = '';
    try {
      final raw = await context.request.json();
      if (raw is Map) {
        email = raw['email']?.toString().trim() ?? '';
        userCategory = raw['userCategory']?.toString().trim() ?? '';
      }
    } catch (_) {}

    final col = MongoClient.instance.collection('users');
    Map<String, dynamic>? user;
    if (queryUserId != null && queryUserId.isNotEmpty) {
      final objId = ModelHelpers.toObjectId(queryUserId);
      if (objId != null) user = await col.findOne(where.id(objId));
    } else if (email.isNotEmpty && userCategory.isNotEmpty) {
      user = await col.findOne(
        where.eq('email', email).eq('userCategory', userCategory).ne('isDeleted', true),
      );
    } else {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'userId or email and userCategory are required'},
      );
    }

    if (user == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found'},
      );
    }

    final otp = (100000 + Random.secure().nextInt(900000)).toString();
    final expiresAt = DateTime.now().toUtc().add(const Duration(minutes: 10));
    await col.updateOne(
      where.id(user['_id'] as ObjectId),
      modify
          .set('otp', otp)
          .set('otpExpiresAt', expiresAt)
          .set('otpRequestPending', false)
          .set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      body: {'message': 'OTP sent successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
