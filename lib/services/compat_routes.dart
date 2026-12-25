import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/products/getProduct` (`showUserAddProduct`).
/// Lives outside `routes/` to avoid Dart Frog snake_case import alias collision with `get-product.dart`.
Future<Response> handleGetProduct(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    var addProductUserId = query['addProductUserId']?.trim();
    if (addProductUserId == null || addProductUserId.isEmpty) {
      try {
        final raw = await context.request.json();
        if (raw is Map) {
          addProductUserId = raw['addProductUserId']?.toString().trim();
        }
      } catch (_) {}
    }

    if (addProductUserId == null || addProductUserId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'addProductUserId is required'},
      );
    }

    final userObjId = ModelHelpers.toObjectId(addProductUserId);
    if (userObjId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid addProductUserId'},
      );
    }

    final docs = await MongoClient.instance
        .collection('products')
        .find(
          where
              .eq('userId', userObjId)
              .eq('isDeleted', false)
              .sortBy('createdAt', descending: true),
        )
        .toList();

    final data = docs.map(_serialize).toList();
    return Response.json(
      body: {
        'products': data,
        'productCount': data.length,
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
