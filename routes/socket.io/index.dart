import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/services/socketio_adapter.dart';

/// Mounts the Engine.IO v4 / Socket.IO v4 endpoint at `/socket.io/`.
Future<Response> onRequest(RequestContext context) =>
    SocketIoAdapter.instance.handleRequest(context);
