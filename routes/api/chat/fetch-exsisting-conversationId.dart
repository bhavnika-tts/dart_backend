import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/services/chat_service.dart';

/// Exact port of `POST /api/chat/fetch-exsisting-conversationId`.
/// Accepts `{ productId, productUserId, userId }` (with legacy `senderId`/`receiverId` fallback).
/// Returns `{ "message": "...", "ID": "<conversationId>" }`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);

    final bodyUserId =
        body['userId']?.toString().trim() ?? body['senderId']?.toString().trim();
    final senderId = (bodyUserId != null && bodyUserId.isNotEmpty)
        ? bodyUserId
        : auth.claims!.userId;
    final receiverId = body['productUserId']?.toString().trim() ??
        body['receiverId']?.toString().trim() ??
        '';
    final productId = body['productId']?.toString().trim();

    if (senderId.isEmpty || receiverId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {
          'message': 'userId, productUserId, and productId are required',
          'status': 400,
        },
      );
    }

    final conv = await ChatService.instance.fetchConversationId(
      senderId: senderId,
      receiverId: receiverId,
      productId: productId,
    );

    return Response.json(
      statusCode: HttpStatus.ok,
      body: {
        'message': 'Conversation fetched successfully',
        'ID': conv.id,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to fetch conversation ID', 'error': error.toString()},
    );
  }
}
