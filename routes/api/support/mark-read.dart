import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/support/mark-read`.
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

    final userObjId = ModelHelpers.toObjectId(targetUserId);
    if (userObjId != null) {
      final col = MongoClient.instance.collection('supportchats');
      final chat = await col.findOne(where.eq('userId', userObjId));
      if (chat != null) {
        final role = auth.claims?.role ?? '';
        final isAdmin =
            role == 'superadmin' || role == 'subadmin' || role == 'admin';
        await col.updateOne(
          where.id(chat['_id'] as ObjectId),
          isAdmin
              ? modify.set('unreadCount', 0)
              : modify.set('userUnreadCount', 0),
        );
      }
    }

    return Response.json(
      body: {'message': 'Chat marked as read'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
