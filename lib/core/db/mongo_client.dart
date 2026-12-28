import 'dart:async';
import 'dart:io';
import 'package:dart_frog_backend/core/config/env.dart';
import 'package:mongo_dart/mongo_dart.dart';

/// Resilient MongoDB connection manager wrapping `mongo_dart`.
class MongoClient {
  MongoClient({String? uri})
      : _rawUri = uri ?? Platform.environment['MONGO_URI_OVERRIDE'] ?? EnvConfig.instance.mongoDbUrl {
    _uri = _normalizeUri(_rawUri);
  }

  final String _rawUri;
  late final String _uri;
  Db? _db;
  Completer<Db>? _connectCompleter;

  static String _normalizeUri(String uri) {
    if (uri.isEmpty) return uri;
    var result = uri;
    final isAtlas = uri.contains('mongodb+srv://') || uri.contains('mongodb.net');
    if (isAtlas) {
      if (!result.contains('safeAtlas=')) {
        final sep = result.contains('?') ? '&' : '?';
        result = '$result${sep}safeAtlas=true';
      }
      if (!result.contains('tls=') && !result.contains('ssl=')) {
        final sep = result.contains('?') ? '&' : '?';
        result = '$result${sep}tls=true';
      }
    }
    return result;
  }

  Db get db {
    final currentDb = _db;
    if (currentDb == null || !currentDb.isConnected) {
      throw StateError('MongoDB is not connected. Call connect() first.');
    }
    return currentDb;
  }

  bool get isConnected => _db?.isConnected ?? false;

  /// Connect to MongoDB with singleton completer to serialize concurrent connections
  Future<Db> connect() async {
    if (_db != null && _db!.isConnected) {
      return _db!;
    }

    if (_connectCompleter != null && !_connectCompleter!.isCompleted) {
      return _connectCompleter!.future;
    }

    final completer = Completer<Db>();
    _connectCompleter = completer;

    try {
      print('🔄 Connecting to MongoDB: ${_sanitizeUri(_uri)}');
      if (_db != null) {
        try {
          await _db!.close();
        } catch (_) {}
        _db = null;
      }

      final caFile = Platform.environment['MONGO_TLS_CA_FILE'];
      final db = await Db.create(_uri);
      final isSecure = _uri.contains('mongodb+srv://') ||
          _uri.contains('tls=true') ||
          _uri.contains('ssl=true');
      await db.open(
        secure: isSecure,
        tlsCAFile: (isSecure && caFile != null && caFile.isNotEmpty && File(caFile).existsSync())
            ? caFile
            : null,
      );
      _db = db;
      print('✅ Connected to MongoDB successfully.');
      // Ensure hot-query indexes in the background without blocking startup
      unawaited(ensureIndexes(db));
      completer.complete(db);
      return db;
    } catch (e, st) {
      print('💥 MongoDB connection error: $e\n$st');
      completer.completeError(e);
      _connectCompleter = null;
      rethrow;
    }
  }

  /// Idempotently creates indexes for hot query paths.
  /// Errors (e.g. existing index with different options) are logged and ignored.
  Future<void> ensureIndexes(Db db) async {
    final specs = <({String collection, Map<String, dynamic> keys, String name})>[
      (
        collection: 'products',
        keys: {'isDeleted': 1, 'isActive': 1, 'categories': 1, 'createdAt': -1},
        name: 'idx_products_feed',
      ),
      (collection: 'products', keys: {'areaLatest': 1}, name: 'idx_products_area'),
      (collection: 'products', keys: {'cityLatest': 1}, name: 'idx_products_city'),
      (collection: 'products', keys: {'stateLatest': 1}, name: 'idx_products_state'),
      (collection: 'products', keys: {'userId': 1}, name: 'idx_products_user'),
      (collection: 'formmetadatas', keys: {'productType': 1}, name: 'idx_formmeta_pt'),
      (
        collection: 'subproducttypes',
        keys: {'productType': 1, 'isDeleted': 1},
        name: 'idx_subpt_pt_del',
      ),
    ];

    for (final spec in specs) {
      try {
        await db.collection(spec.collection).createIndex(
              keys: spec.keys,
              name: spec.name,
            );
      } catch (_) {
        // Ignore if index already exists or permissions restrict DDL
      }
    }
  }

  /// Get a collection by name
  DbCollection collection(String name) {
    return db.collection(name);
  }

  /// Disconnect cleanly
  Future<void> close() async {
    if (_db != null) {
      try {
        await _db!.close();
      } catch (_) {}
      _db = null;
      print('🔌 Closed MongoDB connection.');
    }
  }

  /// Sanitize URI for logging to avoid leaking password
  static String _sanitizeUri(String uri) {
    try {
      final parsed = Uri.parse(uri);
      if (parsed.userInfo.isNotEmpty) {
        return uri.replaceFirst(parsed.userInfo, '***:***');
      }
    } catch (_) {}
    return uri;
  }

  static MongoClient? _instance;
  static MongoClient get instance => _instance ??= MongoClient();
}
