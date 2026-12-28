import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/db/mongo_client.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';
import 'package:dart_frog_backend/core/security/jwt_service.dart';
import 'package:dart_frog_backend/models/model_helpers.dart';
import 'package:dart_frog_backend/services/imagekit_service.dart';
import 'package:dart_frog_web_socket/dart_frog_web_socket.dart';
import 'package:mongo_dart/mongo_dart.dart';
import 'package:uuid/uuid.dart';

/// Engine.IO v4 / Socket.IO v4 wire-protocol adapter for Dart Frog.
///
/// Supports:
/// - `GET /socket.io/?EIO=4&transport=polling` (handshake + long-poll drain)
/// - `POST /socket.io/?EIO=4&transport=polling&sid=<sid>` (inbound frames)
/// - `GET /socket.io/?EIO=4&transport=websocket` (direct WS or upgrade)
/// - Full Socket.IO v4 framing: `0` open, `1` close, `2` ping, `3` pong,
///   `40` connect, `41` disconnect, `42["event", data]` event, `43<id>[...]` ack
/// - Exact event & room parity with `new_backend/src/sockets/handlers/*`
class SocketIoAdapter {
  SocketIoAdapter._();

  static final SocketIoAdapter instance = SocketIoAdapter._();
  static const _uuid = Uuid();

  static const int pingIntervalMs = 25000;
  static const int pingTimeoutMs = 20000;
  static const String _pubSubChannel = 'socketio:events';

  final String _instanceId = _uuid.v4();
  bool _pubSubInitialized = false;

  final Map<String, _SocketIoSession> _sessions = {};
  final Map<String, Set<String>> _roomMembers = {};
  final Map<String, Set<String>> _userSockets = {};

  /// Lazily subscribes to the Redis Pub/Sub channel for multi-instance fan-out.
  /// Safe to call on every request; gracefully falls back to single-instance mode.
  void ensurePubSub() {
    if (_pubSubInitialized) return;
    _pubSubInitialized = true;
    unawaited(
      RedisService.instance.subscribe(_pubSubChannel, _handlePubSubMessage),
    );
  }

  void _handlePubSubMessage(String raw) {
    try {
      final msg = jsonDecode(raw) as Map<String, dynamic>;
      if (msg['origin'] == _instanceId) return; // Already delivered locally
      final type = msg['type']?.toString();
      final event = msg['event']?.toString();
      if (event == null || event.isEmpty) return;
      final data = msg['data'];

      if (type == 'room') {
        final room = msg['room']?.toString();
        if (room != null && room.isNotEmpty) {
          emitToRoom(room, event, data, fromPubSub: true);
        }
      } else if (type == 'broadcast') {
        broadcastEvent(event, data, fromPubSub: true);
      }
    } catch (_) {
      // Ignore malformed Pub/Sub payloads
    }
  }

  /// Main HTTP/WebSocket entry handler for `/socket.io/`.
  Future<Response> handleRequest(RequestContext context) async {
    ensurePubSub();
    final req = context.request;
    final query = req.uri.queryParameters;
    final transport = query['transport'] ?? 'polling';
    final sid = query['sid'];

    if (req.method == HttpMethod.options) {
      return Response(
        headers: _corsHeaders(req.headers['origin']),
      );
    }

    if (transport == 'websocket') {
      return _handleWebSocket(context, sid: sid, query: query);
    }

    // HTTP Long-Polling transport
    if (req.method == HttpMethod.get) {
      if (sid == null || sid.isEmpty) {
        return _handlePollingHandshake(context, query);
      }
      return _handlePollingGet(context, sid);
    }

    if (req.method == HttpMethod.post) {
      if (sid == null || sid.isEmpty) {
        return Response.json(
          statusCode: HttpStatus.badRequest,
          body: {'code': 1, 'message': 'Session ID unknown'},
          headers: _corsHeaders(req.headers['origin']),
        );
      }
      return _handlePollingPost(context, sid);
    }

    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  Response _handlePollingHandshake(
    RequestContext context,
    Map<String, String> query,
  ) {
    final sid = _uuid.v4().replaceAll('-', '').substring(0, 20);
    final userId = _resolveUserId(query, context.request.headers['authorization']);
    final session = _createSession(sid, userId: userId);

    final openPayload = jsonEncode({
      'sid': sid,
      'upgrades': ['websocket'],
      'pingInterval': pingIntervalMs,
      'pingTimeout': pingTimeoutMs,
      'maxPayload': 1000000,
    });

    // Mark session alive & schedule stale cleanup if client never connects
    session.touch();

    return Response(
      body: '0$openPayload',
      headers: {
        ..._corsHeaders(context.request.headers['origin']),
        'Content-Type': 'text/plain; charset=UTF-8',
      },
    );
  }

  Future<Response> _handlePollingGet(RequestContext context, String sid) async {
    final session = _sessions[sid];
    if (session == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'code': 1, 'message': 'Session ID unknown'},
        headers: _corsHeaders(context.request.headers['origin']),
      );
    }
    session.touch();

    // If packets are queued, flush immediately using Engine.IO v4 RS separator (\x1e)
    if (session.pollingQueue.isNotEmpty) {
      final batch = session.pollingQueue.join('\x1e');
      session.pollingQueue.clear();
      return Response(
        body: batch,
        headers: {
          ..._corsHeaders(context.request.headers['origin']),
          'Content-Type': 'text/plain; charset=UTF-8',
        },
      );
    }

    // Otherwise wait briefly for an outgoing packet or respond with noop (`6`)
    final completer = Completer<String>();
    session.waitingPoller = completer;
    Timer(const Duration(seconds: 20), () {
      if (!completer.isCompleted) {
        completer.complete('6');
      }
    });

    final payload = await completer.future;
    if (identical(session.waitingPoller, completer)) {
      session.waitingPoller = null;
    }

    return Response(
      body: payload,
      headers: {
        ..._corsHeaders(context.request.headers['origin']),
        'Content-Type': 'text/plain; charset=UTF-8',
      },
    );
  }

  Future<Response> _handlePollingPost(RequestContext context, String sid) async {
    final session = _sessions[sid];
    if (session == null) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'code': 1, 'message': 'Session ID unknown'},
        headers: _corsHeaders(context.request.headers['origin']),
      );
    }
    session.touch();

    final body = await context.request.body();
    if (body.isNotEmpty) {
      final packets = body.split('\x1e');
      for (final pkt in packets) {
        if (pkt.isNotEmpty) {
          _handleEngineIoPacket(session, pkt);
        }
      }
    }

    return Response(
      body: 'ok',
      headers: {
        ..._corsHeaders(context.request.headers['origin']),
        'Content-Type': 'text/plain; charset=UTF-8',
      },
    );
  }

  Future<Response> _handleWebSocket(
    RequestContext context, {
    required String? sid,
    required Map<String, String> query,
  }) async {
    final handler = webSocketHandler((channel, protocol) {
      final isUpgrade = sid != null && _sessions.containsKey(sid);
      final effectiveSid =
          isUpgrade ? sid : _uuid.v4().replaceAll('-', '').substring(0, 20);
      final userId =
          _resolveUserId(query, context.request.headers['authorization']);

      final session = isUpgrade
          ? _sessions[effectiveSid]!
          : _createSession(effectiveSid, userId: userId);
      session
        ..channel = channel
        ..touch();

      if (!isUpgrade) {
        // Direct WebSocket connection: send Engine.IO v4 open packet
        final openPayload = jsonEncode({
          'sid': effectiveSid,
          'upgrades': <String>[],
          'pingInterval': pingIntervalMs,
          'pingTimeout': pingTimeoutMs,
          'maxPayload': 1000000,
        });
        _sendRaw(session, '0$openPayload');
      }

      // Start server-side Engine.IO ping keepalive
      session.pingTimer?.cancel();
      session.pingTimer = Timer.periodic(
        const Duration(milliseconds: pingIntervalMs),
        (_) => _sendRaw(session, '2'),
      );

      channel.stream.listen(
        (data) {
          final raw = data is String ? data : utf8.decode(data as List<int>);
          if (isUpgrade && raw == '2probe') {
            _sendRaw(session, '3probe');
            return;
          }
          if (isUpgrade && raw == '5') {
            // Upgrade complete — flush any queued polling packets
            if (session.pollingQueue.isNotEmpty) {
              for (final pkt in List<String>.from(session.pollingQueue)) {
                _sendRaw(session, pkt);
              }
              session.pollingQueue.clear();
            }
            return;
          }
          _handleEngineIoPacket(session, raw);
        },
        onDone: () => _handleDisconnect(session),
        onError: (_) => _handleDisconnect(session),
      );
    });

    return handler(context);
  }

  _SocketIoSession _createSession(String sid, {String? userId}) {
    final session = _SocketIoSession(sid: sid, userId: userId);
    _sessions[sid] = session;

    if (userId != null && userId.isNotEmpty) {
      _registerUserPresence(session, userId);
    }

    return session;
  }

  void _registerUserPresence(_SocketIoSession session, String userId) {
    session.userId = userId;
    _userSockets.putIfAbsent(userId, () => <String>{}).add(session.sid);
    joinRoom(session.sid, 'user-$userId');

    // Non-blocking DB online status update
    final userObjId = ModelHelpers.toObjectId(userId);
    if (userObjId != null && MongoClient.instance.isConnected) {
      unawaited(
        MongoClient.instance
            .collection('users')
            .updateOne(
              where.id(userObjId),
              modify
                  .set('isOnline', true)
                  .set('lastSeen', DateTime.now().toUtc()),
            )
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }

    broadcastEvent(
      'user_status_change',
      {
        'userId': userId,
        'isOnline': true,
        'lastSeen': DateTime.now().toUtc().toIso8601String(),
      },
      excludeSid: session.sid,
    );
  }

  void _handleEngineIoPacket(_SocketIoSession session, String raw) {
    session.touch();
    if (raw.isEmpty) return;

    final engineType = raw[0];
    switch (engineType) {
      case '1': // CLOSE
        _handleDisconnect(session);
      case '2': // PING -> PONG
        _sendRaw(session, '3');
      case '3': // PONG
        break;
      case '4': // MESSAGE (Socket.IO packet)
        _handleSocketIoPacket(session, raw.substring(1));
    }
  }

  void _handleSocketIoPacket(_SocketIoSession session, String sio) {
    if (sio.isEmpty) return;
    final sioType = sio[0];

    switch (sioType) {
      case '0': // CONNECT (e.g. `40` or `40{"token":"..."}`)
        if (sio.length > 1) {
          try {
            final auth = jsonDecode(sio.substring(1));
            if (auth is Map) {
              final token = auth['token']?.toString();
              if (token != null && token.isNotEmpty) {
                final claims = JwtService.instance.verifyAuthHeader(token);
                if (claims != null &&
                    (session.userId == null || session.userId!.isEmpty)) {
                  _registerUserPresence(session, claims.userId);
                }
              }
            }
          } catch (_) {}
        }
        _sendRaw(session, '40${jsonEncode({'sid': session.sid})}');

      case '1': // DISCONNECT
        _handleDisconnect(session);

      case '2': // EVENT (`42["event", data]` or `42<ackId>["event", data]`)
        var rest = sio.substring(1);
        final idMatch = RegExp(r'^(\d+)').firstMatch(rest);
        final ackId = idMatch?.group(1);
        if (ackId != null) {
          rest = rest.substring(ackId.length);
        }
        try {
          final parsed = jsonDecode(rest);
          if (parsed is List && parsed.isNotEmpty) {
            final event = parsed[0]?.toString() ?? '';
            final data = parsed.length > 1 ? parsed[1] : null;
            _handleEvent(session, event, data, ackId: ackId);
          }
        } catch (_) {}
    }
  }

  void _handleEvent(
    _SocketIoSession session,
    String event,
    dynamic data, {
    String? ackId,
  }) {
    final map = data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};

    switch (event) {
      case 'join_room' || 'joinRoom':
        final room = map['conversationId']?.toString() ??
            map['room']?.toString() ??
            (data is String ? data : '');
        if (room.isNotEmpty) {
          joinRoom(session.sid, room);
          _emitToSession(session, event, {
            'message': 'User successfully registered to Room',
            'conversationId': room,
          });
        }

      case 'leave_room' || 'leaveRoom' || 'exitRoom':
        final room = map['conversationId']?.toString() ??
            map['room']?.toString() ??
            (data is String ? data : '');
        if (room.isNotEmpty) {
          leaveRoom(session.sid, room);
          _emitToSession(session, 'exitRoomSuccess', {
            'message': 'User successfully exited from Room',
          });
        }

      case 'join_admin_support' || 'joinAdminSupport' || 'join_admin' || 'joinAdmin':
        joinRoom(session.sid, 'admin-support');
        joinRoom(session.sid, 'admin');

      case 'leave_admin_support' || 'leaveAdminSupport' || 'leave_admin' || 'leaveAdmin':
        leaveRoom(session.sid, 'admin-support');
        leaveRoom(session.sid, 'admin');

      case 'message_delivered':
        final messageId = map['messageId']?.toString() ?? '';
        final chatId = map['chatId']?.toString() ?? '';
        final senderId = map['senderId']?.toString() ?? '';
        if (messageId.isNotEmpty && MongoClient.instance.isConnected) {
          final objId = ModelHelpers.toObjectId(messageId);
          if (objId != null) {
            unawaited(
              MongoClient.instance
                  .collection('chats')
                  .updateOne(
                    where.id(objId),
                    modify
                        .set('status', 'delivered')
                        .set('updatedAt', DateTime.now().toUtc()),
                  )
                  .then<void>((_) {}, onError: (Object _) {}),
            );
          }
        }
        if (senderId.isNotEmpty) {
          emitToRoom('user-$senderId', 'message_status_update', {
            'messageId': messageId,
            'chatId': chatId,
            'status': 'delivered',
          });
        }

      case 'message_read':
        final chatId = map['chatId']?.toString() ?? '';
        final readByUserId = map['userId']?.toString() ?? session.userId ?? '';
        final senderId = map['senderId']?.toString() ?? '';
        if (chatId.isNotEmpty &&
            readByUserId.isNotEmpty &&
            MongoClient.instance.isConnected) {
          final convObjId = ModelHelpers.toObjectId(chatId);
          final readerObjId = ModelHelpers.toObjectId(readByUserId);
          if (convObjId != null && readerObjId != null) {
            unawaited(
              MongoClient.instance
                  .collection('chats')
                  .updateMany(
                    where.eq('conversationId', convObjId).ne('senderId', readerObjId),
                    modify.set('status', 'read'),
                  )
                  .then<void>((_) {}, onError: (Object _) {}),
            );
          }
        }
        if (senderId.isNotEmpty) {
          emitToRoom('user-$senderId', 'messages_read', {
            'chatId': chatId,
            'readByUserId': readByUserId,
          });
        }

      case 'typing':
        final chatId = map['chatId']?.toString() ?? '';
        final recipientId = map['recipientId']?.toString() ?? '';
        final userId = map['userId']?.toString() ?? session.userId ?? '';
        if (recipientId.isNotEmpty) {
          emitToRoom('user-$recipientId', 'typing', {
            'chatId': chatId,
            'userId': userId,
          });
        }

      case 'stop_typing':
        final chatId = map['chatId']?.toString() ?? '';
        final recipientId = map['recipientId']?.toString() ?? '';
        final userId = map['userId']?.toString() ?? session.userId ?? '';
        if (recipientId.isNotEmpty) {
          emitToRoom('user-$recipientId', 'stop_typing', {
            'chatId': chatId,
            'userId': userId,
          });
        }
    }

    if (ackId != null) {
      _sendRaw(session, '43$ackId${jsonEncode([{'ok': true}])}');
    }
  }

  void _handleDisconnect(_SocketIoSession session) {
    if (!_sessions.containsKey(session.sid)) return;
    _sessions.remove(session.sid);
    session.pingTimer?.cancel();
    try {
      session.channel?.sink.close();
    } catch (_) {}

    if (session.waitingPoller != null && !session.waitingPoller!.isCompleted) {
      session.waitingPoller!.complete('1');
    }

    for (final members in _roomMembers.values) {
      members.remove(session.sid);
    }

    final userId = session.userId;
    if (userId != null && userId.isNotEmpty) {
      final sockets = _userSockets[userId];
      sockets?.remove(session.sid);
      if (sockets == null || sockets.isEmpty) {
        _userSockets.remove(userId);
        final userObjId = ModelHelpers.toObjectId(userId);
        if (userObjId != null && MongoClient.instance.isConnected) {
          unawaited(
            MongoClient.instance
                .collection('users')
                .updateOne(
                  where.id(userObjId),
                  modify
                      .set('isOnline', false)
                      .set('lastSeen', DateTime.now().toUtc()),
                )
                .then<void>((_) {}, onError: (Object _) {}),
          );
        }
        broadcastEvent('user_status_change', {
          'userId': userId,
          'isOnline': false,
          'lastSeen': DateTime.now().toUtc().toIso8601String(),
        });
      }
    }
  }

  void joinRoom(String sid, String roomName) {
    _roomMembers.putIfAbsent(roomName, () => <String>{}).add(sid);
  }

  void leaveRoom(String sid, String roomName) {
    _roomMembers[roomName]?.remove(sid);
  }

  /// Emits an event to all Socket.IO v4 clients in [roomName].
  /// Publishes to Redis Pub/Sub so other replicas deliver to their local sockets.
  void emitToRoom(
    String roomName,
    String event,
    dynamic data, {
    bool fromPubSub = false,
  }) {
    final signed = ImageKitService.instance.signImageKitUrls(data);

    final members = _roomMembers[roomName];
    if (members != null && members.isNotEmpty) {
      final frame = '42${jsonEncode([event, signed])}';
      for (final sid in List<String>.from(members)) {
        final s = _sessions[sid];
        if (s != null) _sendRaw(s, frame);
      }
    }

    if (!fromPubSub) {
      unawaited(
        RedisService.instance.publish(
          _pubSubChannel,
          jsonEncode({
            'origin': _instanceId,
            'type': 'room',
            'room': roomName,
            'event': event,
            'data': data,
          }),
        ),
      );
    }
  }

  /// Broadcasts an event to all connected Socket.IO v4 clients.
  /// Publishes to Redis Pub/Sub so other replicas deliver to their local sockets.
  void broadcastEvent(
    String event,
    dynamic data, {
    String? excludeSid,
    bool fromPubSub = false,
  }) {
    if (_sessions.isNotEmpty) {
      final signed = ImageKitService.instance.signImageKitUrls(data);
      final frame = '42${jsonEncode([event, signed])}';
      for (final entry in _sessions.entries) {
        if (excludeSid != null && entry.key == excludeSid) continue;
        _sendRaw(entry.value, frame);
      }
    }

    if (!fromPubSub) {
      unawaited(
        RedisService.instance.publish(
          _pubSubChannel,
          jsonEncode({
            'origin': _instanceId,
            'type': 'broadcast',
            'event': event,
            'data': data,
          }),
        ),
      );
    }
  }

  void _emitToSession(_SocketIoSession session, String event, dynamic data) {
    final signed = ImageKitService.instance.signImageKitUrls(data);
    _sendRaw(session, '42${jsonEncode([event, signed])}');
  }

  void _sendRaw(_SocketIoSession session, String frame) {
    final ch = session.channel;
    if (ch != null) {
      try {
        ch.sink.add(frame);
        return;
      } catch (_) {}
    }

    if (session.waitingPoller != null && !session.waitingPoller!.isCompleted) {
      session.waitingPoller!.complete(frame);
      session.waitingPoller = null;
    } else {
      session.pollingQueue.add(frame);
    }
  }

  String? _resolveUserId(Map<String, String> query, String? authHeader) {
    final qUserId = query['userId']?.trim();
    if (qUserId != null && qUserId.isNotEmpty) return qUserId;
    final token = query['token'] ?? authHeader;
    if (token != null && token.isNotEmpty) {
      final claims = JwtService.instance.verifyAuthHeader(token);
      if (claims != null) return claims.userId;
    }
    return null;
  }

  Map<String, String> _corsHeaders(String? origin) => {
        'Access-Control-Allow-Origin': origin ?? '*',
        'Access-Control-Allow-Credentials': 'true',
        'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
        'Access-Control-Allow-Headers': '*',
      };
}

class _SocketIoSession {
  _SocketIoSession({required this.sid, this.userId});

  final String sid;
  String? userId;
  WebSocketChannel? channel;
  Timer? pingTimer;
  DateTime lastActivity = DateTime.now();
  final List<String> pollingQueue = [];
  Completer<String>? waitingPoller;

  void touch() {
    lastActivity = DateTime.now();
  }
}
