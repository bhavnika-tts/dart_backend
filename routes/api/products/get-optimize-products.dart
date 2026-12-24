import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'get-product.dart' as p;

Future<Response> onRequest(RequestContext context) async {
  final userId = context.request.uri.queryParameters['userId']?.trim() ?? '';
  if (userId.isEmpty) {
    return Response.json(
      statusCode: HttpStatus.badRequest,
      body: {'message': 'userId is required'},
    );
  }
  return p.onRequest(context);
}
