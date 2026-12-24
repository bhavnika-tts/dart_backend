import 'dart:io';
import 'dart:typed_data';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/auth/auth_middleware.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/fcm_service.dart';
import 'package:dart_frog_backend/services/imagekit_service.dart';
import 'package:dart_frog_backend/services/socket_service.dart';
import 'package:dart_frog_backend/services/support_chat_helper.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Exact port of `POST /api/support/send-message`.
/// Accepts JSON or multipart (`image`), fields: `senderRole`, `content`, `type`, `userId`.
/// Returns `{ "message": "Message sent successfully", "data": <populatedMessage> }`.
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  final auth = await AuthMiddleware.authenticate(context);
  if (!auth.isOk) return auth.errorResponse!;

  try {
    final contentType = context.request.headers['content-type'] ?? '';
    var senderRole = 'user';
    String? content;
    var type = 'text';
    String? bodyUserId;
    List<int>? imageBytes;
    String? imageFileName;

    if (contentType.contains('multipart/form-data')) {
      final formData = await context.request.formData();
      final fields = formData.fields;
      senderRole = fields['senderRole']?.trim() ?? 'user';
      content = fields['content']?.trim();
      type = fields['type']?.trim() ?? 'text';
      bodyUserId = fields['userId']?.trim();
      final imgFile = formData.files['image'];
      if (imgFile != null) {
        imageBytes = await imgFile.readAsBytes();
        imageFileName = imgFile.name;
      }
    } else {
      final raw = await context.request.json();
      final body = raw is Map<String, dynamic>
          ? raw
          : Map<String, dynamic>.from(raw as Map);
      senderRole = body['senderRole']?.toString().trim() ?? 'user';
      content = body['content']?.toString();
      type = body['type']?.toString().trim() ?? 'text';
      bodyUserId = body['userId']?.toString().trim();
    }

    final targetUserId = (bodyUserId != null && bodyUserId.isNotEmpty)
        ? bodyUserId
        : auth.claims?.userId;

    if (targetUserId == null || targetUserId.isEmpty) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'User ID is required'},
      );
    }

    final userObjId = ModelHelpers.toObjectId(targetUserId);
    if (userObjId == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'message': 'User ID is required'},
      );
    }

    final mongo = MongoClient.instance;
    final chatsCol = mongo.collection('supportchats');
    final msgsCol = mongo.collection('supportmessages');
    final now = DateTime.now().toUtc();

    var chat = await chatsCol.findOne(where.eq('userId', userObjId));
    if (chat == null) {
      final newChat = <String, dynamic>{
        '_id': ObjectId(),
        'userId': userObjId,
        'status': 'open',
        'unreadCount': 0,
        'userUnreadCount': 0,
        'createdAt': now,
        'updatedAt': now,
      };
      await chatsCol.insertOne(newChat);
      chat = newChat;
    }

    final chatObjId = chat['_id'] as ObjectId;
    final adminSenderObjId =
        senderRole == 'admin' ? ModelHelpers.toObjectId(auth.claims?.userId) : null;

    var finalContent = content ?? '';
    if (type == 'image' && imageBytes != null && imageBytes.isNotEmpty) {
      String? uploadedUrl;
      try {
        uploadedUrl = await ImageKitService.instance.uploadBytes(
          bytes: Uint8List.fromList(imageBytes),
          fileName: imageFileName ?? 'support_img.jpg',
          folder: '/support/$targetUserId',
          prefix: 'support_img',
        );
      } catch (_) {}
      if (uploadedUrl == null || uploadedUrl.isEmpty) {
        return Response.json(
          statusCode: HttpStatus.internalServerError,
          body: {'message': 'Failed to upload image'},
        );
      }
      finalContent = uploadedUrl;
    }

    final newMsg = <String, dynamic>{
      '_id': ObjectId(),
      'chatId': chatObjId,
      'senderId': senderRole == 'user' ? userObjId : null,
      'adminSenderId': adminSenderObjId,
      'senderRole': senderRole,
      'content': finalContent,
      'type': type,
      'status': 'sent',
      'createdAt': now,
      'updatedAt': now,
    };
    await msgsCol.insertOne(newMsg);

    final chatUpdates = modify
        .set('lastMessage', newMsg['_id'])
        .set('updatedAt', now);

    if (senderRole == 'user') {
      final currentUnread = (chat['unreadCount'] as num?)?.toInt() ?? 0;
      chatUpdates.set('unreadCount', currentUnread + 1);
      final status = chat['status']?.toString();
      if (status == 'closed' || status == 'resolved') {
        chatUpdates.set('status', 'open');
      }
    } else if (senderRole == 'admin') {
      final currentUserUnread = (chat['userUnreadCount'] as num?)?.toInt() ?? 0;
      chatUpdates.set('userUnreadCount', currentUserUnread + 1);
      if (chat['status']?.toString() == 'open') {
        chatUpdates.set('status', 'in_progress');
      }
    }
    await chatsCol.updateOne(where.id(chatObjId), chatUpdates);

    final populated = await SupportChatHelper.populateMessage(newMsg);
    final chatIdStr = chatObjId.toHexString();

    // Real-time Socket broadcast
    SocketService.instance.emitToRoom(chatIdStr, 'support_message', populated);
    SocketService.instance.emitToRoom('user-$targetUserId', 'support_message', populated);
    SocketService.instance.emitToRoom(
      'admin-support',
      'support_message',
      {...populated, 'userId': targetUserId},
    );

    // Non-blocking fail-safe FCM push notification
    final preview = type == 'text' ? finalContent : '📷 Sent an image';
    if (senderRole == 'user') {
      final admins = await mongo
          .collection('admins')
          .find(where.ne('deviceToken', '').fields(['deviceToken']))
          .toList();
      final tokens = admins
          .map((a) => a['deviceToken']?.toString() ?? '')
          .where((t) => t.isNotEmpty)
          .toList();
      if (tokens.isNotEmpty) {
        final userDoc = await mongo.collection('users').findOne(where.id(userObjId));
        final fName = SupportChatHelper.getLast(userDoc?['fName']);
        final lName = SupportChatHelper.getLast(userDoc?['lName']);
        final rawName = '$fName $lName'.trim();
        final senderName = rawName.isEmpty ? 'User' : rawName;
        FcmService.instance.sendMulticastAsync(
          deviceTokens: tokens,
          title: 'Support Message',
          body: '$senderName: $preview',
          data: {
            'title': 'Support Message',
            'body': '$senderName: $preview',
            'type': 'support_message',
            'userId': targetUserId,
            'chatId': chatIdStr,
            'senderName': senderName,
          },
        );
      }
    } else if (senderRole == 'admin') {
      final userDoc = await mongo.collection('users').findOne(where.id(userObjId));
      final token = userDoc?['deviceToken']?.toString() ?? '';
      if (token.isNotEmpty) {
        var agentName = 'Support Agent';
        final adminSummary = populated['adminSenderId'];
        if (adminSummary is Map) {
          final fn = SupportChatHelper.getLast(adminSummary['fName']);
          if (fn.isNotEmpty) agentName = fn;
        }
        FcmService.instance.sendToDeviceAsync(
          deviceToken: token,
          title: agentName,
          body: preview,
          data: {
            'title': agentName,
            'body': preview,
            'type': 'support_message',
            'userId': targetUserId,
            'chatId': chatIdStr,
            'senderName': agentName,
          },
        );
      }
    }

    return Response.json(
      body: {
        'message': 'Message sent successfully',
        'data': populated,
      },
    );
  } catch (error) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'message': 'Internal server error'},
    );
  }
}
