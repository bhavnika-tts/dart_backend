import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `DELETE /api/feedback/admin/:id` (and `/api/feature-request/admin/:id`).
Future<Response> onRequest(RequestContext context, String id) async {
  if (context.request.method != HttpMethod.delete) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final objId = ModelHelpers.toObjectId(id);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'success': false, 'message': 'Invalid feature request ID'},
      );
    }

    final col = MongoClient.instance.collection('featurerequests');
    final existing = await col.findOne(where.id(objId));
    if (existing == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'status': 'fail', 'message': 'Feature request not found'},
      );
    }

    await col.deleteOne(where.id(objId));
    return Response.json(
      body: {
        'success': true,
        'message': 'Feature request deleted successfully',
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'success': false, 'message': 'Internal server error'},
    );
  }
}
