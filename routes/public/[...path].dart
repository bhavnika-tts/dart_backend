import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/config/env.dart';

/// Hardened static file handler matching Node.js `app.use("/public", express.static(...))`.
///
/// Includes:
/// - Canonical path-traversal protection (`403`)
/// - MIME type detection
/// - Cache-Control & Content-Length headers
Future<Response> onRequest(RequestContext context, String rawPath) async {
  if (context.request.method != HttpMethod.get &&
      context.request.method != HttpMethod.head) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  if (rawPath.isEmpty || rawPath.contains('\u0000')) {
    return Response.json(
      statusCode: HttpStatus.badRequest,
      body: {'error': 'Invalid path.'},
    );
  }

  final uploadsRoot = EnvConfig.instance.uploadsRoot;
  final baseDir = Directory(
    uploadsRoot.endsWith('public') ? uploadsRoot : '$uploadsRoot/public',
  );
  final fallbackDir = Directory('public');

  final root = baseDir.existsSync()
      ? baseDir
      : (fallbackDir.existsSync() ? fallbackDir : baseDir);

  final rootResolved = root.absolute.uri.normalizePath().toFilePath();
  final targetFile = File('$rootResolved/$rawPath');
  final targetResolved = targetFile.absolute.uri.normalizePath().toFilePath();

  // Prevent directory traversal outside public root
  if (!targetResolved.startsWith(rootResolved)) {
    return Response.json(
      statusCode: HttpStatus.forbidden,
      body: {'error': 'Access denied.'},
    );
  }

  if (!targetFile.existsSync()) {
    return Response.json(
      statusCode: HttpStatus.notFound,
      body: {'error': 'File not found.'},
    );
  }

  final stat = targetFile.statSync();
  if (stat.type != FileSystemEntityType.file) {
    return Response.json(
      statusCode: HttpStatus.forbidden,
      body: {'error': 'Access denied.'},
    );
  }

  final bytes = context.request.method == HttpMethod.head
      ? <int>[]
      : await targetFile.readAsBytes();

  return Response.bytes(
    body: bytes,
    headers: {
      'Content-Type': _mimeTypeForPath(targetResolved),
      'Content-Length': '${stat.size}',
      'Cache-Control': 'public, max-age=86400',
    },
  );
}

String _mimeTypeForPath(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
  if (lower.endsWith('.png')) return 'image/png';
  if (lower.endsWith('.gif')) return 'image/gif';
  if (lower.endsWith('.webp')) return 'image/webp';
  if (lower.endsWith('.svg')) return 'image/svg+xml';
  if (lower.endsWith('.ico')) return 'image/x-icon';
  if (lower.endsWith('.pdf')) return 'application/pdf';
  if (lower.endsWith('.mp4')) return 'video/mp4';
  if (lower.endsWith('.webm')) return 'video/webm';
  if (lower.endsWith('.mov')) return 'video/quicktime';
  if (lower.endsWith('.json')) return 'application/json';
  if (lower.endsWith('.css')) return 'text/css';
  if (lower.endsWith('.js')) return 'application/javascript';
  if (lower.endsWith('.txt')) return 'text/plain; charset=utf-8';
  if (lower.endsWith('.html')) return 'text/html; charset=utf-8';
  return 'application/octet-stream';
}
