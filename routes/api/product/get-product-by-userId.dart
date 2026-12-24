import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/services/product_service.dart';

Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final query = context.request.uri.queryParameters;
    final qUserId = (query['userId'] ?? query['addProductUserId'])?.trim();
    final userId = (qUserId != null && qUserId.isNotEmpty)
        ? qUserId
        : auth.claims!.userId;
    final page = (int.tryParse(query['page'] ?? '1') ?? 1).clamp(1, 100000);
    final limit = (int.tryParse(query['limit'] ?? '20') ?? 20).clamp(1, 200);

    final allProducts = await ProductService.instance.getProductsByUser(userId);
    final start = ((page - 1) * limit).clamp(0, allProducts.length);
    final end = (start + limit).clamp(0, allProducts.length);
    final products = allProducts.sublist(start, end);

    return Response.json(
      body: {
        'success': true,
        'message': 'User products fetched successfully',
        'products': products,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to fetch user products', 'error': error.toString()},
    );
  }
}
