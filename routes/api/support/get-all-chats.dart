import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/support/get-all-chats`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireRead(auth, 'support_chat');
  if (denied != null) return denied;

  try {
    final chatsCol = MongoClient.instance.collection('supportchats');
    final rawChats = await chatsCol
        .find(where.sortBy('updatedAt', descending: true))
        .toList();

    final chats = await Future.wait(
      rawChats.map(
        (c) => SupportChatHelper.populateChat(
          c,
          includeUser: true,
        ),
      ),
    );

    return Response.json(
      body: {
        'message': 'All support chats fetched',
        'data': chats,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
