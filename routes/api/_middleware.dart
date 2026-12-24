import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/middleware/rate_limit.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/compat_routes.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'admin/audit-logs/index.dart' as admin_audit_logs;
import 'admin/brands/approve-model.dart' as admin_brands_approve;
import 'admin/brands/bulk-seed.dart' as admin_brands_bulk_seed;
import 'admin/permissions/[adminId].dart' as admin_permissions_by_id;
import 'admin/user-category-permissions/[id].dart' as admin_user_cat_perms_id;
import 'admin/user-category-permissions/index.dart' as admin_user_cat_perms;
import 'chat/delete-conversation/[conversationId].dart' as chat_delete_conv;
import 'chat/delete-message/[messageId].dart' as chat_delete_msg;
import 'chat/get-all-messages/[conversationId].dart' as chat_all_msgs;
import 'feature-request/admin/list.dart' as fr_admin_list;
import 'feature-request/admin/status/[id].dart' as fr_admin_status;
import 'feedback/admin/[id].dart' as fb_admin_delete;
import 'home/banner/[id]/click.dart' as home_banner_click;
import 'support/get-messages/[chatId].dart' as support_get_messages;
import 'user/get-sub-product-type/[sub_product_type_id].dart' as user_sub_pt;
import 'user/request-otp.dart' as user_request_otp;

/// API-level middleware pipeline:
/// 1. Production Redis-backed global rate limiter (`300 req / min / IP`)
/// 2. Verbatim Node.js typo route rewrite:
///    - `PUT /api/feedback/feature-requests<id>`
///    - `PUT /api/feature-request/feature-requests<id>`
Handler middleware(Handler handler) {
  final rateLimited = handler.use(RateLimiter.globalApi.middleware);

  return (context) async {
    final req = context.request;
    final path = req.uri.path;

    // Verbatim support for Node.js feedback.js typo route:
    //   router.put("/feature-requests:id", authenticate, updateFeatureRequest)
    if (req.method == HttpMethod.put) {
      final match = RegExp(
        r'^/api/(?:feedback|feature-request)/feature-requests([^/]+)$',
      ).firstMatch(path);
      if (match != null) {
        final rawId = match.group(1)!;
        return _handleUpdateFeatureRequestTypo(context, rawId);
      }
    }

    // Dispatch camelCase routes that collide with kebab-case filenames in Dart Frog codegen
    if (req.method == HttpMethod.get && path == '/api/products/getProduct') {
      final rl = await RateLimiter.globalApi.check(context);
      if (rl.blockedResponse != null) return rl.blockedResponse!;
      final resp = await handleGetProduct(context);
      return rl.headers.isEmpty
          ? resp
          : resp.copyWith(headers: {...resp.headers, ...rl.headers});
    }
    if (req.method == HttpMethod.post && path == '/api/user/requestOtp') {
      final rl = await RateLimiter.globalApi.check(context);
      if (rl.blockedResponse != null) return rl.blockedResponse!;
      final resp = await user_request_otp.onRequest(context);
      return rl.headers.isEmpty
          ? resp
          : resp.copyWith(headers: {...resp.headers, ...rl.headers});
    }

    // Guard against Dart Frog Router prefix-mount shadowing for nested dynamic routes
    if (req.method == HttpMethod.get) {
      final sm = RegExp(r'^/api/support/get-messages/([^/]+)$').firstMatch(path);
      if (sm != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await support_get_messages.onRequest(context, sm.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }

      if (path == '/api/feedback/admin/list' ||
          path == '/api/feature-request/admin/list') {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await fr_admin_list.onRequest(context);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }

      final cm = RegExp(r'^/api/chat/get-all-messages/([^/]+)$').firstMatch(path);
      if (cm != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await chat_all_msgs.onRequest(context, cm.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }

      if (path == '/api/admin/audit-logs') {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await admin_audit_logs.onRequest(context);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }

      if (path == '/api/admin/user-category-permissions') {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await admin_user_cat_perms.onRequest(context);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }

      final uspt = RegExp(r'^/api/user/get-sub-product-type/([^/]+)$').firstMatch(path);
      if (uspt != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await user_sub_pt.onRequest(context, uspt.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.post &&
        path == '/api/admin/user-category-permissions') {
      final rl = await RateLimiter.globalApi.check(context);
      if (rl.blockedResponse != null) return rl.blockedResponse!;
      final resp = await admin_user_cat_perms.onRequest(context);
      return rl.headers.isEmpty
          ? resp
          : resp.copyWith(headers: {...resp.headers, ...rl.headers});
    }

    if (req.method == HttpMethod.put || req.method == HttpMethod.get) {
      final ap = RegExp(r'^/api/admin/permissions/([^/]+)$').firstMatch(path);
      if (ap != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await admin_permissions_by_id.onRequest(context, ap.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.post) {
      final bc = RegExp(r'^/api/home/banner/([^/]+)/click$').firstMatch(path);
      if (bc != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await home_banner_click.onRequest(context, bc.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
      if (path == '/api/admin/brands/bulk-seed') {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await admin_brands_bulk_seed.onRequest(context);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
      if (path == '/api/admin/brands/approve-model') {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await admin_brands_approve.onRequest(context);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.put || req.method == HttpMethod.delete) {
      final ucp = RegExp(r'^/api/admin/user-category-permissions/([^/]+)$')
          .firstMatch(path);
      if (ucp != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp =
            await admin_user_cat_perms_id.onRequest(context, ucp.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.delete) {
      final fd = RegExp(r'^/api/(?:feedback|feature-request)/admin/([^/]+)$')
          .firstMatch(path);
      if (fd != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await fb_admin_delete.onRequest(context, fd.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.delete) {
      final dc = RegExp(r'^/api/chat/delete-conversation/([^/]+)$').firstMatch(path);
      if (dc != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await chat_delete_conv.onRequest(context, dc.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
      final dm = RegExp(r'^/api/chat/delete-message/([^/]+)$').firstMatch(path);
      if (dm != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await chat_delete_msg.onRequest(context, dm.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    if (req.method == HttpMethod.put) {
      final fm = RegExp(
        r'^/api/(?:feedback|feature-request)/admin/status/([^/]+)$',
      ).firstMatch(path);
      if (fm != null) {
        final rl = await RateLimiter.globalApi.check(context);
        if (rl.blockedResponse != null) return rl.blockedResponse!;
        final resp = await fr_admin_status.onRequest(context, fm.group(1)!);
        return rl.headers.isEmpty
            ? resp
            : resp.copyWith(headers: {...resp.headers, ...rl.headers});
      }
    }

    return rateLimited(context);
  };
}

Future<Response> _handleUpdateFeatureRequestTypo(
  RequestContext context,
  String rawId,
) async {
  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  final id = ModelHelpers.toObjectId(rawId);
  if (id == null) {
    return Response.json(
      statusCode: HttpStatus.badRequest,
      body: {'success': false, 'message': 'Invalid feature request ID.'},
    );
  }

  Map<String, dynamic> body;
  try {
    final json = await context.request.json();
    body = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
  } catch (_) {
    body = {};
  }

  final updates = <String, dynamic>{
    'updatedAt': DateTime.now().toUtc(),
  };
  for (final key in ['title', 'description', 'status', 'priority', 'category']) {
    if (body.containsKey(key) && body[key] != null) {
      updates[key] = body[key];
    }
  }

  final mongo = MongoClient.instance;
  if (!mongo.isConnected) await mongo.connect();
  final col = mongo.collection('featurerequests');

  final existing = await col.findOne(where.id(id));
  if (existing == null) {
    return Response.json(
      statusCode: HttpStatus.notFound,
      body: {'success': false, 'message': 'Feature request not found.'},
    );
  }

  final modifier = modify;
  updates.forEach(modifier.set);
  await col.updateOne(where.id(id), modifier);
  final updated = await col.findOne(where.id(id));

  final doc = updated ?? existing;
  return Response.json(
    body: {
      'success': true,
      'data': _serializeDoc(doc),
    },
  );
}

Map<String, dynamic> _serializeDoc(Map<String, dynamic> doc) {
  final out = <String, dynamic>{};
  doc.forEach((key, value) {
    if (value is ObjectId) {
      out[key] = value.toHexString();
    } else if (value is DateTime) {
      out[key] = value.toUtc().toIso8601String();
    } else if (value is Map) {
      out[key] = _serializeDoc(Map<String, dynamic>.from(value));
    } else if (value is List) {
      out[key] = value
          .map((e) => e is ObjectId
              ? e.toHexString()
              : (e is DateTime ? e.toUtc().toIso8601String() : e))
          .toList();
    } else {
      out[key] = value;
    }
  });
  return out;
}
