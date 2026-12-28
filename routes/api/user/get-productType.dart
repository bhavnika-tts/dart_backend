import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/user/get-productType`.
/// Returns `subproducttypes` (excluding soft-deleted) with populated `productType`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    const cacheKey = 'user:get_product_types';
    final cached = await RedisService.instance.getJson<Map<String, dynamic>>(cacheKey);
    if (cached != null) {
      return Response.json(body: cached);
    }

    final db = MongoClient.instance;
    final subDocs = await db
        .collection('subproducttypes')
        .find(where.ne('isDeleted', true))
        .toList();

    final ptIds = subDocs
        .map((d) => ModelHelpers.toObjectId(d['productType']))
        .whereType<ObjectId>()
        .toSet()
        .toList();

    final ptMap = <String, Map<String, dynamic>>{};
    if (ptIds.isNotEmpty) {
      final ptDocs = await db
          .collection('producttypes')
          .find(where.oneFrom('_id', ptIds))
          .toList();
      for (final pt in ptDocs) {
        final idStr = ModelHelpers.idToString(pt['_id']);
        if (idStr != null) {
          ptMap[idStr] = _serializeDoc(pt);
        }
      }
    }

    final serialized = subDocs.map((d) {
      final doc = _serializeDoc(d);
      final ptIdStr = ModelHelpers.idToString(d['productType']);
      doc['productType'] = ptIdStr != null ? ptMap[ptIdStr] : null;
      return doc;
    }).toList();

    final payload = {
      'success': true,
      'message': 'Product sub type fetch successfully.',
      'sub_product_types': serialized,
    };
    await RedisService.instance.setExJson(cacheKey, payload, 300);

    return Response.json(body: payload);
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'success': false, 'message': 'Internal server error'},
    );
  }
}

Map<String, dynamic> _serializeDoc(Map<String, dynamic> doc) {
  final out = <String, dynamic>{};
  for (final entry in doc.entries) {
    out[entry.key] = _serializeVal(entry.value);
  }
  return out;
}

dynamic _serializeVal(dynamic v) {
  if (v is ObjectId) return v.oid;
  if (v is DateTime) return v.toUtc().toIso8601String();
  if (v is Map<String, dynamic>) return _serializeDoc(v);
  if (v is Map) {
    return v.map((k, val) => MapEntry(k.toString(), _serializeVal(val)));
  }
  if (v is List) return v.map(_serializeVal).toList();
  return v;
}
