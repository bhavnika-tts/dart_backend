import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/support/create-get-chat`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    var body = <String, dynamic>{};
    try {
      final raw = await context.request.json();
      if (raw is Map) body = Map<String, dynamic>.from(raw);
    } catch (_) {}

    final targetUserId = (auth.claims?.userId.isNotEmpty ?? false)
        ? auth.claims!.userId
        : body['userId']?.toString().trim();

    if (targetUserId == null || targetUserId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'User ID is required'},
      );
    }

    final userObjId = ModelHelpers.toObjectId(targetUserId);
    if (userObjId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'User ID is required'},
      );
    }

    final col = MongoClient.instance.collection('supportchats');
    var chat = await col.findOne(where.eq('userId', userObjId));
    if (chat == null) {
      final now = DateTime.now().toUtc();
      final doc = <String, dynamic>{
        '_id': ObjectId(),
        'userId': userObjId,
        'status': 'open',
        'unreadCount': 0,
        'userUnreadCount': 0,
        'createdAt': now,
        'updatedAt': now,
      };
      await col.insertOne(doc);
      chat = doc;
    }

    final populated = await SupportChatHelper.populateChat(chat);
    return Response.json(
      body: {
        'message': 'Chat fetched successfully',
        'data': populated,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
