library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shosai_core/shosai_core.dart';

import 'connection_credentials.dart';
import 'google_drive_authorization.dart';
import 'google_drive_diagnostics.dart';
import 'google_drive_location.dart';
import 'library_connection.dart';

final class GoogleDriveConnectionProvider implements ConnectionProvider {
  GoogleDriveConnectionProvider({
    ConnectionCredentialStore credentials =
        const PlatformConnectionCredentialStore(),
    GoogleDriveAuthorization? authorization,
    Future<Map<String, dynamic>?> Function()? authorize,
    Future<Map<String, dynamic>> Function(Map<String, dynamic>, {bool force})?
    renew,
  }) : _credentials = credentials {
    final oauth = authorization ?? GoogleDriveAuthorization();
    _authorize = authorize ?? oauth.authorize;
    _renew = renew ?? oauth.renew;
  }

  final ConnectionCredentialStore _credentials;
  late final Future<Map<String, dynamic>?> Function() _authorize;
  late final Future<Map<String, dynamic>> Function(
    Map<String, dynamic>, {
    bool force,
  })
  _renew;
  final Map<String, Future<String>> _renewing = {};
  final Set<String> _released = {};

  /// Each credential's vault writes and deletion, in order: a deletion waits
  /// for a write already under way, and a write queued after it sees the
  /// credential released.
  final Map<String, Future<void>> _vault = {};

  Future<T> _inVault<T>(String key, Future<T> Function() run) {
    final result = (_vault[key] ?? Future<void>.value()).then((_) => run());
    final tail = result.then((_) {}, onError: (Object _) {});
    _vault[key] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_vault[key], tail)) _vault.remove(key);
      }),
    );
    return result;
  }

  @override
  String get id => 'google-drive';

  @override
  Future<LibraryConnection?> setup(String connectionId) async {
    final credential = await _authorize();
    if (credential == null) return null;
    final key =
        'shosai.google-drive.$connectionId.${GoogleDriveAuthorization.nonce()}';
    try {
      await _credentials.write(key, jsonEncode(credential));
    } on PlatformException {
      reportGoogleDriveDiagnostic(
        GoogleDriveDiagnosticStage.credentialWrite,
        GoogleDriveDiagnosticReason.unavailable,
      );
      throw const GoogleDriveSetupException.credentialStorage();
    }
    return LibraryConnection(connectionId, 'Google Drive', id, {
      'credential': key,
    });
  }

  String _key(LibraryConnection connection) {
    final key = connection.configuration['credential'];
    if (key == null ||
        !key.startsWith('shosai.google-drive.${connection.id}.')) {
      reportGoogleDriveDiagnostic(
        GoogleDriveDiagnosticStage.connection,
        GoogleDriveDiagnosticReason.invalidReference,
      );
      throw const LocationException(LocationFailure.revoked);
    }
    return key;
  }

  Future<String> _token(String key, {bool renew = false}) {
    if (_released.contains(key)) {
      reportGoogleDriveDiagnostic(
        GoogleDriveDiagnosticStage.connection,
        GoogleDriveDiagnosticReason.released,
      );
      throw const LocationException(LocationFailure.revoked);
    }
    return _renewing[key] ??= _refreshToken(key, force: renew).whenComplete(() {
      _renewing.remove(key);
    });
  }

  Future<String> _refreshToken(String key, {required bool force}) async {
    var stage = GoogleDriveDiagnosticStage.credentialRead;
    try {
      final raw = await _credentials.read(key);
      if (raw == null) {
        reportGoogleDriveDiagnostic(stage, GoogleDriveDiagnosticReason.missing);
        throw const LocationException(LocationFailure.revoked);
      }
      stage = GoogleDriveDiagnosticStage.credentialDecode;
      final credential = (jsonDecode(raw) as Map).cast<String, dynamic>();
      stage = GoogleDriveDiagnosticStage.tokenRenewal;
      final next = await _renew(
        credential,
        force: force,
      ).timeout(const Duration(seconds: 45));
      // Removal must not race an outstanding refresh into resurrecting a token.
      if (_released.contains(key)) {
        reportGoogleDriveDiagnostic(
          GoogleDriveDiagnosticStage.connection,
          GoogleDriveDiagnosticReason.released,
        );
        throw const LocationException(LocationFailure.revoked);
      }
      stage = GoogleDriveDiagnosticStage.credentialWrite;
      // Release owns deletion: a write it finds under way finishes first and
      // is then deleted, and one queued behind it is never made.
      await _inVault(key, () async {
        if (_released.contains(key)) {
          reportGoogleDriveDiagnostic(
            GoogleDriveDiagnosticStage.connection,
            GoogleDriveDiagnosticReason.released,
          );
          throw const LocationException(LocationFailure.revoked);
        }
        await _credentials.write(key, jsonEncode(next));
      });
      if (_released.contains(key)) {
        reportGoogleDriveDiagnostic(
          GoogleDriveDiagnosticStage.connection,
          GoogleDriveDiagnosticReason.released,
        );
        throw const LocationException(LocationFailure.revoked);
      }
      stage = GoogleDriveDiagnosticStage.tokenRenewal;
      return next['access_token'] as String;
    } on TimeoutException {
      reportGoogleDriveDiagnostic(stage, GoogleDriveDiagnosticReason.timeout);
      throw const LocationException(LocationFailure.offline);
    } on PlatformException {
      // A locked/unavailable vault is retryable, not evidence of revocation.
      reportGoogleDriveDiagnostic(
        stage,
        GoogleDriveDiagnosticReason.unavailable,
      );
      throw const LocationException(LocationFailure.offline);
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) {
        throw const CoreException.cancelled();
      }
      reportGoogleDriveDiagnostic(
        stage,
        GoogleDriveDiagnosticReason.nativeAuthorization,
      );
      throw LocationException(switch (error.code) {
        GoogleSignInExceptionCode.userMismatch ||
        GoogleSignInExceptionCode.clientConfigurationError ||
        GoogleSignInExceptionCode.providerConfigurationError ||
        GoogleSignInExceptionCode.uiUnavailable => LocationFailure.revoked,
        _ => LocationFailure.offline,
      });
    } on FormatException {
      reportGoogleDriveDiagnostic(stage, GoogleDriveDiagnosticReason.malformed);
      throw const LocationException(LocationFailure.revoked);
    } on TypeError {
      reportGoogleDriveDiagnostic(stage, GoogleDriveDiagnosticReason.malformed);
      throw const LocationException(LocationFailure.revoked);
    }
  }

  @override
  Future<LibraryConnection> refresh(LibraryConnection connection) async {
    // Renew lazily on an actual network operation. Opening kept books offline
    // does not require a credential-store or token-endpoint round trip.
    _key(connection);
    return connection;
  }

  @override
  Future<LibraryLocation> open(LibraryConnection connection) async {
    final key = _key(connection);
    return GoogleDriveLocation(
      connection.id,
      DriveTransport(({bool renew = false}) => _token(key, renew: renew)),
    );
  }

  @override
  bool sameAccess(LibraryConnection first, LibraryConnection second) =>
      first.configuration['credential'] == second.configuration['credential'];

  @override
  Future<void> release(LibraryConnection connection) async {
    final key = _key(connection);
    // Marked before deleting, so a renewal never writes the credential back;
    // the mark stays once deleting succeeds.
    final marked = _released.add(key);
    try {
      // Google revocation is project-wide, NOT per token/connection. Deleting
      // this device-local credential leaves independent connections
      // authorized.
      await _inVault(key, () => _credentials.delete(key));
    } catch (_) {
      // The connection stays saved when its credential cannot be deleted,
      // so it must keep working once the vault opens again.
      if (marked) _released.remove(key);
      rethrow;
    }
  }
}
