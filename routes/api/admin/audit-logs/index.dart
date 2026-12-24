import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/auth/permission_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/admin_audit_log.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `GET /api/admin/audit-logs`.
/// Supports query params: `action`, `adminId`, `status`, `search`, `startDate`, `endDate`, `page`, `limit`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticateAdmin(context);
  if (!auth.isOk) return auth.errorResponse!;

  final denied = PermissionMiddleware.requireSuperadmin(auth);
  if (denied != null) return denied;

  try {
    final query = context.request.uri.queryParameters;
    final limit = (int.tryParse(query['limit'] ?? '20') ?? 20).clamp(1, 200);
    final page = (int.tryParse(query['page'] ?? '1') ?? 1).clamp(1, 100000);
    final skip = (page - 1) * limit;

    var selector = where;
    final filterMap = <String, dynamic>{};

    final action = query['action']?.trim();
    if (action != null && action.isNotEmpty) {
      selector = selector.eq('action', action);
      filterMap['action'] = action;
    }

    final adminId = query['adminId']?.trim();
    if (adminId != null && adminId.isNotEmpty) {
      final objId = ModelHelpers.toObjectId(adminId);
      if (objId != null) {
        selector = selector.eq('adminId', objId);
        filterMap['adminId'] = objId;
      }
    }

    final status = query['status']?.trim();
    if (status != null && status.isNotEmpty) {
      selector = selector.eq('status', status);
      filterMap['status'] = status;
    }

    final startDate = DateTime.tryParse(query['startDate']?.trim() ?? '');
    if (startDate != null) {
      selector = selector.gte('createdAt', startDate.toUtc());
      final existing = filterMap['createdAt'] as Map<String, dynamic>? ?? {};
      existing[r'$gte'] = startDate.toUtc();
      filterMap['createdAt'] = existing;
    }

    final endDate = DateTime.tryParse(query['endDate']?.trim() ?? '');
    if (endDate != null) {
      selector = selector.lte('createdAt', endDate.toUtc());
      final existing = filterMap['createdAt'] as Map<String, dynamic>? ?? {};
      existing[r'$lte'] = endDate.toUtc();
      filterMap['createdAt'] = existing;
    }

    final search = query['search']?.trim();
    if (search != null && search.isNotEmpty) {
      selector = selector.match('action', search, caseInsensitive: true);
      filterMap['action'] = {r'$regex': search, r'$options': 'i'};
    }

    final col = MongoClient.instance.collection('adminauditlogs');
    final total = await col.count(filterMap);
    final totalPages = (total / limit).ceil();

    final docs = await col
        .find(selector.sortBy('createdAt', descending: true).skip(skip).limit(limit))
        .toList();
    final logs = docs.map((d) => AdminAuditLog.fromBson(d).toJson()).toList();

    return Response.json(
      body: {
        'success': true,
        'logs': logs,
        'pagination': {
          'total': total,
          'page': page,
          'limit': limit,
          'totalPages': totalPages,
        },
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Failed to fetch audit logs', 'error': error.toString()},
    );
  }
}
