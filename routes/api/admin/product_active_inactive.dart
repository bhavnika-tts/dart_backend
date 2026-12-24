import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/admin/product_active_inactive`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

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
    final product = await col.findOne(where.id(objId));
    if (product == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Product not found'},
      );
    }

    final current = product['isActive'] != false;
    await col.updateOne(
      where.id(objId),
      modify.set('isActive', !current).set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      body: {
        'message': 'Product status updated successfully',
        'isActive': !current,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
