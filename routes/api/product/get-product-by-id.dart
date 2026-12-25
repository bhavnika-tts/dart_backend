import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/product_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/products/get-product-by-id`.
/// Enforces category read-permission check (`403 Access denied`) matching Node.js.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    final productId = query['productId'] ?? query['id'] ?? query['_id'];

    if (productId == null || productId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'productId is required'},
      );
    }

    final result = await ProductService.instance.getProductById(
      productId,
      currentUserId: auth.claims?.userId,
    );

    // Enforce category read permission for non-admin, non-owner users
    final role = auth.claims?.role ?? '';
    final isAdmin = role == 'superadmin' || role == 'subadmin';
    final product = result['product'];
    if (!isAdmin && product is Map) {
      final ownerId = ModelHelpers.idToString(product['userId']) ?? '';
      final isOwner = ownerId.isNotEmpty && ownerId == auth.claims?.userId;
      if (!isOwner && ownerId.isNotEmpty) {
        final canView = await _canUserViewProductOwner(
          viewerDoc: auth.doc,
          ownerId: ownerId,
        );
        if (!canView) {
          return Response.json(
            statusCode: HttpStatus.forbidden,
            body: {
              'message':
                  'Access denied: you do not have permission to view this product',
            },
          );
        }
      }
    }

    return Response.json(body: result);
  } catch (error) {
    final msg = error is StateError ? error.message : error.toString();
    final status = msg.contains('not found')
        ? HttpStatus.notFound
        : HttpStatus.internalServerError;
    return Response.json(
      statusCode: status,
      body: {'message': msg},
    );
  }
}

Future<bool> _canUserViewProductOwner({
  required Map<String, dynamic>? viewerDoc,
  required String ownerId,
}) async {
  try {
    final mongo = MongoClient.instance;
    final ownerObjId = ModelHelpers.toObjectId(ownerId);
    if (ownerObjId == null) return true;

    final owner = await mongo
        .collection('users')
        .findOne(where.id(ownerObjId).fields(['userCategoryId', 'userCategory']));
    if (owner == null) return true;

    final viewerCatId = ModelHelpers.toObjectId(viewerDoc?['userCategoryId']);
    if (viewerCatId == null) return false;

    final ucp = await mongo
        .collection('usercategorypermissions')
        .findOne(where.id(viewerCatId));
    if (ucp == null) return false;

    final readList = ucp['read'] is List ? (ucp['read'] as List) : <dynamic>[];
    final readIds = readList.map((e) => ModelHelpers.idToString(e) ?? '').toSet();

    final ownerCatId = ModelHelpers.idToString(owner['userCategoryId']) ?? '';
    if (ownerCatId.isEmpty) return readIds.isNotEmpty;
    return readIds.contains(ownerCatId);
  } catch (_) {
    return false;
  }
}
