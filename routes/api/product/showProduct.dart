import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/products/showProduct`.
/// Always returns `200` JSON array matching Node.js.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    var selector = where.eq('isDeleted', false).eq('isActive', true);

    final state = query['state']?.trim();
    if (state != null && state.isNotEmpty) {
      selector = selector.eq('state', state);
    }
    final district = query['district']?.trim();
    if (district != null && district.isNotEmpty) {
      selector = selector.eq('district', district);
    }
    final loc = query['locationName']?.trim();
    if (loc != null && loc.isNotEmpty) {
      selector = selector.eq('locationName', loc);
    }
    final search = query['search']?.trim();
    if (search != null && search.isNotEmpty) {
      selector = selector.match('title', search, caseInsensitive: true);
    }

    final docs = await MongoClient.instance
        .collection('products')
        .find(selector.sortBy('createdAt', descending: true).limit(50))
        .toList();

    return Response.json(body: docs.map(_serialize).toList());
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal Server Error', 'error': error.toString()},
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
