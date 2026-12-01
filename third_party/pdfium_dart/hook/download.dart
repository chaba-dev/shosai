import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Fetches an archive with at most four attempts, each bounded through receipt
/// of the body. Integrity checking belongs to extractVerifiedPdfium: a hash
/// mismatch must fail rather than be treated as a transient network error.
Future<List<int>> downloadPdfium(
  Uri uri, {
  http.Client Function() clientFactory = http.Client.new,
  Future<void> Function(Duration) wait = Future<void>.delayed,
  Duration timeout = const Duration(seconds: 60),
  void Function(String) log = print,
}) async {
  final source = uri.replace(userInfo: '', query: '', fragment: '');
  for (var attempt = 1; ; attempt++) {
    final client = clientFactory();
    var retry = true;
    var delay = Duration(seconds: 1 << attempt);
    String detail;
    try {
      final response = await client.get(uri).timeout(timeout);
      if (response.statusCode == 200) return response.bodyBytes;
      final headers = response.headers;
      detail = 'HTTP ${response.statusCode}';
      // Never log a redirect URL, body or arbitrary headers: signed release
      // URLs and proxy responses can contain credentials or untrusted text.
      for (final name in [
        'x-github-request-id',
        'x-ms-request-id',
        'retry-after',
        'x-ratelimit-remaining',
        'x-cache',
      ]) {
        if (headers[name] case final value?) {
          final safe = value.replaceAll(RegExp(r'[^\x20-\x7e]'), ' ');
          detail += ' $name=${safe.substring(0, safe.length.clamp(0, 160))}';
        }
      }
      retry =
          const {408, 429, 500, 502, 503, 504}.contains(response.statusCode) ||
          (response.statusCode == 403 &&
              (headers.containsKey('retry-after') ||
                  headers['x-ratelimit-remaining'] == '0'));
      if (headers['retry-after'] case final value?) {
        final seconds = int.tryParse(value);
        Duration? requested;
        if (seconds != null && seconds >= 0) {
          // Compare before constructing Duration to avoid integer overflow.
          requested = Duration(seconds: seconds > 30 ? 31 : seconds);
        } else {
          try {
            requested = HttpDate.parse(
              value,
            ).difference(DateTime.now().toUtc());
          } on HttpException {
            // Invalid Retry-After: use the bounded exponential delay.
          }
        }
        if (requested != null && requested > delay) delay = requested;
      }
    } on TimeoutException {
      detail = 'timed out after ${timeout.inMilliseconds} ms';
    } on http.ClientException {
      detail = 'HTTP transport failure (ClientException)';
    } on SocketException {
      detail = 'HTTP transport failure (SocketException)';
    } finally {
      // Also abort an outstanding response/body after a timeout. A fresh
      // client on the next attempt cannot reuse that failed connection.
      client.close();
    }
    final failure =
        'Failed to download PDFium: $source '
        '(attempt $attempt/4; $detail)';
    if (!retry || attempt == 4 || delay > const Duration(seconds: 30)) {
      throw Exception(
        '$failure${delay > const Duration(seconds: 30) ? '; Retry-After exceeds the 30-second retry budget' : ''}',
      );
    }
    log('$failure; retrying in ${delay.inMilliseconds} ms');
    await wait(delay);
  }
}
