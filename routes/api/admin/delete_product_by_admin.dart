import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `DELETE /api/admin/delete_product_by_admin`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.delete) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = await PermissionMiddleware.requireWrite(auth, 'product');
  if (denied != null) return denied;

  try {
    final productId =
        context.request.uri.queryParameters['productId']?.trim() ?? '';
    if (productId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'productId is required'},
      );
    }

    final objId = ModelHelpers.toObjectId(productId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid productId'},
      );
    }

    final col = MongoClient.instance.collection('products');
    final existing = await col.findOne(where.id(objId));
    if (existing == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Product not found'},
      );
    }

    await col.updateOne(
      where.id(objId),
      modify.set('isDeleted', true).set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      body: {'message': 'Product deleted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
