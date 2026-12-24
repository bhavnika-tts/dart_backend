import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/security/crypto.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/otp/reset-password` (`verifyOTPAndResetPassword`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  try {
    final raw = await context.request.json();
    final body = raw is Map<String, dynamic>
        ? raw
        : Map<String, dynamic>.from(raw as Map);
    final email = body['email']?.toString().trim() ?? '';
    final otp = body['otp']?.toString().trim() ?? '';
    final newPassword = body['newPassword']?.toString() ?? body['password']?.toString() ?? '';
    final category = body['category']?.toString().trim() ?? body['userCategory']?.toString().trim();

    if (email.isEmpty || otp.isEmpty || newPassword.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'email, otp, and newPassword are required'},
      );
    }

    var selector = where.eq('email', email).ne('isDeleted', true);
    if (category != null && category.isNotEmpty) {
      selector = selector.eq('userCategory', category);
    }

    final col = MongoClient.instance.collection('users');
    final user = await col.findOne(selector);
    if (user == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'message': 'User not found'},
      );
    }

    final storedOtp = user['otp']?.toString() ?? '';
    if (storedOtp.isEmpty || storedOtp != otp) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'Invalid OTP'},
      );
    }

    final hashed = await CryptoService.instance.hashPassword(newPassword);
    final curVersion = (user['tokenVersion'] as num?)?.toInt() ?? 0;
    await col.updateOne(
      where.id(user['_id'] as ObjectId),
      modify
          .set('password', hashed)
          .set('otp', null)
          .set('otpExpiresAt', null)
          .set('tokenVersion', curVersion + 1)
          .set('updatedAt', DateTime.now().toUtc()),
    );

    final uid = ModelHelpers.idToString(user['_id']);
    if (uid != null) await AuthMiddleware.invalidateUserCache(uid);

    return Response.json(
      body: {'message': 'Password reset successfully'},
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error', 'error': error.toString()},
    );
  }
}
