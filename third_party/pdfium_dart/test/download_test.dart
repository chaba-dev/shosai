import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../hook/download.dart';

final _source = Uri.parse('https://example.invalid/pdfium.tgz');

void main() {
  test(
    'recovers from transient responses and keeps diagnostic context',
    () async {
      var attempts = 0;
      final waits = <Duration>[];
      final logs = <String>[];
      final bytes = await downloadPdfium(
        _source,
        clientFactory: () => MockClient((_) async {
          attempts++;
          return attempts < 3
              ? http.Response(
                  'private response body',
                  attempts == 1 ? 618 : 503,
                  headers: {
                    'x-github-request-id': 'request-$attempts',
                    'location': 'https://example.invalid/?secret=token',
                  },
                )
              : http.Response.bytes([1, 7, 255], 200);
        }),
        wait: (duration) async => waits.add(duration),
        log: logs.add,
      );
      expect(bytes, [1, 7, 255]);
      expect(attempts, 3);
      expect(waits, [const Duration(seconds: 2), const Duration(seconds: 4)]);
      expect(logs.first, contains('HTTP 618 x-github-request-id=request-1'));
      expect(logs.last, contains('attempt 2/4'));
      expect(logs.join(), isNot(contains('private response body')));
      expect(logs.join(), isNot(contains('secret')));
    },
  );

  test('stops after four transient failures with the final response', () async {
    var attempts = 0;
    final waits = <Duration>[];
    await expectLater(
      downloadPdfium(
        _source,
        clientFactory: () => MockClient((_) async {
          attempts++;
          return http.Response(
            '',
            502,
            headers: {'x-github-request-id': 'request-$attempts'},
          );
        }),
        wait: (duration) async => waits.add(duration),
        log: (_) {},
      ),
      throwsA(
        isA<Exception>().having(
          (e) => '$e',
          'diagnostic',
          contains('attempt 4/4; HTTP 502 x-github-request-id=request-4'),
        ),
      ),
    );
    expect(attempts, 4);
    expect(waits, [
      const Duration(seconds: 2),
      const Duration(seconds: 4),
      const Duration(seconds: 8),
    ]);
  });

  for (final status in [401, 403, 404, 501]) {
    test('HTTP $status without a rate-limit signal is not retried', () async {
      var attempts = 0;
      await expectLater(
        downloadPdfium(
          _source,
          clientFactory: () => MockClient((_) async {
            attempts++;
            return http.Response('', status);
          }),
          wait: (_) async => fail('Permanent failures must not wait'),
        ),
        throwsA(
          isA<Exception>().having(
            (e) => '$e',
            'diagnostic',
            contains('attempt 1/4; HTTP $status'),
          ),
        ),
      );
      expect(attempts, 1);
    });
  }

  for (final status in [429, 403]) {
    test('HTTP $status honors Retry-After before recovering', () async {
      var attempts = 0;
      final waits = <Duration>[];
      final bytes = await downloadPdfium(
        _source,
        clientFactory: () => MockClient(
          (_) async => ++attempts == 1
              ? http.Response('', status, headers: {'retry-after': '7'})
              : http.Response.bytes([9], 200),
        ),
        wait: (duration) async => waits.add(duration),
        log: (_) {},
      );
      expect(bytes, [9]);
      expect(waits, [const Duration(seconds: 7)]);
    });
  }

  test('handles date, invalid and over-budget Retry-After values', () async {
    final cases = [
      HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 20))),
      'invalid',
      '30',
      '31',
      '9223372036854775808',
      '0x20',
    ];
    for (final value in cases) {
      var attempts = 0;
      final waits = <Duration>[];
      final result = downloadPdfium(
        _source,
        clientFactory: () => MockClient(
          (_) async => ++attempts == 1
              ? http.Response('', 429, headers: {'retry-after': value})
              : http.Response.bytes([9], 200),
        ),
        wait: (duration) async => waits.add(duration),
        log: (_) {},
      );
      if (value == '31' || value == '9223372036854775808') {
        await expectLater(
          result,
          throwsA(
            isA<Exception>().having(
              (e) => '$e',
              'diagnostic',
              contains('exceeds the 30-second retry budget'),
            ),
          ),
        );
        expect(attempts, 1);
        expect(waits, isEmpty);
      } else {
        expect(await result, [9]);
        if (value == 'invalid' || value == '0x20' || value == '30') {
          expect(waits.single.inSeconds, value == '30' ? 30 : 2);
        } else {
          expect(waits.single.inSeconds, inInclusiveRange(17, 20));
        }
      }
    }
  });

  test('bounds transport failures without leaking exception URLs', () async {
    var attempts = 0;
    final logs = <String>[];
    await expectLater(
      downloadPdfium(
        Uri.parse(
          'https://user:password@example.invalid/pdfium.tgz?secret=token',
        ),
        clientFactory: () => MockClient((_) async {
          attempts++;
          throw http.ClientException('signed redirect secret=token');
        }),
        wait: (_) async {},
        log: logs.add,
      ),
      throwsA(
        isA<Exception>().having(
          (e) => '$e',
          'diagnostic',
          allOf(
            contains('attempt 4/4; HTTP transport failure'),
            isNot(contains('secret')),
            isNot(contains('password')),
          ),
        ),
      ),
    );
    expect(attempts, 4);
    expect(logs.join(), isNot(contains('secret')));
    expect(logs.join(), isNot(contains('password')));
  });

  test(
    'honors rate-limit headers even when the error body is truncated',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var attempts = 0;
      final sockets = <Socket>[];
      server.listen((socket) {
        sockets.add(socket);
        attempts++;
        var sent = false;
        socket.listen((_) async {
          if (sent) return;
          sent = true;
          socket.write(
            'HTTP/1.1 429 Too Many Requests\r\n'
            'Retry-After: 90\r\nContent-Length: 100\r\n\r\nx',
          );
          await socket.flush();
          await socket.close();
        });
      });
      try {
        await expectLater(
          downloadPdfium(
            Uri.parse('http://127.0.0.1:${server.port}/archive'),
            wait: (_) async => fail('Must not retry before Retry-After'),
          ),
          throwsA(
            isA<Exception>().having(
              (e) => '$e',
              'diagnostic',
              allOf(
                contains('HTTP 429'),
                contains('exceeds the 30-second retry budget'),
              ),
            ),
          ),
        );
        expect(attempts, 1);
      } finally {
        for (final socket in sockets) {
          socket.destroy();
        }
        await server.close();
      }
    },
  );

  test('retries an interrupted TLS handshake with safe diagnostics', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var attempts = 0;
    final sockets = <Socket>[];
    server.listen((socket) {
      sockets.add(socket);
      attempts++;
      socket.listen((_) => socket.close());
    });
    try {
      await expectLater(
        downloadPdfium(
          Uri.parse('https://127.0.0.1:${server.port}/archive?secret=token'),
          wait: (_) async {},
          log: (_) {},
        ),
        throwsA(
          isA<Exception>().having(
            (e) => '$e',
            'diagnostic',
            allOf(
              contains('attempt 4/4; TLS handshake terminated'),
              isNot(contains('secret')),
            ),
          ),
        ),
      );
      expect(attempts, 4);
    } finally {
      for (final socket in sockets) {
        socket.destroy();
      }
      await server.close();
    }
  });

  test('certificate validation failures are terminal and sanitized', () async {
    var attempts = 0;
    await expectLater(
      downloadPdfium(
        _source,
        clientFactory: () => MockClient((_) async {
          attempts++;
          throw const HandshakeException(
            'Handshake error secret=token',
            OSError('CERTIFICATE_VERIFY_FAILED secret=token'),
          );
        }),
        wait: (_) async => fail('Certificate failures must not retry'),
      ),
      throwsA(
        isA<Exception>().having(
          (e) => '$e',
          'diagnostic',
          allOf(
            contains('attempt 1/4; TLS handshake failure'),
            isNot(contains('secret')),
          ),
        ),
      ),
    );
    expect(attempts, 1);
  });

  test(
    'times out stalled response bodies and closes their connections',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var attempts = 0;
      var closed = 0;
      final logs = <String>[];
      final sockets = <Socket>[];
      server.listen((socket) {
        sockets.add(socket);
        attempts++;
        // Keep the body incomplete and observe the peer's socket closing,
        // rather than HttpResponse.done (which waits for the server to close).
        var sent = false;
        socket.listen((_) {
          if (sent) return;
          sent = true;
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\nx');
        }, onDone: () => closed++);
      });
      try {
        await expectLater(
          downloadPdfium(
            Uri.parse(
              'http://${server.address.address}:${server.port}/archive',
            ),
            timeout: const Duration(milliseconds: 100),
            wait: (_) async {},
            log: logs.add,
          ),
          throwsA(
            isA<Exception>().having(
              (e) => '$e',
              'diagnostic',
              contains('attempt 4/4; timed out after 100 ms'),
            ),
          ),
        );
        expect(attempts, 4);
        expect(logs, hasLength(3));
        // Give the local server time to observe the final socket cancellation.
        for (var i = 0; i < 100 && closed < 4; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(closed, 4);
      } finally {
        for (final socket in sockets) {
          socket.destroy();
        }
        await server.close();
      }
    },
  );
}
