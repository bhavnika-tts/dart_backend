import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/user/add_rating` (`createRating`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateUser(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final rating = (body['rating'] as num?)?.toInt();
    final comment = body['comment']?.toString() ?? '';

    if (rating == null || rating < 1 || rating > 5) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'msg': 'Rating must be between 1 and 5'},
      );
    }

    final userObjId = ModelHelpers.toObjectId(auth.claims!.userId);
    final col = MongoClient.instance.collection('ratings');
    final existing = await col.findOne(where.eq('userId', userObjId));
    if (existing != null) {
      return Response.json(
        statusCode: HttpStatus.conflict,
        body: {'msg': 'You have already submitted a rating'},
      );
    }

    final now = DateTime.now().toUtc();
    await col.insertOne({
      '_id': ObjectId(),
      'userId': userObjId,
      'rating': rating,
      'comment': comment,
      'createdAt': now,
      'updatedAt': now,
    });

    return Response.json(
      statusCode: HttpStatus.created,
      body: {'msg': 'Rating submitted successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'msg': 'Internal server error'},
    );
  }
}
