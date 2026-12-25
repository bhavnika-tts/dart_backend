import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/repositories/product_repository.dart';

/// Exact port of `GET /api/user/get-productType`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final types = await ProductRepository.instance.getProductTypes();
    return Response.json(
      body: {
        'success': true,
        'message': 'Product sub type fetch successfully.',
        'sub_product_types': types.map((t) => t.toJson()).toList(),
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'success': false, 'message': 'Internal server error'},
    );
  }
}
