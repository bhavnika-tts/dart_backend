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
    final category = query['category'] ?? query['categories'] ?? '';
    final page = (int.tryParse(query['page'] ?? '1') ?? 1).clamp(1, 100000);
    final limit = (int.tryParse(query['limit'] ?? '20') ?? 20).clamp(1, 200);

    final bodyUserId = query['userId']?.trim();
    final userId = (bodyUserId != null && bodyUserId.isNotEmpty)
        ? bodyUserId
        : auth.claims!.userId;

    final result = await ProductService.instance.getAllProducts(
      userId: userId,
      category: category,
      page: page,
      limit: limit,
    );

    final products = (result['products'] as List?) ?? <dynamic>[];
    return Response.json(
      body: {
        'message': 'Products fetched successfully',
        'products': products,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to fetch products', 'error': error.toString()},
    );
  }
}
