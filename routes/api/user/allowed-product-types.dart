import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/services/user_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/user/allowed-product-types`.
/// Supports optional query params: `userCategory`, `writeCategory`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    final userCategory = query['userCategory']?.trim();
    final writeCategory = query['writeCategory']?.trim();

    if (userCategory != null &&
        userCategory.isNotEmpty &&
        writeCategory != null &&
        writeCategory.isNotEmpty) {
      final mongo = MongoClient.instance;
      final restriction = await mongo
          .collection('categoryrestrictions')
          .findOne(
            where
                .eq('userCategory', userCategory)
                .eq('writeCategory', writeCategory),
          );
      final ptCol = mongo.collection('producttypes');
      final allPts = await ptCol.find(where.ne('isDeleted', true)).toList();
      final allowedRaw = restriction?['allowedProductTypes'];
      final allowedSet = allowedRaw is List
          ? allowedRaw.map((e) => e.toString()).toSet()
          : <String>{};
      final filtered = allowedSet.isEmpty
          ? allPts
          : allPts.where((pt) {
              final idStr = pt['_id'].toString();
              final name = pt['name']?.toString() ?? '';
              final model = pt['modelName']?.toString() ?? '';
              return allowedSet.contains(idStr) ||
                  allowedSet.contains(name) ||
                  allowedSet.contains(model);
            }).toList();
      return Response.json(
        body: {
          'success': true,
          'allowedProductTypes': filtered.map((pt) {
            final id = pt['_id'].toString();
            final hex = id.startsWith('ObjectId("')
                ? id.substring(10, id.length - 2)
                : id;
            return {
              '_id': hex,
              'id': hex,
              'name': pt['name']?.toString() ?? '',
              'modelName': pt['modelName']?.toString() ?? '',
            };
          }).toList(),
        },
      );
    }

    final allowed =
        await UserService.instance.getAllowedProductTypes(auth.claims!.userId);
    return Response.json(body: allowed);
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {
        'message': 'Failed to get allowed product types',
        'error': error.toString(),
      },
    );
  }
}
