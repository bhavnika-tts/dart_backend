import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/product_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `DELETE /api/products/delete-product-image`.
/// Accepts `{ productId, imagePath, modelName? }` (or legacy `imageUrl`/`image`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.delete) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    var productId = query['productId'] ?? query['id'];
    var imageUrl = query['imagePath'] ?? query['imageUrl'] ?? query['image'];

    if (productId == null || imageUrl == null) {
      try {
        final raw = await context.request.json();
        final body = raw is Map<String, dynamic>
            ? raw
            : Map<String, dynamic>.from(raw as Map);
        productId ??= body['productId']?.toString();
        imageUrl ??= body['imagePath']?.toString() ??
            body['imageUrl']?.toString() ??
            body['image']?.toString();
      } catch (_) {}
    }

    if (productId == null ||
        productId.isEmpty ||
        imageUrl == null ||
        imageUrl.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'productId and imagePath are required'},
      );
    }

    final objId = ModelHelpers.toObjectId(productId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid productId'},
      );
    }

    final existing = await MongoClient.instance
        .collection('products')
        .findOne(where.id(objId));
    if (existing == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Product not found'},
      );
    }

    await ProductService.instance.deleteProductImage(productId, imageUrl);

    return Response.json(
      body: {'message': 'Image deleted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to delete image', 'error': error.toString()},
    );
  }
}
