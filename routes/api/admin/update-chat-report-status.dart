import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `PUT /api/admin/update-chat-report-status`.
/// Accepts `{ reportId, status, note? }`, returns `200`/`400`/`404`/`500`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.put) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireWrite(auth, 'chat_reports');
  if (denied != null) return denied;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final reportId =
        body['reportId']?.toString().trim() ?? body['id']?.toString().trim() ?? '';
    final status = body['status']?.toString().trim() ?? 'resolved';
    final note = body['note']?.toString();

    if (reportId.isEmpty || body['status'] == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Report ID and status are required'},
      );
    }

    const validStatuses = ['pending', 'decline', 'resolve'];
    if (!validStatuses.contains(status)) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid status value'},
      );
    }

    final objId = ModelHelpers.toObjectId(reportId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid reportId'},
      );
    }

    final col = MongoClient.instance.collection('chatreports');
    final existing = await col.findOne(where.id(objId));
    if (existing == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Chat report not found'},
      );
    }

    final updates = modify
        .set('status', status)
        .set('updatedAt', DateTime.now().toUtc());
    if (note != null) updates.set('note', note);
    await col.updateOne(where.id(objId), updates);

    return Response.json(
      body: {
        'success': true,
        'message': 'Chat report status updated successfully',
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to update chat report', 'error': error.toString()},
    );
  }
}
