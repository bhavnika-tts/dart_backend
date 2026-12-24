import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `DELETE /api/chat/delete-message/:messageId`.
/// Reads `userId` from body (with auth/query fallback), returns `200`/`403`/`404`/`500`.
Future<Response> onRequest(RequestContext context, String messageId) async {
  if (context.request.method != HttpMethod.delete) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    var bodyUserId = '';
    try {
      final raw = await context.request.json();
      if (raw is Map) bodyUserId = raw['userId']?.toString().trim() ?? '';
    } catch (_) {}

    final qUserId = context.request.uri.queryParameters['userId']?.trim() ?? '';
    final userId = bodyUserId.isNotEmpty
        ? bodyUserId
        : (qUserId.isNotEmpty ? qUserId : auth.claims!.userId);

    final msgObjId = ModelHelpers.toObjectId(messageId);
    if (msgObjId == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Message not found'},
      );
    }

    final col = MongoClient.instance.collection('chats');
    final msg = await col.findOne(where.id(msgObjId));
    if (msg == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Message not found'},
      );
    }

    final role = auth.claims!.role;
    final isAdmin = role == 'superadmin' || role == 'subadmin';
    final senderIdStr = ModelHelpers.idToString(msg['senderId']) ?? '';
    if (!isAdmin && senderIdStr.isNotEmpty && senderIdStr != userId) {
      return Response.json(
        statusCode: HttpStatus.forbidden,
        body: {'status': 403, 'message': 'You can only delete your own messages'},
      );
    }

    await col.updateOne(
      where.id(msgObjId),
      modify.set('isDeleted', true).set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      statusCode: HttpStatus.ok,
      body: {'status': 200, 'message': 'Message deleted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'status': 500, 'message': 'Failed to delete message'},
    );
  }
}
