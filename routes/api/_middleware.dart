import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/middleware/rate_limit.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/compat_routes.dart';
import 'package:mongo_dart/mongo_dart.dart';

import 'admin/audit-logs/index.dart' as admin_audit_logs;
import 'admin/audit-logs/stats.dart' as admin_audit_stats;
import 'admin/brands/[id].dart' as admin_brands_id;
import 'admin/brands/approve-model.dart' as admin_brands_approve;
import 'admin/brands/bulk-seed.dart' as admin_brands_bulk_seed;
import 'admin/brands/index.dart' as admin_brands;
import 'admin/category-restrictions/index.dart' as admin_cat_rest;
import 'admin/form-metadata/[id].dart' as admin_fm_id;
import 'admin/form-metadata/index.dart' as admin_fm;
import 'admin/form-metadata/reorder.dart' as admin_fm_reorder;
import 'admin/occupations/[id].dart' as admin_occ_id;
import 'admin/occupations/index.dart' as admin_occ;
import 'admin/permissions/[adminId].dart' as admin_perm_id;
import 'admin/permissions/index.dart' as admin_perm;
import 'admin/product-categories/[id].dart' as admin_pc_id;
import 'admin/product-categories/index.dart' as admin_pc;
import 'admin/product-types/[id].dart' as admin_pt_id;
import 'admin/product-types/index.dart' as admin_pt;
import 'admin/sub-product-types/[id].dart' as admin_spt_id;
import 'admin/sub-product-types/index.dart' as admin_spt;
import 'admin/subadmin/[id].dart' as admin_subadmin_id;
import 'admin/subadmin/all.dart' as admin_subadmin_all;
import 'admin/subadmin/create.dart' as admin_subadmin_create;
import 'admin/user-category-permissions/[id].dart' as admin_ucp_id;
import 'admin/user-category-permissions/index.dart' as admin_ucp_index;
import 'app-guide-video/delete/[id].dart' as agv_delete;
import 'app-guide-video/update/[id].dart' as agv_update;
import 'app-guide-video/visibility/[id].dart' as agv_vis;
import 'brands/[productType]/[brand]/models.dart' as brand_models;
import 'chat/delete-conversation/[conversationId].dart' as chat_del_conv;
import 'chat/delete-message/[messageId].dart' as chat_del_msg;
import 'chat/get-all-conversations/[userId].dart' as chat_all_convs;
import 'chat/get-all-messages/[conversationId].dart' as chat_all_msgs;
import 'chat/get-conversation/[conversationId].dart' as chat_one_conv;
import 'feature-request/admin/list.dart' as fr_admin_list;
import 'feature-request/admin/status/[id].dart' as fr_admin_status;
import 'feedback/admin/[id].dart' as fb_admin_delete;
import 'home/banner/[id]/click.dart' as home_banner_click;
import 'home/banner/[id]/index.dart' as home_banner_id;
import 'home/banner/[id]/queue/[queueId].dart' as home_banner_queue;
import 'home/banner/index.dart' as home_banner;
import 'home/banner/repost/[id].dart' as home_banner_repost;
import 'product/get-product-sub-type-by-id/[productSubTypeId].dart' as prod_sub_type;
import 'product/getFavoriteProduct/[userId].dart' as prod_fav;
import 'product/softDelete/[productId]/[productType].dart' as prod_soft_del;
import 'support/get-messages/[chatId].dart' as support_get_msgs;
import 'user/get-sub-product-type/[sub_product_type_id].dart' as user_sub_pt;
import 'user/request-otp.dart' as user_req_otp;

/// API-level middleware pipeline:
/// 1. Production Redis-backed global rate limiter (`300 req / min / IP`)
/// 2. Verbatim Node.js typo route rewrite:
///    - `PUT /api/feedback/feature-requests<id>`
///    - `PUT /api/feature-request/feature-requests<id>`
/// 3. Central dispatch for ALL 45+ nested/dynamic/camelCase routes shadowed by
///    Dart Frog's `Router.mount()` ordering in `.dart_frog/server.dart`.
Handler middleware(Handler handler) {
  final rateLimited = handler.use(RateLimiter.globalApi.middleware);

  return (context) async {
    final req = context.request;
    final path = req.uri.path;

    // Verbatim support for Node.js feedback.js typo route
    if (req.method == HttpMethod.put) {
      final match = RegExp(
        r'^/api/(?:feedback|feature-request)/feature-requests([^/]+)$',
      ).firstMatch(path);
      if (match != null) {
        return _withRateLimit(
          context,
          () => _handleUpdateFeatureRequestTypo(context, match.group(1)!),
        );
      }
    }

    final dispatched = await _dispatchNestedRoute(context);
    if (dispatched != null) {
      return _attachRateLimit(context, dispatched);
    }

    return rateLimited(context);
  };
}

Future<Response> _withRateLimit(
  RequestContext context,
  Future<Response> Function() run,
) async {
  final rl = await RateLimiter.globalApi.check(context);
  if (rl.blockedResponse != null) return rl.blockedResponse!;
  final resp = await run();
  return rl.headers.isEmpty
      ? resp
      : resp.copyWith(headers: {...resp.headers, ...rl.headers});
}

Future<Response> _attachRateLimit(RequestContext context, Response resp) async {
  final rl = await RateLimiter.globalApi.check(context);
  if (rl.blockedResponse != null) return rl.blockedResponse!;
  return rl.headers.isEmpty
      ? resp
      : resp.copyWith(headers: {...resp.headers, ...rl.headers});
}

Future<Response?> _dispatchNestedRoute(RequestContext context) async {
  final req = context.request;
  final method = req.method;
  final path = req.uri.path;

  // CamelCase alias collisions
  if (method == HttpMethod.get && path == '/api/products/getProduct') {
    return handleGetProduct(context);
  }
  if (method == HttpMethod.post && path == '/api/user/requestOtp') {
    return user_req_otp.onRequest(context);
  }

  // Support
  if (method == HttpMethod.get) {
    final m = RegExp(r'^/api/support/get-messages/([^/]+)$').firstMatch(path);
    if (m != null) return support_get_msgs.onRequest(context, m.group(1)!);
  }

  // Feedback / Feature-Request
  if (method == HttpMethod.get &&
      (path == '/api/feedback/admin/list' ||
          path == '/api/feature-request/admin/list')) {
    return fr_admin_list.onRequest(context);
  }
  if (method == HttpMethod.put) {
    final m = RegExp(r'^/api/(?:feedback|feature-request)/admin/status/([^/]+)$')
        .firstMatch(path);
    if (m != null) return fr_admin_status.onRequest(context, m.group(1)!);
  }
  if (method == HttpMethod.delete) {
    final m = RegExp(r'^/api/(?:feedback|feature-request)/admin/([^/]+)$')
        .firstMatch(path);
    if (m != null) return fb_admin_delete.onRequest(context, m.group(1)!);
  }

  // Brands
  if (method == HttpMethod.get) {
    final m = RegExp(r'^/api/brands/([^/]+)/([^/]+)/models$').firstMatch(path);
    if (m != null) {
      return brand_models.onRequest(
        context,
        Uri.decodeComponent(m.group(1)!),
        Uri.decodeComponent(m.group(2)!),
      );
    }
  }

  // App Guide Video
  if (method == HttpMethod.patch) {
    final m = RegExp(r'^/api/app-guide-video/visibility/([^/]+)$').firstMatch(path);
    if (m != null) return agv_vis.onRequest(context, m.group(1)!);
  }
  if (method == HttpMethod.delete) {
    final m = RegExp(r'^/api/app-guide-video/delete/([^/]+)$').firstMatch(path);
    if (m != null) return agv_delete.onRequest(context, m.group(1)!);
  }
  if (method == HttpMethod.put) {
    final m = RegExp(r'^/api/app-guide-video/update/([^/]+)$').firstMatch(path);
    if (m != null) return agv_update.onRequest(context, m.group(1)!);
  }

  // User
  if (method == HttpMethod.get) {
    final m = RegExp(r'^/api/user/get-sub-product-type/([^/]+)$').firstMatch(path);
    if (m != null) return user_sub_pt.onRequest(context, m.group(1)!);
  }

  // Products (singular & plural)
  if (method == HttpMethod.get) {
    final fav = RegExp(r'^/api/products?/getFavoriteProduct/([^/]+)$').firstMatch(path);
    if (fav != null) return prod_fav.onRequest(context, fav.group(1)!);
    final spt = RegExp(r'^/api/products?/get-product-sub-type-by-id/([^/]+)$')
        .firstMatch(path);
    if (spt != null) return prod_sub_type.onRequest(context, spt.group(1)!);
  }
  if (method == HttpMethod.delete) {
    final sd = RegExp(r'^/api/products?/softDelete/([^/]+)/([^/]+)$').firstMatch(path);
    if (sd != null) {
      return prod_soft_del.onRequest(
        context,
        Uri.decodeComponent(sd.group(1)!),
        Uri.decodeComponent(sd.group(2)!),
      );
    }
  }

  // Chat
  if (method == HttpMethod.get) {
    final m1 = RegExp(r'^/api/chat/get-all-messages/([^/]+)$').firstMatch(path);
    if (m1 != null) return chat_all_msgs.onRequest(context, m1.group(1)!);
    final m2 = RegExp(r'^/api/chat/get-all-conversations/([^/]+)$').firstMatch(path);
    if (m2 != null) return chat_all_convs.onRequest(context, m2.group(1)!);
    final m3 = RegExp(r'^/api/chat/get-conversation/([^/]+)$').firstMatch(path);
    if (m3 != null) return chat_one_conv.onRequest(context, m3.group(1)!);
  }
  if (method == HttpMethod.delete) {
    final dc = RegExp(r'^/api/chat/delete-conversation/([^/]+)$').firstMatch(path);
    if (dc != null) return chat_del_conv.onRequest(context, dc.group(1)!);
    final dm = RegExp(r'^/api/chat/delete-message/([^/]+)$').firstMatch(path);
    if (dm != null) return chat_del_msg.onRequest(context, dm.group(1)!);
  }

  // Home Banners
  if (path == '/api/home/banner' && method == HttpMethod.post) {
    return home_banner.onRequest(context);
  }
  {
    final bc = RegExp(r'^/api/home/banner/([^/]+)/click$').firstMatch(path);
    if (bc != null && method == HttpMethod.post) {
      return home_banner_click.onRequest(context, bc.group(1)!);
    }
    final br = RegExp(r'^/api/home/banner/repost/([^/]+)$').firstMatch(path);
    if (br != null && method == HttpMethod.post) {
      return home_banner_repost.onRequest(context, br.group(1)!);
    }
    final bq = RegExp(r'^/api/home/banner/([^/]+)/queue/([^/]+)$').firstMatch(path);
    if (bq != null && (method == HttpMethod.put || method == HttpMethod.delete)) {
      return home_banner_queue.onRequest(context, bq.group(1)!, bq.group(2)!);
    }
    final bid = RegExp(r'^/api/home/banner/([^/]+)$').firstMatch(path);
    if (bid != null &&
        (method == HttpMethod.put || method == HttpMethod.delete)) {
      return home_banner_id.onRequest(context, bid.group(1)!);
    }
  }

  // Admin Nested Routes
  if (path == '/api/admin/subadmin/create') return admin_subadmin_create.onRequest(context);
  if (path == '/api/admin/subadmin/all') return admin_subadmin_all.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/subadmin/([^/]+)$').firstMatch(path);
    if (m != null) return admin_subadmin_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/permissions') return admin_perm.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/permissions/([^/]+)$').firstMatch(path);
    if (m != null) return admin_perm_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/sub-product-types') return admin_spt.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/sub-product-types/([^/]+)$').firstMatch(path);
    if (m != null) return admin_spt_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/product-types') return admin_pt.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/product-types/([^/]+)$').firstMatch(path);
    if (m != null) return admin_pt_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/occupations') return admin_occ.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/occupations/([^/]+)$').firstMatch(path);
    if (m != null) return admin_occ_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/form-metadata') return admin_fm.onRequest(context);
  if (path == '/api/admin/form-metadata/reorder') return admin_fm_reorder.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/form-metadata/([^/]+)$').firstMatch(path);
    if (m != null) return admin_fm_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/category-restrictions') return admin_cat_rest.onRequest(context);

  if (path == '/api/admin/user-category-permissions') {
    return admin_ucp_index.onRequest(context);
  }
  {
    final m = RegExp(r'^/api/admin/user-category-permissions/([^/]+)$').firstMatch(path);
    if (m != null) return admin_ucp_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/product-categories') return admin_pc.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/product-categories/([^/]+)$').firstMatch(path);
    if (m != null) return admin_pc_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/brands/bulk-seed') return admin_brands_bulk_seed.onRequest(context);
  if (path == '/api/admin/brands/approve-model') return admin_brands_approve.onRequest(context);
  if (path == '/api/admin/brands') return admin_brands.onRequest(context);
  {
    final m = RegExp(r'^/api/admin/brands/([^/]+)$').firstMatch(path);
    if (m != null) return admin_brands_id.onRequest(context, m.group(1)!);
  }

  if (path == '/api/admin/audit-logs/stats') return admin_audit_stats.onRequest(context);
  if (path == '/api/admin/audit-logs') return admin_audit_logs.onRequest(context);

  return null;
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
      body: {'status': 'fail', 'message': 'Invalid feature request ID.'},
    );
  }

  var body = <String, dynamic>{};
  try {
    final json = await context.request.json();
    body = json is Map<String, dynamic>
        ? json
        : Map<String, dynamic>.from(json as Map);
  } catch (_) {}

  final mongo = MongoClient.instance;
  if (!mongo.isConnected) await mongo.connect();
  final col = mongo.collection('featurerequests');

  final existing = await col.findOne(where.id(id));
  if (existing == null) {
    return Response.json(
      statusCode: HttpStatus.notFound,
      body: {'status': 'fail', 'message': 'Feature request not found'},
    );
  }

  final modifier = modify.set('updatedAt', DateTime.now().toUtc());
  for (final key in ['title', 'description', 'status', 'priority', 'category']) {
    if (body.containsKey(key) && body[key] != null) {
      modifier.set(key, body[key]);
    }
  }

  await col.updateOne(where.id(id), modifier);
  final updated = await col.findOne(where.id(id));

  return Response.json(
    body: {
      'success': true,
      'data': _serializeDoc(updated ?? existing),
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
