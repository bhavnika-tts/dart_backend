import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/products/filter`.
/// Supports: `categories`, `limit`, `page`, `minPrice`, `maxPrice`, `productType`, `subProductType`, `userId`.
/// Returns: `{ "message": "Products fetched successfully", "count": <int>, "data": [...] }`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    final page = (int.tryParse(query['page'] ?? '1') ?? 1).clamp(1, 100000);
    final limit = (int.tryParse(query['limit'] ?? '20') ?? 20).clamp(1, 200);
    final skip = (page - 1) * limit;

    var selector = where.eq('isDeleted', false).eq('isActive', true);

    final pt = query['productType']?.trim();
    if (pt != null && pt.isNotEmpty) {
      final ptId = ModelHelpers.toObjectId(pt);
      if (ptId != null) selector = selector.eq('productType', ptId);
    }

    final spt = query['subProductType']?.trim();
    if (spt != null && spt.isNotEmpty) {
      final sptId = ModelHelpers.toObjectId(spt);
      if (sptId != null) selector = selector.eq('subProductType', sptId);
    }

    final cats = (query['categories'] ?? query['category'])?.trim();
    if (cats != null && cats.isNotEmpty) {
      final list = cats.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
      if (list.isNotEmpty) selector = selector.oneFrom('category', list);
    }

    final minPrice = double.tryParse(query['minPrice'] ?? '');
    final maxPrice = double.tryParse(query['maxPrice'] ?? '');
    if (minPrice != null) selector = selector.gte('price', minPrice);
    if (maxPrice != null) selector = selector.lte('price', maxPrice);

    final col = MongoClient.instance.collection('products');
    final totalCount = await col.count(selector.map[r'$query'] as Map<String, dynamic>? ?? {});
    final rawProducts = await col
        .find(selector.sortBy('createdAt', descending: true).skip(skip).limit(limit))
        .toList();

    final data = rawProducts.map(_serialize).toList();
    return Response.json(
      body: {
        'message': 'Products fetched successfully',
        'count': totalCount,
        'data': data,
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
