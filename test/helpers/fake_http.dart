import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// One request as the server saw it.
class SeenRequest {
  SeenRequest(this.method, this.uri, this.body);

  final String method;
  final Uri uri;
  final Object? body;

  /// Path plus query, e.g. "/v4/spreadsheets/abc:batchUpdate".
  String get path => uri.path;
}

/// A server in memory for Dio: answers by matching "METHOD path" (path
/// without the host), records every request, and fails on anything it was
/// not told about, so a test sees each call the code makes.
class FakeHttp implements HttpClientAdapter {
  FakeHttp(this.routes);

  /// "POST /v4/spreadsheets" -> (request) => response JSON (or a [Response]
  /// status via [FakeStatus]).
  final Map<String, Object? Function(SeenRequest request)> routes;
  final seen = <SeenRequest>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    Object? body;
    if (requestStream != null) {
      final bytes = await requestStream.fold<List<int>>([], (all, chunk) => all..addAll(chunk));
      final text = utf8.decode(bytes);
      body = text.isEmpty ? null : (text.startsWith('{') || text.startsWith('[') ? jsonDecode(text) : text);
    } else if (options.data is Map || options.data is List) {
      body = options.data;
    }
    final request = SeenRequest(options.method, options.uri, body);
    seen.add(request);
    final key = '${options.method} ${options.uri.path}';
    final route = routes[key];
    if (route == null) throw StateError('Unexpected request: $key');
    final result = route(request);
    if (result is FakeStatus) {
      return ResponseBody.fromString(jsonEncode({'error': result.message}), result.code,
          headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
    }
    return ResponseBody.fromString(jsonEncode(result ?? {}), 200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});
  }

  @override
  void close({bool force = false}) {}
}

class FakeStatus {
  const FakeStatus(this.code, [this.message = '']);

  final int code;
  final String message;
}
