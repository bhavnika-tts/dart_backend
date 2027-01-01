import 'dart:async';
import 'dart:convert';
import 'package:dart_frog_backend/core/config/env.dart';
import 'package:dart_frog_backend/core/redis/redis_client.dart';
import 'package:http/http.dart' as http;

/// Geocoding service providing:
/// - Forward geocoding (`address -> lat/lng`) via `GEOCODER_URL` (using `GEOCODER_API_KEY`)
/// - Reverse geocoding (`lat/lng -> address`) via OpenStreetMap Nominatim
///
/// Both operations cache results in Redis (or in-memory fallback) for 30 days
/// and fail safely with a short timeout so user flows are never blocked.
class GeocoderService {
  GeocoderService({
    EnvConfig? config,
    RedisService? redisService,
    http.Client? httpClient,
  })  : _config = config ?? EnvConfig.instance,
        _redis = redisService ?? RedisService.instance,
        _http = httpClient ?? http.Client();

  final EnvConfig _config;
  final RedisService _redis;
  final http.Client _http;

  static const int _cacheTtlSeconds = 60 * 60 * 24 * 30; // 30 days
  static const Duration _timeout = Duration(seconds: 5);

  static GeocoderService? _instance;
  static GeocoderService get instance => _instance ??= GeocoderService();

  /// Converts an address into `{ lat, lng, ... }` using `pragnesh_geocoder`.
  Future<Map<String, dynamic>?> forwardGeocode({
    String? street,
    String? city,
    String? state,
    String? postcode,
    String? country,
  }) async {
    final s = (street ?? '').trim();
    final c = (city ?? '').trim();
    final st = (state ?? '').trim();
    final pc = (postcode ?? '').trim();
    final co = (country ?? '').trim();

    if (s.isEmpty && c.isEmpty && st.isEmpty && pc.isEmpty && co.isEmpty) {
      return null;
    }

    final cacheKey = 'geocode:fwd:'
        '${s.toLowerCase()}|${c.toLowerCase()}|${st.toLowerCase()}|'
        '${pc.toLowerCase()}|${co.toLowerCase()}';

    final cached = await _redis.getJson<Map<String, dynamic>>(cacheKey);
    if (cached != null) {
      return {...cached, 'source': 'cache'};
    }

    final apiKey = (_config.geocoderApiKey ?? '').trim();
    if (apiKey.isEmpty) {
      return null;
    }

    try {
      final base = _config.geocoderUrl.replaceFirst(RegExp(r'/+$'), '');
      final uri = Uri.parse('$base/geocode');
      final payload = <String, String>{
        if (s.isNotEmpty) 'street': s,
        if (c.isNotEmpty) 'city': c,
        if (st.isNotEmpty) 'county': st,
        if (pc.isNotEmpty) 'postcode': pc,
        if (co.isNotEmpty) 'country': co,
      };

      final response = await _http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'X-API-Key': apiKey,
            },
            body: jsonEncode(payload),
          )
          .timeout(_timeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;

      final data = decoded['data'] is Map<String, dynamic>
          ? decoded['data'] as Map<String, dynamic>
          : decoded;

      final lat = _toDouble(data['lat'] ?? data['latitude']);
      final lng = _toDouble(data['lon'] ?? data['lng'] ?? data['longitude']);
      if (lat == null || lng == null) return null;

      final result = <String, dynamic>{
        'lat': lat,
        'lng': lng,
        'displayName': (data['display_name'] ?? data['displayName'] ?? '').toString(),
        'location': {
          'type': 'Point',
          'coordinates': [lng, lat],
        },
        'source': 'pragnesh_geocoder',
      };

      await _redis.setExJson(cacheKey, result, _cacheTtlSeconds);
      return result;
    } catch (_) {
      return null;
    }
  }

  /// Converts coordinates into `{ area, city, state, country, pinCode, street1, displayName }`
  /// using OpenStreetMap Nominatim (with 4-decimal ~11m Redis caching).
  Future<Map<String, dynamic>?> reverseGeocode({
    required double lat,
    required double lng,
  }) async {
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) {
      return null;
    }

    final latRounded = lat.toStringAsFixed(4);
    final lngRounded = lng.toStringAsFixed(4);
    final cacheKey = 'geocode:rev:$latRounded:$lngRounded';

    final cached = await _redis.getJson<Map<String, dynamic>>(cacheKey);
    if (cached != null) {
      return {...cached, 'source': 'cache'};
    }

    try {
      final uri = Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'format': 'jsonv2',
        'lat': lat.toString(),
        'lon': lng.toString(),
        'zoom': '18',
        'addressdetails': '1',
      });

      final response = await _http
          .get(
            uri,
            headers: {
              'User-Agent': _config.geocoderUserAgent,
              'Accept': 'application/json',
            },
          )
          .timeout(_timeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return null;

      final addr = decoded['address'] is Map
          ? Map<String, dynamic>.from(decoded['address'] as Map)
          : <String, dynamic>{};

      final area = (addr['suburb'] ??
              addr['neighbourhood'] ??
              addr['quarter'] ??
              addr['village'] ??
              addr['locality'] ??
              addr['residential'] ??
              '')
          .toString();
      final city = (addr['city'] ??
              addr['town'] ??
              addr['state_district'] ??
              addr['county'] ??
              '')
          .toString();
      final state = (addr['state'] ?? '').toString();
      final country = (addr['country'] ?? '').toString();
      final pinCode = (addr['postcode'] ?? '').toString();
      final road = (addr['road'] ??
              addr['pedestrian'] ??
              addr['footway'] ??
              addr['street'] ??
              '')
          .toString()
          .trim();
      final houseNumber = (addr['house_number'] ?? '').toString().trim();
      final landmark = (addr['building'] ??
              addr['amenity'] ??
              addr['shop'] ??
              addr['office'] ??
              addr['industrial'] ??
              addr['commercial'] ??
              addr['residential'] ??
              '')
          .toString()
          .trim();

      var street1 = [houseNumber, road]
          .where((v) => v.isNotEmpty)
          .join(' ');
      if (street1.isEmpty) {
        street1 = landmark;
      }

      // street2: nearby landmark/neighbourhood only when distinct from area & street1
      var street2 = '';
      for (final candidate in [
        landmark,
        (addr['neighbourhood'] ?? '').toString().trim(),
        (addr['quarter'] ?? '').toString().trim(),
        (addr['hamlet'] ?? '').toString().trim(),
      ]) {
        if (candidate.isNotEmpty &&
            candidate.toLowerCase() != area.toLowerCase() &&
            candidate.toLowerCase() != street1.toLowerCase() &&
            candidate.toLowerCase() != city.toLowerCase()) {
          street2 = candidate;
          break;
        }
      }

      final result = <String, dynamic>{
        'lat': lat,
        'lng': lng,
        'area': area,
        'city': city,
        'state': state,
        'country': country,
        'pinCode': pinCode,
        'street1': street1,
        'street2': street2,
        'thoroughfare': road.isNotEmpty ? road : street1,
        'subThoroughfare': houseNumber.isNotEmpty ? houseNumber : street2,
        'displayName': (decoded['display_name'] ?? '').toString(),
        'location': {
          'type': 'Point',
          'coordinates': [lng, lat],
        },
        'source': 'nominatim',
      };

      await _redis.setExJson(cacheKey, result, _cacheTtlSeconds);
      return result;
    } catch (_) {
      return null;
    }
  }

  static double? _toDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString().trim());
  }
}
