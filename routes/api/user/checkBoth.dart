import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/user/checkBoth` (`checkBothUser`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final email = body['email']?.toString().trim() ?? '';

    final users = await MongoClient.instance
        .collection('users')
        .find(where.eq('email', email).ne('isDeleted', true))
        .toList();

    if (users.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found'},
      );
    }

    final categories = users
        .map((u) => u['userCategory']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .toSet()
        .toList();

    return Response.json(
      body: {
        'message': 'User found',
        'userType': categories,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
