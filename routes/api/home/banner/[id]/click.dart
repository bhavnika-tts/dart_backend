import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/home/banner/:bannerId/click` (`trackBannerClick`).
Future<Response> onRequest(RequestContext context, String bannerId) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final objId = ModelHelpers.toObjectId(bannerId);
    if (objId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid banner ID'},
      );
    }

    final col = MongoClient.instance.collection('banners');
    final banner = await col.findOne(where.id(objId));
    if (banner == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'Banner not found'},
      );
    }

    final clicks = (banner['clicks'] as num?)?.toInt() ?? 0;
    await col.updateOne(
      where.id(objId),
      modify.set('clicks', clicks + 1).set('updatedAt', DateTime.now().toUtc()),
    );

    return Response.json(
      body: {
        'message': 'Banner click tracked successfully',
        'clicks': clicks + 1,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
