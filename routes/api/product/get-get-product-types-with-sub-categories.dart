import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';
import 'package:dart_frog_backend/repositories/product_repository.dart';

Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  try {
    const cacheKey = 'products:types_with_subcategories';
    final cached = await RedisService.instance.getJson<Map<String, dynamic>>(cacheKey);
    if (cached != null) {
      return Response.json(body: cached);
    }

    final list = await ProductRepository.instance.getProductTypesWithSubCategories();
    final payload = {
      'status': 'success',
      'data': list,
    };
    await RedisService.instance.setExJson(cacheKey, payload, 300);

    return Response.json(body: payload);
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'success': false, 'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
