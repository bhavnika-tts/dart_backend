import 'package:dart_frog/dart_frog.dart';
import 'get-product-by-id.dart' as a;

Future<Response> onRequest(RequestContext context) => a.onRequest(context);
