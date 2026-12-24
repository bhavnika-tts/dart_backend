import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/user_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `PUT /api/user/update-device-token`.
/// Accepts `{ deviceToken, userId? }`, returns `200`, `400`, `404`, or `500`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.put) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final deviceToken = body['deviceToken']?.toString().trim() ?? '';
    final bodyUserId = body['userId']?.toString().trim();
    final targetUserId = (bodyUserId != null && bodyUserId.isNotEmpty)
        ? bodyUserId
        : auth.claims!.userId;

    if (deviceToken.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Device token is required.'},
      );
    }

    final userObjId = ModelHelpers.toObjectId(targetUserId);
    if (userObjId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid userId.'},
      );
    }

    final existing = await MongoClient.instance
        .collection('users')
        .findOne(where.id(userObjId));
    if (existing == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found.'},
      );
    }

    await UserService.instance.updateDeviceToken(targetUserId, deviceToken);

    return Response.json(
      body: {'message': 'Device token updated successfully.'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {
        'message': 'Failed to update device token',
        'error': error.toString(),
      },
    );
  }
}
