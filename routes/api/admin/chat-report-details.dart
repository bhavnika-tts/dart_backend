import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/admin/chat-report-details`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireRead(auth, 'chat_reports');
  if (denied != null) return denied;

  try {
    final reportId =
        context.request.uri.queryParameters['reportId']?.trim() ?? '';
    if (reportId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'reportId is required'},
      );
    }

    final objId = ModelHelpers.toObjectId(reportId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid reportId'},
      );
    }

    final report = await MongoClient.instance
        .collection('chatreports')
        .findOne(where.id(objId));
    if (report == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Chat report not found'},
      );
    }

    return Response.json(
      body: {
        'message': 'Chat report details fetched successfully',
        'data': _serialize(report),
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}

dynamic _serialize(dynamic v) {
  if (v is ObjectId) return v.toHexString();
  if (v is DateTime) return v.toUtc().toIso8601String();
  if (v is Map) {
    final out = <String, dynamic>{};
    v.forEach((k, val) => out[k.toString()] = _serialize(val));
    return out;
  }
  if (v is List) return v.map(_serialize).toList();
  return v;
}
