import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/repositories/product_repository.dart';

/// Exact port of `GET /api/user/get-sub-product-type/:sub_product_type_id`.
Future<Response> onRequest(
  RequestContext context,
  String subProductTypeId,
) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final list =
        await ProductRepository.instance.getSubProductTypes(subProductTypeId);
    return Response.json(
      body: {
        'success': true,
        'message': 'sub product type fetch successfully.',
        'sub_product_types': list.map((s) => s.toJson()).toList(),
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
