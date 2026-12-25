import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/services/chat_service.dart';

/// Exact port of `PUT /api/chat/update-message-status`.
/// Matches Node.js: accepts `{ conversationId }`, returns `{ status: 200, message, data }`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.put) {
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

    final conversationId = body['conversationId']?.toString().trim() ??
        body['chatId']?.toString().trim() ??
        '';
    final bodyUserId = body['userId']?.toString().trim();
    final userId = (bodyUserId != null && bodyUserId.isNotEmpty)
        ? bodyUserId
        : auth.claims!.userId;

    if (conversationId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.ok,
        body: {
          'message': 'No unread messages to update',
          'status': 200,
          'data': <dynamic>[],
        },
      );
    }

    await ChatService.instance.updateAllMessagesStatus(conversationId, userId);

    return Response.json(
      statusCode: HttpStatus.ok,
      body: {
        'message': 'Message status updated to read',
        'status': 200,
        'data': <dynamic>[],
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to update message status', 'status': 500},
    );
  }
}
