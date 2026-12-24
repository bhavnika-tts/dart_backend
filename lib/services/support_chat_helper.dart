import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Shared serialization & population helpers for `/api/support/*` routes
/// matching `new_backend/controller/support_chat.js` verbatim.
class SupportChatHelper {
  static String getLast(dynamic val) {
    if (val is List && val.isNotEmpty) return val.last?.toString() ?? '';
    return val?.toString() ?? '';
  }

  static Map<String, dynamic> serialize(dynamic value) {
    if (value is Map) {
      return _serializeMap(Map<String, dynamic>.from(value));
    }
    return <String, dynamic>{};
  }

  static Map<String, dynamic> _serializeMap(Map<String, dynamic> doc) {
    final out = <String, dynamic>{};
    doc.forEach((k, v) {
      out[k] = _serializeValue(v);
    });
    return out;
  }

  static dynamic _serializeValue(dynamic v) {
    if (v is ObjectId) return v.toHexString();
    if (v is DateTime) return v.toUtc().toIso8601String();
    if (v is Map) return _serializeMap(Map<String, dynamic>.from(v));
    if (v is List) return v.map(_serializeValue).toList();
    return v;
  }

  static Future<Map<String, dynamic>?> populateAdminSummary(
    dynamic adminId,
  ) async {
    final objId = ModelHelpers.toObjectId(adminId);
    if (objId == null) return null;
    final admin = await MongoClient.instance
        .collection('admins')
        .findOne(where.id(objId).fields(['fName', 'lName', 'email', 'profileImage']));
    if (admin == null) return null;
    return _serializeMap(admin);
  }

  static Future<Map<String, dynamic>?> populateUserSummary(
    dynamic userId,
  ) async {
    final objId = ModelHelpers.toObjectId(userId);
    if (objId == null) return null;
    final user = await MongoClient.instance.collection('users').findOne(
          where.id(objId).fields(
            ['fName', 'mName', 'lName', 'email', 'profileImage', 'phone'],
          ),
        );
    if (user == null) return null;
    final mapped = _serializeMap(user);
    mapped['fName'] = getLast(mapped['fName']);
    mapped['mName'] = getLast(mapped['mName']);
    mapped['lName'] = getLast(mapped['lName']);
    mapped['profileImage'] = getLast(mapped['profileImage']);
    mapped['phone'] = getLast(mapped['phone']);
    return mapped;
  }

  static Future<Map<String, dynamic>?> populateLastMessage(
    dynamic msgId,
  ) async {
    final objId = ModelHelpers.toObjectId(msgId);
    if (objId == null) return null;
    final msg = await MongoClient.instance
        .collection('supportmessages')
        .findOne(where.id(objId));
    if (msg == null) return null;
    return _serializeMap(msg);
  }

  static Future<Map<String, dynamic>> populateChat(
    Map<String, dynamic> chat, {
    bool includeUser = false,
    bool includeLastMessage = true,
  }) async {
    final out = _serializeMap(chat);
    if (chat['assignedTo'] != null) {
      out['assignedTo'] = await populateAdminSummary(chat['assignedTo']);
    }
    if (includeUser && chat['userId'] != null) {
      out['userId'] = await populateUserSummary(chat['userId']);
    }
    if (includeLastMessage && chat['lastMessage'] != null) {
      out['lastMessage'] = await populateLastMessage(chat['lastMessage']);
    }
    return out;
  }

  static Future<Map<String, dynamic>> populateMessage(
    Map<String, dynamic> msg,
  ) async {
    final out = _serializeMap(msg);
    if (msg['adminSenderId'] != null) {
      out['adminSenderId'] = await populateAdminSummary(msg['adminSenderId']);
    }
    return out;
  }
}
