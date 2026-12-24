import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';

/// Exact port of `GET /api/support/get-unread-count`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireRead(auth, 'support_chat');
  if (denied != null) return denied;

  try {
    final supportCol = MongoClient.instance.collection('supportchats');
    final count = await supportCol.count({
      'unreadCount': {r'$gt': 0},
    });

    return Response.json(
      body: {
        'message': 'Unread count fetched',
        'count': count,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
