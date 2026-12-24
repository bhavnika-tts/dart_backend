import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/socket_service.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `PUT /api/support/assign-ticket`.
/// Accepts `{ chatId, assignedTo }`, returns `{ message, data }`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.put) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireWrite(auth, 'support_chat');
  if (denied != null) return denied;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final chatId = body['chatId']?.toString().trim() ?? '';
    final assignedToRaw =
        body['assignedTo']?.toString().trim() ?? body['assignedAdminId']?.toString().trim();

    final chatObjId = ModelHelpers.toObjectId(chatId);
    if (chatObjId == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Support chat not found'},
      );
    }

    final chatsCol = MongoClient.instance.collection('supportchats');
    final chat = await chatsCol.findOne(where.id(chatObjId));
    if (chat == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Support chat not found'},
      );
    }

    final assignedObjId = (assignedToRaw != null && assignedToRaw.isNotEmpty)
        ? ModelHelpers.toObjectId(assignedToRaw)
        : null;

    final updates = modify
        .set('assignedTo', assignedObjId)
        .set('updatedAt', DateTime.now().toUtc());
    if (assignedObjId != null && chat['status']?.toString() == 'open') {
      updates.set('status', 'in_progress');
    }

    await chatsCol.updateOne(where.id(chatObjId), updates);
    final updated = await chatsCol.findOne(where.id(chatObjId));
    final populated = await SupportChatHelper.populateChat(
      updated ?? chat,
      includeLastMessage: false,
    );

    SocketService.instance.emitToRoom('admin-support', 'ticket_assigned', {
      'chatId': chatObjId.toHexString(),
      'assignedTo': populated['assignedTo'],
      'status': populated['status'],
    });

    return Response.json(
      body: {
        'message': 'Ticket assigned successfully',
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
