import 'dart:io';
import 'package:dart_frog/dart_frog.dart';
import 'package:dart_frog_backend/core/config/env.dart';
import 'package:dart_frog_backend/services/geocoder_service.dart';

/// Forward geocoding proxy (`address -> lat/lng`).
/// Supports `GET /api/location/geocode?street=...&city=...&state=...&postcode=...&country=...`
/// and `POST /api/location/geocode` with JSON body.
Future<Response> onRequest(RequestContext context) async {
  final method = context.request.method;
  if (method != HttpMethod.get && method != HttpMethod.post) {
    return Response(statusCode: HttpStatus.methodNotAllowed);
  }

  try {
    final params = <String, String>{};
    if (method == HttpMethod.get) {
      params.addAll(context.request.uri.queryParameters);
    } else {
      final raw = await context.request.json();
      if (raw is Map) {
        raw.forEach((k, v) {
          if (v != null) params[k.toString()] = v.toString();
        });
      }
    }

    final street = params['street'] ?? params['street1'] ?? params['area'];
    final city = params['city'] ?? params['district'];
    final state = params['state'] ?? params['county'];
    final postcode = params['postcode'] ?? params['pinCode'] ?? params['pincode'];
    final country = params['country'];

    if ([street, city, state, postcode, country]
        .every((v) => v == null || v.trim().isEmpty)) {
      return Response.json(
        statusCode: HttpStatus.badRequest,
        body: {'success': false, 'message': 'At least one address field is required'},
      );
    }

    if ((EnvConfig.instance.geocoderApiKey ?? '').trim().isEmpty) {
      return Response.json(
        statusCode: HttpStatus.serviceUnavailable,
        body: {'success': false, 'message': 'GEOCODER_API_KEY is not configured'},
      );
    }

    final result = await GeocoderService.instance.forwardGeocode(
      street: street,
      city: city,
      state: state,
      postcode: postcode,
      country: country,
    );

    if (result == null) {
      return Response.json(
        statusCode: HttpStatus.notFound,
        body: {'success': false, 'message': 'Could not geocode address'},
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
      body: {'success': false, 'message': 'Failed to geocode address', 'error': e.toString()},
    );
  }
}
