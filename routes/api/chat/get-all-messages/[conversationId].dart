import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/chat_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/chat/get-all-messages/:conversationId`.
/// Supports query params: `afterTimestamp`, `limit`, `page`.
/// Returns `{ "status": 200, "message": "...", "data": [...] }`.
Future<Response> onRequest(RequestContext context, String conversationId) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final convObjId = ModelHelpers.toObjectId(conversationId);
    if (convObjId == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'status': 404, 'message': 'Conversation not found'},
      );
    }

    final conv = await MongoClient.instance
        .collection('conversations')
        .findOne(where.id(convObjId));
    if (conv == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'status': 404, 'message': 'Conversation not found'},
      );
    }

    final userId = auth.claims!.userId;
    final role = auth.claims!.role;
    final isAdmin = role == 'superadmin' || role == 'subadmin';
    final members = <String>{
      ModelHelpers.idToString(conv['senderId']) ?? '',
      ModelHelpers.idToString(conv['receiverId']) ?? '',
      if (conv['users'] is List)
        ...(conv['users'] as List).map((e) => ModelHelpers.idToString(e) ?? ''),
    }..remove('');
    if (!isAdmin && members.isNotEmpty && !members.contains(userId)) {
      return Response.json(
        statusCode: HttpStatus.forbidden,
        body: {
          'status': 403,
          'denied': true,
          'message': 'Access denied to this conversation.',
        },
      );
    }

    final query = context.request.uri.queryParameters;
    final afterTs = query['afterTimestamp']?.trim();
    final page = (int.tryParse(query['page'] ?? '1') ?? 1).clamp(1, 100000);
    final limit = (int.tryParse(query['limit'] ?? '50') ?? 50).clamp(1, 200);

    var messages =
        await ChatService.instance.getAllMessages(conversationId, userId: userId);

    if (afterTs != null && afterTs.isNotEmpty) {
      final afterDt = DateTime.tryParse(afterTs);
      if (afterDt != null) {
        messages = messages.where((m) {
          final created = DateTime.tryParse(m['createdAt']?.toString() ?? '');
          return created != null && created.isAfter(afterDt);
        }).toList();
      }
    }

    final start = ((page - 1) * limit).clamp(0, messages.length);
    final end = (start + limit).clamp(0, messages.length);
    final paged = messages.sublist(start, end);

    return Response.json(
      statusCode: HttpStatus.ok,
      body: {
        'status': 200,
        'message': 'Messages fetched successfully',
        'data': paged,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'status': 500, 'message': 'Failed to fetch messages'},
    );
  }
}
