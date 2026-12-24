import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/socket_service.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `PUT /api/support/update-status`.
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
    final status = body['status']?.toString().trim() ?? '';

    const validStatuses = ['open', 'in_progress', 'resolved', 'closed'];
    if (!validStatuses.contains(status)) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid status value'},
      );
    }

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

    final updates = modify
        .set('status', status)
        .set('updatedAt', DateTime.now().toUtc());
    if (status == 'resolved' || status == 'closed') {
      updates.set('unreadCount', 0);
    }
    await chatsCol.updateOne(where.id(chatObjId), updates);

    final updated = await chatsCol.findOne(where.id(chatObjId));
    final serialized = SupportChatHelper.serialize(updated ?? chat);
    final userIdStr = ModelHelpers.idToString(chat['userId']) ?? '';

    final eventPayload = {
      'chatId': chatObjId.toHexString(),
      'status': status,
    };
    SocketService.instance.emitToRoom(
      'user-$userIdStr',
      'support_ticket_status_change',
      eventPayload,
    );
    SocketService.instance.emitToRoom(
      'admin-support',
      'support_ticket_status_change',
      eventPayload,
    );

    return Response.json(
      body: {
        'message': 'Ticket status updated successfully',
        'data': serialized,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
