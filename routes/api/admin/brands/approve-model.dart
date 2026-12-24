import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/admin/brands/approve-model`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireWrite(auth, 'form_metadata');
  if (denied != null) return denied;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final productType = body['productType']?.toString().trim() ?? '';
    final brand = body['brand']?.toString().trim() ?? '';
    final model = body['model']?.toString().trim() ?? '';

    if (productType.isEmpty || brand.isEmpty || model.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'productType, brand, and model are required'},
      );
    }

    final col = MongoClient.instance.collection('brandmodels');
    final now = DateTime.now().toUtc();
    final existing = await col.findOne(
      where.eq('productType', productType).eq('brand', brand),
    );

    if (existing != null) {
      await col.updateOne(
        where.id(existing['_id'] as ObjectId),
        modify.addToSet('models', model).set('updatedAt', now),
      );
    } else {
      await col.insertOne({
        '_id': ObjectId(),
        'productType': productType,
        'brand': brand,
        'models': [model],
        'displayOrder': 0,
        'isActive': true,
        'createdAt': now,
        'updatedAt': now,
      });
    }

    return Response.json(
      body: {'message': 'Model approved successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
