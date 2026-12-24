import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/user/report_chat` (`reportChat`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final conversationId = body['conversationId']?.toString().trim() ?? '';
    final reportedUser = body['reportedUser']?.toString().trim() ?? '';
    final reportedBy =
        body['reportedBy']?.toString().trim() ?? auth.claims!.userId;
    final description = body['description']?.toString() ?? '';
    final message = body['message']?.toString() ?? '';
    final image = body['image']?.toString();

    if (conversationId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'conversationId is required'},
      );
    }

    final now = DateTime.now().toUtc();
    await MongoClient.instance.collection('chatreports').insertOne({
      '_id': ObjectId(),
      'conversationId':
          ModelHelpers.toObjectId(conversationId) ?? conversationId,
      'reportedBy': ModelHelpers.toObjectId(reportedBy) ?? reportedBy,
      'reportedUser': ModelHelpers.toObjectId(reportedUser) ?? reportedUser,
      'description': description,
      'message': message,
      if (image != null) 'image': image,
      'status': 'pending',
      'createdAt': now,
      'updatedAt': now,
    });

    return Response.json(
      body: {'message': 'Chat reported successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
