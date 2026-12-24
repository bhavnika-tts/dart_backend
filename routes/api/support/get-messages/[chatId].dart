import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/support/get-messages/:userId`.
/// Resolves by `userId` (primary, matching Node.js) with fallback to `chatId`.
Future<Response> onRequest(RequestContext context, String paramId) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final targetId = paramId.isNotEmpty ? paramId : auth.claims?.userId;
    if (targetId == null || targetId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'User ID is required'},
      );
    }

    final objId = ModelHelpers.toObjectId(targetId);
    if (objId == null) {
      return Response.json(
        body: {'data': <dynamic>[]},
      );
    }

    final mongo = MongoClient.instance;
    final chatsCol = mongo.collection('supportchats');
    final msgsCol = mongo.collection('supportmessages');

    // Match Node.js: lookup by userId first
    var chat = await chatsCol.findOne(where.eq('userId', objId));
    chat ??= await chatsCol.findOne(where.id(objId));

    if (chat == null) {
      return Response.json(
        body: {'data': <dynamic>[]},
      );
    }

    final chatObjId = chat['_id'] as ObjectId;
    final rawMsgs = await msgsCol
        .find(where.eq('chatId', chatObjId).sortBy('createdAt'))
        .toList();

    final messages = await Future.wait(
      rawMsgs.map(SupportChatHelper.populateMessage),
    );

    final role = auth.claims?.role ?? '';
    final isAdmin =
        role == 'superadmin' || role == 'subadmin' || role == 'admin';

    if (isAdmin) {
      if (((chat['unreadCount'] as num?)?.toInt() ?? 0) > 0) {
        await chatsCol.updateOne(
          where.id(chatObjId),
          modify.set('unreadCount', 0),
        );
      }
    } else {
      if (((chat['userUnreadCount'] as num?)?.toInt() ?? 0) > 0) {
        await chatsCol.updateOne(
          where.id(chatObjId),
          modify.set('userUnreadCount', 0),
        );
      }
    }

    return Response.json(
      body: {
        'message': 'Messages fetched successfully',
        'data': messages,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
