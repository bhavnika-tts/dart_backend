import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/admin/brands/bulk-seed`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = PermissionMiddleware.requireSuperadmin(auth);
  if (denied != null) return denied;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final entries = body['entries'];
    if (entries is! List || entries.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'entries array is required'},
      );
    }

    final col = MongoClient.instance.collection('brandmodels');
    var inserted = 0;
    var updated = 0;
    final now = DateTime.now().toUtc();

    for (final item in entries) {
      if (item is! Map) continue;
      final productType = item['productType']?.toString().trim() ?? '';
      final brand = item['brand']?.toString().trim() ?? '';
      final models = item['models'] is List ? item['models'] : <dynamic>[];
      if (productType.isEmpty || brand.isEmpty) continue;

      final existing = await col.findOne(
        where.eq('productType', productType).eq('brand', brand),
      );
      if (existing != null) {
        await col.updateOne(
          where.id(existing['_id'] as ObjectId),
          modify.set('models', models).set('updatedAt', now),
        );
        updated++;
      } else {
        await col.insertOne({
          '_id': ObjectId(),
          'productType': productType,
          'brand': brand,
          'models': models,
          'displayOrder': (item['displayOrder'] as num?)?.toInt() ?? 0,
          'isActive': true,
          'createdAt': now,
          'updatedAt': now,
        });
        inserted++;
      }
    }

    return Response.json(
      body: {
        'message': 'Bulk seed completed',
        'inserted': inserted,
        'updated': updated,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
