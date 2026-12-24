import 'dart:io';
import 'dart:typed_data';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/imagekit_service.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/user/report-product` (multipart `screenshot` supported).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final contentType = context.request.headers['content-type'] ?? '';
    final fields = <String, dynamic>{};
    String? screenshotUrl;

    if (contentType.contains('multipart/form-data')) {
      final form = await context.request.formData();
      fields.addAll(form.fields);
      final file = form.files['screenshot'];
      if (file != null) {
        final bytes = Uint8List.fromList(await file.readAsBytes());
        screenshotUrl = await ImageKitService.instance.uploadBytes(
          bytes: bytes,
          fileName: file.name,
          folder: '/reports',
          prefix: 'report',
        );
      }
    } else {
      final raw = await context.request.json();
      if (raw is Map) fields.addAll(Map<String, dynamic>.from(raw));
      screenshotUrl = fields['image']?.toString();
    }

    final productId = fields['productId']?.toString().trim() ?? '';
    final userId = fields['userId']?.toString().trim() ?? auth.claims!.userId;
    final modelName = fields['modelName']?.toString().trim() ?? '';
    // Note: Node.js has typo `desctiption` in controller — accept both
    final description = fields['desctiption']?.toString() ??
        fields['description']?.toString() ??
        '';

    if (productId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'productId is required'},
      );
    }

    final now = DateTime.now().toUtc();
    await MongoClient.instance.collection('report_products').insertOne({
      '_id': ObjectId(),
      'productId': ModelHelpers.toObjectId(productId) ?? productId,
      'userId': ModelHelpers.toObjectId(userId) ?? userId,
      'modelName': modelName,
      'desctiption': description,
      'description': description,
      if (screenshotUrl != null) 'image': screenshotUrl,
      'status': 'pending',
      'createdAt': now,
      'updatedAt': now,
    });

    return Response.json(
      body: {'message': 'Product reported successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
