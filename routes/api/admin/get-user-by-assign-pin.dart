import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/imagekit_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/admin/get-user-by-assign-pin`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final pin = context.request.uri.queryParameters['pin']?.trim() ?? '';
    if (pin.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'pin is required'},
      );
    }

    var selector = where.eq('assignedPins', pin).ne('isDeleted', true);
    if (auth.claims?.role == 'subadmin') {
      final adminObjId = ModelHelpers.toObjectId(auth.claims!.userId);
      if (adminObjId != null) {
        selector = selector.eq('assignedByAdmin', adminObjId);
      }
    }

    final users = await MongoClient.instance
        .collection('users')
        .find(
          selector.fields([
            'fName',
            'lName',
            'mName',
            'email',
            'phone',
            'profileImage',
            'state',
            'city',
            'country',
            'area',
            'userCategory',
            'userCategoryId',
            'assignedPins',
          ]),
        )
        .toList();

    if (users.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'No users found with this pin'},
      );
    }

    final serialized = users.map((u) {
      final map = _serialize(u) as Map<String, dynamic>;
      return ImageKitService.instance.signImageKitUrls(map);
    }).toList();

    return Response.json(
      body: {
        'message': 'Users fetched successfully',
        'users': serialized,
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
