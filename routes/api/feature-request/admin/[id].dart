import 'package:dart_frog/dart_frog.dart';
import '../../feedback/admin/[id].dart' as f;

Future<Response> onRequest(RequestContext context, String id) =>
    f.onRequest(context, id);
