import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `DELETE /api/chat/delete-conversation/:conversationId`.
/// Reads `userId` from body (with auth/query fallback), returns `200`/`403`/`404`/`500`.
Future<Response> onRequest(RequestContext context, String conversationId) async {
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

    final convObjId = ModelHelpers.toObjectId(conversationId);
    if (convObjId == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Conversation not found'},
      );
    }

    final col = MongoClient.instance.collection('conversations');
    final conv = await col.findOne(where.id(convObjId));
    if (conv == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Conversation not found'},
      );
    }

    final role = auth.claims!.role;
    final isAdmin = role == 'superadmin' || role == 'subadmin';
    final userObjId = ModelHelpers.toObjectId(userId);
    final members = <String>{
      ModelHelpers.idToString(conv['senderId']) ?? '',
      ModelHelpers.idToString(conv['receiverId']) ?? '',
      if (conv['users'] is List)
        ...(conv['users'] as List).map((e) => ModelHelpers.idToString(e) ?? ''),
    }..remove('');
    if (!isAdmin && members.isNotEmpty && !members.contains(userId)) {
      return Response.json(
        statusCode: HttpStatus.forbidden,
        body: {'status': 403, 'message': 'Access denied'},
      );
    }

    if (userObjId != null) {
      await col.updateOne(
        where.id(convObjId),
        modify.addToSet('deletedBy', userObjId),
      );
    }

    return Response.json(
      statusCode: HttpStatus.ok,
      body: {'status': 200, 'message': 'Conversation deleted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'status': 500, 'message': 'Failed to delete conversation'},
    );
  }
}
