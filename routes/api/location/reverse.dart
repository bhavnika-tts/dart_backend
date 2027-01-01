import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/services/geocoder_service.dart';

/// Reverse geocoding proxy (`lat/lng -> structured address`).
/// `GET /api/location/reverse?lat=23.0568&lng=72.6684` (also accepts `lon`).
Future<Response> onRequest(RequestContext context) async {
  if (context.request.method != HttpMethod.get) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  try {
    final q = context.request.uri.queryParameters;
    final lat = double.tryParse((q['lat'] ?? q['latitude'] ?? '').trim());
    final lng = double.tryParse((q['lng'] ?? q['lon'] ?? q['longitude'] ?? '').trim());

    if (lat == null || lng == null || lat < -90 || lat > 90 || lng < -180 || lng > 180) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {
          'success': false,
          'message': 'Valid numeric lat (-90..90) and lng (-180..180) query params are required',
        },
      );
    }

    final result = await GeocoderService.instance.reverseGeocode(
      lat: lat,
      lng: lng,
    );

    if (result == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'success': false, 'message': 'Could not resolve address for coordinates'},
      );
    }

    return Response.json(
      body: {
        'success': true,
        'data': result,
      },
    );
  } catch (e) {
    return Response.json(
      statusCode: HttpStatus.internalServerError,
      body: {'success': false, 'message': 'Failed to reverse geocode coordinates', 'error': e.toString()},
    );
  }
}
