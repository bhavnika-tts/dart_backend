import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/banner.dart';
import 'package:dart_frog_backend/services/imagekit_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final bannerCol = MongoClient.instance.collection('banners');
    final bannerDocs = await bannerCol
        .find(where.eq('isActive', true).sortBy('order', descending: false))
        .toList();
    final banners =
        bannerDocs.map(BannerModel.fromBson).map((b) => b.toJson()).toList();
    final signedBanners = ImageKitService.instance.signImageKitUrls(banners);

    return Response.json(
      body: {
        'banners': signedBanners,
        'sections': <dynamic>[],
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to load home content', 'error': error.toString()},
    );
  }
}
