import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shosai_core/src/sync/crypto.dart';
import 'package:shosai_core/src/sync/ed25519.dart';

const fakeAccount = '00000000-0000-4000-8000-000000000001';
const fakeOtherAccount = '00000000-0000-4000-8000-000000000002';

/// An actual loopback HTTP relay: tests exercise framing, bounds, disconnects
/// and deadlines as well as protocol behavior. No provider or database needed.
final class FakeRelay {
  final HttpServer _server;
  final Map<String, Map<String, dynamic>> _sessions = {};
  final Map<String, _Account> _accounts = {};
  final Map<String, Map<String, dynamic>> _challenges = {};
  final Map<String, Map<String, dynamic>> _pairings = {};
  int _nextSession = 0;
  int _nextEnrollment = 0;
  int _nextPairing = 0;
  int _event = 0;
  int requests = 0;
  DateTime now = DateTime.utc(2026, 12, 4);
  int? nextStatus;
  Object? nextBody;
  bool hangNext = false;
  bool stallBodyNext = false;
  final bodyDisconnected = Completer<void>();
  Socket? _stalledSocket;
  String? dateOverride;
  void Function(String path)? beforeReply;
  bool dropNextCommittedReply = false;
  int pageByteLimit = 4000000;
  void Function(Map<String, dynamic>)? mutatePage;

  List<Map<String, dynamic>> get log => _accounts[fakeAccount]!.log;
  Map<String, String?> get names => _accounts[fakeAccount]!.names;
  // Seed retained-byte accounting without allocating 250 MB in a unit test.
  set retainedBytes(int value) => _accounts[fakeAccount]!.bytes = value;

  FakeRelay._(this._server) {
    _server.listen(_handle);
  }

  static Future<FakeRelay> start() async =>
      FakeRelay._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Uri get origin => Uri.parse('http://127.0.0.1:${_server.port}');

  Future<void> close() async {
    _stalledSocket?.destroy();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    requests++;
    request.response.headers.set(
      HttpHeaders.dateHeader,
      dateOverride ?? HttpDate.format(now),
    );
    request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    if (stallBodyNext) {
      stallBodyNext = false;
      await request.drain<void>();
      final socket = await request.response.detachSocket(writeHeaders: false);
      _stalledSocket = socket;
      socket.write(
        'HTTP/1.1 200 OK\r\nContent-Length: 100000\r\n\r\n{"partial":',
      );
      await socket.flush();
      socket.listen(
        (_) {},
        onDone: () {
          socket.destroy();
          bodyDisconnected.complete();
        },
      );
      return;
    }
    if (hangNext) {
      hangNext = false;
      await request.drain<void>();
      return;
    }
    if (nextStatus != null) {
      final status = nextStatus!;
      final body = nextBody;
      nextStatus = null;
      nextBody = null;
      await request.drain<void>();
      return _reply(request, status, body);
    }
    final bytes = await request.fold(
      BytesBuilder(copy: false),
      (buffer, chunk) => buffer..add(chunk),
    );
    final limit = request.method == 'POST' && request.uri.path == '/v1/batches'
        ? 1400000
        : request.uri.path.startsWith('/v1/sign-in/')
        ? 1024
        : 8192;
    if (bytes.length > limit) {
      return _reply(request, 413, {'error': 'body_too_large'});
    }
    Map<String, dynamic> body;
    try {
      final text = utf8.decode(bytes.takeBytes());
      body = text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
      _validateRequest(request, body);
    } on FormatException {
      return _reply(request, 400, {'error': 'invalid_request'});
    } on TypeError {
      return _reply(request, 400, {'error': 'invalid_request'});
    }
    final route = '${request.method} ${request.uri.path}';
    if (route == 'POST /v1/sign-in/request') {
      return _reply(request, 202);
    }
    if (route == 'POST /v1/sign-in/verify') {
      if (body['code'] != '12345678') return _reply(request, 401);
      final id =
          '00000000-0000-4000-8000-${(++_nextSession).toString().padLeft(12, '0')}';
      final session = <String, dynamic>{
        'id': id,
        'account_id': body['email'] == 'other@example.test'
            ? fakeOtherAccount
            : fakeAccount,
        'created': ++_event,
        'expires_at': now.millisecondsSinceEpoch + 1800000,
      };
      _accounts.putIfAbsent(session['account_id']!, _Account.new);
      _sessions['token-$id'] = session;
      return _reply(request, 200, {
        'session': session,
        'token': 'token-$id',
        'expires_in_seconds': 1800,
      });
    }
    final authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final token = authorization?.startsWith('Bearer ') == true
        ? authorization!.substring(7)
        : null;
    final session = _sessions[token];
    if (session == null ||
        session['expires_at'] <= now.millisecondsSinceEpoch) {
      return _reply(request, 401, {'error': 'unauthorized'});
    }
    if (session['device'] != null) {
      final seen = now.millisecondsSinceEpoch;
      session['last_seen_at'] = seen < session['enrolled_at']
          ? session['enrolled_at']
          : seen;
    }
    if (route == 'GET /v1/session') return _reply(request, 200, session);
    if (route == 'DELETE /v1/session') {
      _sessions.remove(token);
      return _reply(request, 204);
    }
    final account = _accounts[session['account_id']]!;
    Map<String, dynamic> state() => {
      'set_up': account.publicKey != null,
      'key_version': 1,
      'log_generation': 1,
      'enrollment_public_key': account.publicKey,
      'locked_copy': account.lockedCopy,
      'enrolled_device': session['device'],
    };
    Future<void> error(int status, String code) =>
        _reply(request, status, {'error': code});
    bool enrolled() => session['device'] != null;
    bool bindDevice() {
      if (session['bound'] != null && session['bound'] != body['device']) {
        return false;
      }
      session['bound'] = body['device'];
      return true;
    }

    if (route == 'GET /v1/account/key') return _reply(request, 200, state());
    if (route == 'POST /v1/enrollment/challenge') {
      if (!bindDevice()) return error(403, 'wrong_device');
      final challenge = {
        'challenge': base64Encode(SyncCrypto.randomKey()),
        'key_version': 1,
        'log_generation': 1,
        'expires_at': now.millisecondsSinceEpoch + 300000,
      };
      _challenges[session['id']] = {...challenge, 'device': body['device']};
      return _reply(request, 200, challenge);
    }
    if (route == 'POST /v1/setup' || route == 'POST /v1/enrollment') {
      final challenge = _challenges.remove(session['id']);
      if (session['bound'] != body['device']) return error(403, 'wrong_device');
      if ((account.removed[body['device']] ?? 0) > session['created']) {
        return error(403, 'removed_device');
      }
      if (route == 'POST /v1/setup' && account.publicKey != null) {
        return error(409, 'already_set_up');
      }
      if (route == 'POST /v1/enrollment' && account.publicKey == null) {
        return error(409, 'not_set_up');
      }
      final public = route == 'POST /v1/setup'
          ? body['enrollment_public_key']
          : account.publicKey;
      if (challenge == null ||
          challenge['device'] != body['device'] ||
          challenge['challenge'] != body['challenge'] ||
          challenge['expires_at'] <= now.millisecondsSinceEpoch ||
          !Ed25519.verify(
            base64Decode(public),
            SyncCrypto.enrollmentMessage(
              SyncKeyContext(session['account_id']),
              body['device'],
              session['id'],
              base64Decode(body['challenge']),
            ),
            base64Decode(body['proof']),
          )) {
        return error(401, 'invalid_proof');
      }
      if (route == 'POST /v1/setup') {
        account.publicKey = public;
        account.lockedCopy = body['locked_copy'];
      }
      _sessions.removeWhere(
        (_, other) =>
            !identical(other, session) &&
            other['account_id'] == session['account_id'] &&
            other['bound'] == body['device'],
      );
      session['device'] = body['device'];
      session['enrollment'] =
          '00000000-0000-4000-a000-${(++_nextEnrollment).toString().padLeft(12, '0')}';
      session['enrolled_at'] = now.millisecondsSinceEpoch;
      session['last_seen_at'] = now.millisecondsSinceEpoch;
      if (route == 'POST /v1/setup' || body.containsKey('name')) {
        account.names[body['device']] = body['name'];
      }
      _pairings.removeWhere(
        (_, pairing) => pairing['receiver_session'] == session['id'],
      );
      return _reply(request, route == 'POST /v1/setup' ? 201 : 200, state());
    }
    if (route == 'PUT /v1/account/locked-copy') {
      if (!enrolled()) return error(403, 'not_enrolled');
      if (body['previous'] != account.lockedCopy) {
        return error(409, 'locked_copy_changed');
      }
      account.lockedCopy = body['locked_copy'];
      return _reply(request, 200, state());
    }
    if (route == 'POST /v1/pairings') {
      if (session['bound'] != null && session['bound'] != body['device']) {
        return error(403, 'wrong_device');
      }
      if (account.publicKey == null) return error(409, 'not_set_up');
      if (enrolled()) return error(409, 'already_enrolled');
      if (!bindDevice()) return error(403, 'wrong_device');
      final id =
          '00000000-0000-4000-9000-${(++_nextPairing).toString().padLeft(12, '0')}';
      final expires = now.millisecondsSinceEpoch + 300000;
      _pairings[id] = {
        'account': session['account_id'],
        'receiver_session': session['id'],
        'sender_session': null,
        'receiver_device': body['device'],
        'receiver_public_key': body['public_key'],
        'sender_device': null,
        'sender_public_key': null,
        'key_version': 1,
        'log_generation': 1,
        'expires_at': expires,
        'sealed_key': null,
      };
      return _reply(request, 201, {'pairing': id, 'expires_at': expires});
    }
    if (request.uri.path.startsWith('/v1/pairings/')) {
      final parts = request.uri.pathSegments;
      final pairing = _pairings[parts[2]];
      if (pairing == null ||
          pairing['account'] != session['account_id'] ||
          pairing['expires_at'] <= now.millisecondsSinceEpoch ||
          (!enrolled() && pairing['receiver_session'] != session['id'])) {
        return error(404, 'not_found');
      }
      Map<String, dynamic> mailbox() => Map.fromEntries(
        pairing.entries.where(
          (entry) => !const [
            'account',
            'receiver_session',
            'sender_session',
          ].contains(entry.key),
        ),
      );
      if (request.method == 'GET' && parts.length == 3) {
        final result = mailbox();
        if (session['id'] != pairing['receiver_session']) {
          result['sealed_key'] = null;
        }
        return _reply(request, 200, result);
      }
      if (!enrolled()) return error(404, 'not_found');
      if (request.method == 'POST' &&
          parts.length == 4 &&
          parts.last == 'offer') {
        if (pairing['sender_device'] != null &&
            (pairing['sender_session'] != session['id'] ||
                pairing['sender_public_key'] != body['public_key'])) {
          return error(409, 'pairing_used');
        }
        pairing['sender_device'] = session['device'];
        pairing['sender_session'] = session['id'];
        pairing['sender_public_key'] = body['public_key'];
        return _reply(request, 200, mailbox()..['sealed_key'] = null);
      }
      if (request.method == 'POST' &&
          parts.length == 4 &&
          parts.last == 'key') {
        if (session['id'] != pairing['sender_session']) {
          return error(409, 'pairing_used');
        }
        if (pairing['sealed_key'] != null &&
            pairing['sealed_key'] != body['sealed_key']) {
          return error(409, 'pairing_used');
        }
        pairing['sealed_key'] = body['sealed_key'];
        return _reply(request, 204);
      }
    }
    if (!enrolled()) return error(403, 'not_enrolled');
    if (route == 'GET /v1/devices') {
      return _reply(request, 200, {
        'devices': [
          for (final other in _sessions.values)
            if (other['account_id'] == session['account_id'] &&
                other['device'] != null &&
                other['expires_at'] > now.millisecondsSinceEpoch)
              {
                'device': other['device'],
                'enrollment': other['enrollment'],
                'name': account.names[other['device']],
                'current': identical(other, session),
                'enrolled_at': other['enrolled_at'],
                'last_seen_at': other['last_seen_at'] ~/ 60000 * 60000,
              },
        ],
      });
    }
    if (request.method == 'PUT' &&
        request.uri.pathSegments.length == 4 &&
        request.uri.path.startsWith('/v1/devices/') &&
        request.uri.pathSegments.last == 'name') {
      final target = request.uri.pathSegments[2];
      final listed = _sessions.values.any(
        (other) =>
            other['account_id'] == session['account_id'] &&
            other['device'] == target &&
            other['expires_at'] > now.millisecondsSinceEpoch,
      );
      if (!listed) return error(404, 'not_found');
      account.names[target] = body['name'];
      return _reply(request, 204);
    }
    if (request.method == 'DELETE' &&
        request.uri.pathSegments.length == 3 &&
        request.uri.path.startsWith('/v1/devices/')) {
      final device = request.uri.pathSegments.last;
      final enrollment = request.uri.queryParameters['enrollment'];
      final matches = _sessions.values.any(
        (other) =>
            other['account_id'] == session['account_id'] &&
            other['device'] == device &&
            other['enrollment'] == enrollment &&
            other['expires_at'] > now.millisecondsSinceEpoch,
      );
      if (!matches) return _reply(request, 204);
      account.removed[device] = ++_event;
      final ended = _sessions.values
          .where(
            (other) =>
                other['account_id'] == session['account_id'] &&
                other['bound'] == device,
          )
          .map((other) => other['id'])
          .toSet();
      _challenges.removeWhere((id, _) => ended.contains(id));
      _sessions.removeWhere(
        (_, other) =>
            other['account_id'] == session['account_id'] &&
            other['bound'] == device,
      );
      return _reply(request, 204);
    }
    if (route == 'POST /v1/batches') {
      if (body['key_version'] != 1 || body['log_generation'] != 1) {
        return error(409, 'stale_key');
      }
      final bytes =
          base64Decode(body['header']).length +
          base64Decode(body['box']).length;
      if (base64Decode(body['box']).length > 1000000 ||
          base64Decode(body['header']).length > 1024) {
        return error(413, 'batch_too_large');
      }
      for (final item in account.log) {
        if (item['batch'] == body['batch']) {
          if (item['header'] != body['header'] || item['box'] != body['box']) {
            return error(409, 'batch_reused');
          }
          return _reply(request, 200, {
            'seq': item['seq'],
            'received_at': item['received_at'],
          });
        }
      }
      if (account.bytes + bytes > 250000000) {
        return error(507, 'quota_exceeded');
      }
      account.bytes += bytes;
      final item = {
        ...body,
        'seq': account.log.length + 1,
        'device': session['device'],
        'received_at': now.millisecondsSinceEpoch,
      };
      account.log.add(item);
      return _reply(request, 201, {
        'seq': item['seq'],
        'received_at': item['received_at'],
      });
    }
    if (route == 'GET /v1/batches') {
      final after = int.parse(request.uri.queryParameters['after']!);
      if (after > account.log.length) return error(409, 'cursor_ahead');
      final page = <Map<String, dynamic>>[];
      var bytes = 0;
      for (final item in account.log.skip(after)) {
        final size =
            base64Decode(item['header']).length +
            base64Decode(item['box']).length;
        if (page.isNotEmpty && bytes + size > pageByteLimit) break;
        bytes += size;
        page.add(Map.of(item)..remove('log_generation'));
      }
      final result = {
        'log_generation': 1,
        'batches': page,
        'end': account.log.length,
      };
      mutatePage?.call(result);
      return _reply(request, 200, result);
    }
    return _reply(request, 404);
  }

  void _validateRequest(HttpRequest request, Map<String, dynamic> body) {
    final route = '${request.method} ${request.uri.path}';
    if (route == 'GET /v1/batches') {
      final after = request.uri.queryParameters['after'];
      if (after == null ||
          !RegExp(r'^[0-9]+$').hasMatch(after) ||
          int.tryParse(after) == null) {
        throw const FormatException();
      }
    }
    final fields = switch (route) {
      'POST /v1/sign-in/request' => ['email'],
      'POST /v1/sign-in/verify' => ['email', 'code'],
      'POST /v1/enrollment/challenge' => ['device'],
      'POST /v1/setup' => [
        'device',
        'challenge',
        'enrollment_public_key',
        'locked_copy',
        'proof',
      ],
      'POST /v1/enrollment' => ['device', 'challenge', 'proof'],
      'PUT /v1/account/locked-copy' => ['previous', 'locked_copy'],
      _
          when request.method == 'PUT' &&
              request.uri.pathSegments.length == 4 &&
              request.uri.path.startsWith('/v1/devices/') &&
              request.uri.pathSegments.last == 'name' =>
        ['name'],
      'POST /v1/pairings' => ['device', 'public_key'],
      'POST /v1/batches' => [
        'batch',
        'key_version',
        'log_generation',
        'header',
        'box',
      ],
      _
          when request.method == 'POST' &&
              request.uri.pathSegments.length == 4 &&
              request.uri.path.startsWith('/v1/pairings/') &&
              request.uri.path.endsWith('/offer') =>
        ['public_key'],
      _
          when request.method == 'POST' &&
              request.uri.pathSegments.length == 4 &&
              request.uri.path.startsWith('/v1/pairings/') &&
              request.uri.path.endsWith('/key') =>
        ['sealed_key'],
      _ => <String>[],
    };
    if (const ['POST /v1/setup', 'POST /v1/enrollment'].contains(route) &&
        body.containsKey('name')) {
      fields.add('name');
    }
    if (body.length != fields.length ||
        fields.any((f) => !body.containsKey(f))) {
      throw const FormatException();
    }
    for (final entry in body.entries) {
      if (const ['key_version', 'log_generation'].contains(entry.key)) {
        if (entry.value is! int || entry.value < 1) {
          throw const FormatException();
        }
      } else if (entry.value is! String || (entry.value as String).isEmpty) {
        throw const FormatException();
      }
    }
    for (final name in ['device', 'batch']) {
      if (body.containsKey(name) && !_uuid(body[name])) {
        throw const FormatException();
      }
    }
    for (final entry in {
      'challenge': 32,
      'enrollment_public_key': 32,
      'proof': 64,
      'locked_copy': 1024,
      'previous': 1024,
      'public_key': 256,
      'sealed_key': 1024,
      'header': 1024,
      'box': 1000000,
      'name': 512,
    }.entries) {
      if (!body.containsKey(entry.key)) continue;
      final value = base64Decode(body[entry.key]);
      if (base64Encode(value) != body[entry.key] || value.isEmpty) {
        throw const FormatException();
      }
      if (entry.key == 'box' && value.length < 16) {
        throw const FormatException();
      }
      // Batch size violations are reported as 413 by the append route.
      if (!const ['header', 'box'].contains(entry.key) &&
          (value.length > entry.value ||
              (const [
                    'challenge',
                    'enrollment_public_key',
                    'proof',
                  ].contains(entry.key) &&
                  value.length != entry.value))) {
        throw const FormatException();
      }
    }
    if (request.method == 'DELETE' &&
        request.uri.path.startsWith('/v1/devices/')) {
      if (request.uri.pathSegments.length != 3 ||
          !_uuid(request.uri.pathSegments.last) ||
          !_uuid(request.uri.queryParameters['enrollment'])) {
        throw const FormatException();
      }
    }
    if (request.method == 'PUT' &&
        request.uri.pathSegments.length == 4 &&
        request.uri.path.startsWith('/v1/devices/') &&
        request.uri.pathSegments.last == 'name' &&
        !_uuid(request.uri.pathSegments[2])) {
      throw const FormatException();
    }
  }

  Future<void> _reply(HttpRequest request, int status, [Object? body]) async {
    beforeReply?.call(request.uri.path);
    if (dropNextCommittedReply &&
        (const [
              '/v1/setup',
              '/v1/enrollment',
              '/v1/batches',
              '/v1/account/locked-copy',
            ].contains(request.uri.path) ||
            (request.method == 'PUT' &&
                request.uri.path.startsWith('/v1/devices/') &&
                request.uri.path.endsWith('/name'))) &&
        status < 300) {
      dropNextCommittedReply = false;
      (await request.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    request.response.statusCode = status;
    if (body != null) {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
    }
    await request.response.close();
  }
}

final class _Account {
  String? publicKey;
  String? lockedCopy;
  final names = <String, String?>{};
  int bytes = 0;
  final removed = <String, int>{};
  final log = <Map<String, dynamic>>[];
}

bool _uuid(Object? value) =>
    value is String &&
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    ).hasMatch(value);
