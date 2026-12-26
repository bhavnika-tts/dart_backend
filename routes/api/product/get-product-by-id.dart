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

    if (product is Map<String, dynamic>) {
      result['product'] = await _formatProductDetailForFlutter(product);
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

const _reservedSpecKeys = <String>{
  '_id',
  'price',
  'adTitle',
  'title',
  'description',
  'images',
  'createdAt',
  'updatedAt',
  'isActive',
  'isDeleted',
  'area',
  'city',
  'state',
  'country',
  'location',
  'view_count',
  '__v',
};

/// Formats a product detail document to match Node.js `getProductById` exactly:
/// - populates `productType` and `subProductType` objects
/// - flattens `specs` into root (skipping reserved keys)
/// - wraps `price`, `adTitle`, `title`, `description`, `area`, `city`, `state`,
///   `country` in single-element arrays as expected by Flutter detail models.
Future<Map<String, dynamic>> _formatProductDetailForFlutter(
  Map<String, dynamic> product,
) async {
  final mongo = MongoClient.instance;
  final out = Map<String, dynamic>.from(product);

  // 1. Flatten specs into root (matches Node controller/product.js:995-1004)
  final specs = product['specs'];
  if (specs is Map) {
    for (final entry in specs.entries) {
      final k = entry.key.toString();
      if (!_reservedSpecKeys.contains(k) && !k.startsWith('location[')) {
        out[k] = entry.value;
      }
    }
  }

  // 2. Populate productType object
  final ptRaw = product['productType'];
  if (ptRaw is String && ptRaw.isNotEmpty) {
    final ptObjId = ModelHelpers.toObjectId(ptRaw);
    if (ptObjId != null) {
      final ptDoc = await mongo.collection('producttypes').findOne(where.id(ptObjId));
      if (ptDoc != null) {
        out['productType'] = _serializeDoc(ptDoc);
      }
    }
  }

  // 3. Populate subProductType object
  final sptRaw = product['subProductType'];
  if (sptRaw is String && sptRaw.isNotEmpty) {
    final sptObjId = ModelHelpers.toObjectId(sptRaw);
    if (sptObjId != null) {
      final sptDoc = await mongo.collection('subproducttypes').findOne(where.id(sptObjId));
      if (sptDoc != null) {
        out['subProductType'] = _serializeDoc(sptDoc);
      }
    }
  }

  // 4. Populate userId with seller user object (keep `user` as well for compat)
  if (product['user'] is Map) {
    final uMap = Map<String, dynamic>.from(product['user'] as Map);
    final uid = ModelHelpers.idToString(uMap['userId'] ?? product['userId']);
    if (uid != null && uid.isNotEmpty) {
      uMap['_id'] ??= uid;
      uMap['userId'] ??= uid;
    }
    out['userId'] = uMap;
  }

  // 5. Wrap unified scalar fields in arrays (matches Node controller/product.js:1018-1027)
  final price = product['price'];
  final title = product['title'];
  final desc = product['description'];
  final areaLatest = product['areaLatest']?.toString() ?? '';
  final cityLatest = product['cityLatest']?.toString() ?? '';
  final stateLatest = product['stateLatest']?.toString() ?? '';
  final countryLatest = product['countryLatest']?.toString() ?? '';

  out['price'] = price != null ? [price] : <dynamic>[];
  out['adTitle'] = (title != null && title.toString().isNotEmpty) ? [title] : <dynamic>[];
  out['title'] = (title != null && title.toString().isNotEmpty) ? [title] : <dynamic>[];
  out['description'] = (desc != null && desc.toString().isNotEmpty) ? [desc] : <dynamic>[];
  out['area'] = areaLatest.isNotEmpty ? [areaLatest] : <dynamic>[];
  out['city'] = cityLatest.isNotEmpty ? [cityLatest] : <dynamic>[];
  out['state'] = stateLatest.isNotEmpty ? [stateLatest] : <dynamic>[];
  out['country'] = countryLatest.isNotEmpty ? [countryLatest] : <dynamic>[];

  return out;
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
  if (v is Map) return v.map((k, val) => MapEntry(k.toString(), _serializeVal(val)));
  if (v is List) return v.map(_serializeVal).toList();
  return v;
}
