import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shosai_core/shosai_core.dart';
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/core/library_folders.dart';

sealed class FoldersMessage {
  const FoldersMessage();
}

final class FoldersStarted extends FoldersMessage {
  const FoldersStarted({this.then});

  /// The add request the dialog was opened for, sent once the connections
  /// have loaded (Add books opens the dialog straight into a connection).
  final FoldersMessage? then;
}

final class FoldersAddRequested extends FoldersMessage {
  const FoldersAddRequested();
}

final class FoldersAddDropboxRequested extends FoldersMessage {
  const FoldersAddDropboxRequested();
}

final class FoldersAddGoogleDriveRequested extends FoldersMessage {
  const FoldersAddGoogleDriveRequested();
}

/// Opens the first connection that must be reconnected, if any: the
/// library's reconnect notice leads here.
final class FoldersAttentionRequested extends FoldersMessage {
  const FoldersAttentionRequested();
}

final class FoldersSelected extends FoldersMessage {
  const FoldersSelected(this.id);
  final String id;
}

/// Closes a connection's details, including a folder being chosen; a new
/// connection whose folder was not chosen yet is released.
final class FoldersClosed extends FoldersMessage {
  const FoldersClosed();
}

/// Runs [message] now, or once the work in progress and any new connection
/// waiting for its folder are done: Add books and the library's reconnect
/// notice ask through this so their request is not lost.
final class FoldersQueued extends FoldersMessage {
  const FoldersQueued(this.message);
  final FoldersMessage message;
}

/// The library read its sources again: the connections' status follows it.
final class FoldersStatusChanged extends FoldersMessage {
  const FoldersStatusChanged();
}

/// Tries again to delete the sign-in a disconnect left on this device.
final class FoldersCleanupRetried extends FoldersMessage {
  const FoldersCleanupRetried();
}

final class FoldersChooseDirectoryRequested extends FoldersMessage {
  const FoldersChooseDirectoryRequested();
}

final class FoldersReconnectRequested extends FoldersMessage {
  const FoldersReconnectRequested();
}

final class FoldersCheckBooksRequested extends FoldersMessage {
  const FoldersCheckBooksRequested();
}

final class FoldersDirectorySaved extends FoldersMessage {
  const FoldersDirectorySaved();
}

final class FoldersCancelRequested extends FoldersMessage {
  const FoldersCancelRequested();
}

final class FoldersRetryRequested extends FoldersMessage {
  const FoldersRetryRequested();
}

final class FoldersEntryChosen extends FoldersMessage {
  const FoldersEntryChosen(this.entry);
  final LocationEntry entry;
}

final class FoldersBackRequested extends FoldersMessage {
  const FoldersBackRequested();
}

final class FoldersNextRequested extends FoldersMessage {
  const FoldersNextRequested();
}

/// Names the selected connection; its kind and books stay as they are.
final class FoldersRenameRequested extends FoldersMessage {
  const FoldersRenameRequested(this.name);
  final String name;
}

final class FoldersRemoveRequested extends FoldersMessage {
  const FoldersRemoveRequested(this.id);
  final String id;
}

final class _FoldersLoaded extends FoldersMessage {
  const _FoldersLoaded(
    this.revision,
    this.grants, {
    this.failures = const {},
    this.selected,
    this.then,
    this.verification,
  });
  final int revision;
  final List<LibraryConnection> grants;
  final Map<String, LocationFailure?> failures;
  final String? selected;
  final FoldersMessage? then;
  final ({int verified, int unavailable})? verification;
}

final class _FoldersListed extends FoldersMessage {
  const _FoldersListed(this.revision, this.page);
  final int revision;
  final LocationPage page;
}

final class _FoldersAuthorized extends FoldersMessage {
  const _FoldersAuthorized(this.revision, this.grant);
  final int revision;
  final LibraryConnection grant;
}

final class _FoldersFailed extends FoldersMessage {
  const _FoldersFailed(this.revision, this.error);
  final int revision;
  final Object error;
}

@immutable
final class FoldersModel {
  const FoldersModel({
    this.grants = const [],
    this.failures = const {},
    this.selected,
    this.parents = const [],
    this.entries = const [],
    this.nextCursor,
    this.busy = false,
    this.error,
    this.choosingDirectory = false,
    this.pending,
    this.saving = false,
    this.verification,
  });
  final List<LibraryConnection> grants;

  /// Each connection's last scan or refresh failure, by id; absent when it
  /// last read without one.
  final Map<String, LocationFailure?> failures;
  final String? selected;
  final List<LocationEntry> parents;
  final List<LocationEntry> entries;
  final String? nextCursor;
  final bool busy;
  final Object? error;
  final bool choosingDirectory;
  final LibraryConnection? pending;
  final bool saving;
  final ({int verified, int unavailable})? verification;
}

/// Connects a Dropbox source with the id given, signing in to the Dropbox app
/// [appKey] names, or to the build's own app when it is null.
typedef DropboxSetup =
    Future<LibraryConnection?> Function(String id, {String? appKey});

bool _anyAppKey(String _) => true;

/// Settings-local navigation state. Connections and imported content belong to
/// the shared application service, so closing this controller cancels work but
/// never destroys durable books or notes.
final class FoldersController extends ChangeNotifier {
  FoldersController({
    required LibraryFolders folders,
    required Future<LibraryConnection?> Function(String id) setup,
    required Future<bool> Function(LibraryConnection connection) confirmRemoval,
    DropboxSetup? setupDropbox,
    bool Function(String appKey) dropboxSignsIn = _anyAppKey,
    Future<LibraryConnection?> Function(String id)? setupGoogleDrive,
    this.supportsFolders = true,
  }) : _folders = folders,
       _setup = setup,
       _setupDropbox = setupDropbox,
       _dropboxSignsIn = dropboxSignsIn,
       _setupGoogleDrive = setupGoogleDrive,
       _confirmRemoval = confirmRemoval;
  final LibraryFolders _folders;
  final Future<LibraryConnection?> Function(String id) _setup;
  final DropboxSetup? _setupDropbox;

  /// Whether this device can sign in to the Dropbox app [appKey] names.
  final bool Function(String appKey) _dropboxSignsIn;
  bool get supportsDropbox => _setupDropbox != null;
  final Future<LibraryConnection?> Function(String id)? _setupGoogleDrive;
  bool get canAddGoogleDrive => _setupGoogleDrive != null;

  /// Whether [grant] can be authorized again under its own id. Only an
  /// account signs in again: a folder chosen again could be another folder
  /// with the same layout, so a folder is disconnected and added anew. A
  /// Dropbox source signs in to the app it was connected with, since another
  /// app shows another app folder; a device that cannot sign in to that app
  /// keeps the source, to be signed in again from the version that connected
  /// it.
  bool canReconnect(LibraryConnection grant) => switch (grant.provider) {
    'google-drive' => canAddGoogleDrive,
    'dropbox' => switch (grant.configuration['clientId']) {
      // Without its saved app, signing in would pick the build's own app.
      final appKey? when appKey.isNotEmpty =>
        supportsDropbox && _dropboxSignsIn(appKey),
      _ => false,
    },
    _ => false,
  };

  /// Whether device folders can be connected here; phones and tablets read
  /// books only from files and storage accounts.
  final bool supportsFolders;
  final Future<bool> Function(LibraryConnection connection) _confirmRemoval;
  FoldersModel _model = const FoldersModel();

  /// Whether a connection was added, reconnected, pointed at another folder,
  /// checked or removed since this controller started, so the library
  /// rescans its sources once the controller is done.
  bool get changed => _changed;
  bool _changed = false;
  FoldersModel get model => _model;
  int _revision = 0;
  bool _closed = false;
  CancellationToken? _cancellation;
  final Set<Future<void>> _running = {};
  final Map<LibraryConnection, Future<void>> _discards = {};
  FoldersMessage? _queued;

  /// Changes to the sources being saved, each until its refreshed list is
  /// read: closing the details and leaving Settings wait for these alone,
  /// never for a sign-in still open in the browser.
  final Set<Future<void>> _commits = {};

  /// Disconnected sources whose sign-in could not be deleted from this
  /// device; the library keeps them until deleting them succeeds.
  List<LibraryConnection> get cleanupPending => _folders.pendingReleases;

  /// Whether deleting the sign-ins in [cleanupPending] can be tried again
  /// now; it waits while a folder is being chosen.
  bool get canRetryCleanup =>
      cleanupPending.isNotEmpty &&
      !_model.busy &&
      _model.pending == null &&
      !_model.choosingDirectory;

  /// Completes once every change to the sources has been saved, so
  /// [changed] is final for the library's rescan; [drain] also waits for
  /// abandoned sign-ins to return and be released.
  Future<void> settled() async {
    while (_commits.isNotEmpty) {
      await Future.wait(List.of(_commits));
    }
  }

  Future<void> drain() async {
    while (_running.isNotEmpty) {
      await Future.wait(List.of(_running));
    }
  }

  void _emit(FoldersModel value) {
    if (!_closed) {
      _model = value;
      notifyListeners();
    }
  }

  void dispatch(FoldersMessage message) {
    if (_closed) return;
    _handle(message);
    if (_queued case final queued?
        when !_model.busy && _model.pending == null) {
      _queued = null;
      _handle(queued);
    }
  }

  void _handle(FoldersMessage message) {
    switch (message) {
      case FoldersStarted():
        if (_model.busy) return;
        _effect(
          (revision, _) async => _FoldersLoaded(
            revision,
            await _folders.list(),
            failures: _folders.failures,
            then: message.then,
          ),
        );
      case FoldersAddRequested() ||
          FoldersAddDropboxRequested() ||
          FoldersAddGoogleDriveRequested():
        // A new connection still waiting for its folder would be lost.
        if (_model.busy || _model.pending != null) return;
        if (message is FoldersAddRequested && !supportsFolders) return;
        final setup = switch (message) {
          FoldersAddDropboxRequested() => switch (_setupDropbox) {
            final setup? => (String id) => setup(id),
            null => null,
          },
          FoldersAddGoogleDriveRequested() => _setupGoogleDrive,
          _ => _setup,
        };
        if (setup == null) return;
        _effect((revision, cancellation) async {
          final grant = await setup(LibraryFolders.newId());
          if (grant != null) {
            if (_closed || revision != _revision) {
              await _discard(grant);
              cancellation.throwIfCancelled();
            }
            if (message is! FoldersAddRequested) {
              return _FoldersAuthorized(revision, grant);
            }
            return _committing(() async {
              try {
                await _folders.add(grant);
                _changed = true;
              } catch (_) {
                await _discard(grant);
                rethrow;
              }
              return _FoldersLoaded(
                revision,
                await _folders.list(),
                failures: _folders.failures,
              );
            });
          }
          return _FoldersLoaded(
            revision,
            await _folders.list(),
            failures: _folders.failures,
          );
        });
      case FoldersAttentionRequested():
        if (_model.busy || _model.pending != null) return;
        final grant = _model.grants
            .where(
              (grant) => _model.failures[grant.id] == LocationFailure.revoked,
            )
            .firstOrNull;
        if (grant != null) dispatch(FoldersSelected(grant.id));
      case FoldersSelected():
        if (_model.busy || _model.pending != null) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: _model.failures,
            selected: message.id,
          ),
        );
      case FoldersClosed():
        if (_model.saving || _model.selected == null) return;
        if (_model.pending != null) {
          dispatch(const FoldersCancelRequested());
          return;
        }
        // Work still running for the details is cancelled, and a sign-in
        // that returns later is released. A reconnect or disconnect already
        // saving settles, and the list is read again once it has.
        final commits = List.of(_commits);
        _cancellation?.cancel();
        _emit(FoldersModel(grants: _model.grants, failures: _model.failures));
        if (commits.isEmpty) {
          _revision++;
          return;
        }
        _effect((revision, _) async {
          await Future.wait(commits);
          return _FoldersLoaded(
            revision,
            await _folders.list(),
            failures: _folders.failures,
          );
        });
      case FoldersQueued():
        _queued = message.message;
      case FoldersCleanupRetried():
        if (!canRetryCleanup) return;
        _effect((revision, _) async {
          await _folders.releasePending();
          return _FoldersLoaded(
            revision,
            await _folders.list(),
            failures: _folders.failures,
            selected: _model.selected,
          );
        });
      case FoldersStatusChanged():
        final failures = _folders.failures;
        if (mapEquals(failures, _model.failures)) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: failures,
            selected: _model.selected,
            parents: _model.parents,
            entries: _model.entries,
            nextCursor: _model.nextCursor,
            busy: _model.busy,
            error: _model.error,
            choosingDirectory: _model.choosingDirectory,
            pending: _model.pending,
            saving: _model.saving,
            verification: _model.verification,
          ),
        );
      case FoldersReconnectRequested():
        if (_model.busy || _model.pending != null || _model.choosingDirectory) {
          return;
        }
        final previous = _model.grants
            .where((grant) => grant.id == _model.selected)
            .firstOrNull;
        if (previous == null || !canReconnect(previous)) return;
        _effect((revision, cancellation) async {
          final authorization = previous.provider == 'dropbox'
              ? await _setupDropbox!(
                  previous.id,
                  appKey: previous.configuration['clientId'],
                )
              : await _setupGoogleDrive!(previous.id);
          if (authorization == null) {
            cancellation.throwIfCancelled();
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
              selected: previous.id,
            );
          }
          try {
            cancellation.throwIfCancelled();
          } catch (_) {
            await _discard(authorization);
            rethrow;
          }
          return _committing(() async {
            try {
              await _folders.reconnect(
                previous,
                authorization,
                cancellation: cancellation,
              );
              _changed = true;
            } finally {
              // Adopted credentials are retained; every other completion,
              // including authorization returning after close, is released.
              await _discard(authorization);
            }
            cancellation.throwIfCancelled();
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
              selected: previous.id,
            );
          });
        });
      case FoldersRenameRequested():
        if (_model.busy ||
            _model.selected == null ||
            _model.pending != null ||
            _model.choosingDirectory) {
          return;
        }
        final id = _model.selected!;
        _effect(
          (revision, _) => _committing(() async {
            await _folders.rename(id, message.name);
            _changed = true;
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
              selected: id,
            );
          }),
        );
      case FoldersCheckBooksRequested():
        if (_model.busy ||
            _model.selected == null ||
            _model.pending != null ||
            _model.choosingDirectory) {
          return;
        }
        final id = _model.selected!;
        _effect(
          (revision, cancellation) => _committing(() async {
            final verification = await _folders.revalidate(
              id,
              cancellation: cancellation,
            );
            _changed = true;
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
              selected: id,
              verification: verification,
            );
          }),
        );
      case FoldersChooseDirectoryRequested():
        if (_model.busy || _model.selected == null) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: _model.failures,
            selected: _model.selected,
            choosingDirectory: true,
          ),
        );
        _browse();
      case FoldersDirectorySaved():
        if (_model.busy || !_model.choosingDirectory || _model.error != null) {
          return;
        }
        final id = _model.selected!;
        final pending = _model.pending;
        final directory = _model.parents.lastOrNull;
        final label = directory == null
            ? null
            : _model.parents.map((entry) => entry.name).join('/');
        _effect(
          (revision, _) => _committing(() async {
            if (pending != null) {
              // Explicit confirmation is the adoption boundary, including
              // root.
              await _folders.add(pending.withDirectory(directory?.key, label));
            } else {
              await _folders.configure(
                id,
                directory: directory?.key,
                label: label,
              );
            }
            _changed = true;
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
              selected: id,
            );
          }),
          saving: true,
        );
      case FoldersCancelRequested():
        final pending = _model.pending;
        if (pending == null || _model.saving) return;
        _effect((revision, _) async {
          await _discard(pending);
          return _FoldersLoaded(
            revision,
            await _folders.list(),
            failures: _folders.failures,
          );
        }, saving: true);
      case FoldersRetryRequested():
        if (!_model.busy && _model.choosingDirectory) {
          _browse(cursor: _model.nextCursor);
        }
      case FoldersEntryChosen():
        if (_model.busy || !_model.choosingDirectory) return;
        if (message.entry.isDirectory) {
          _emit(
            FoldersModel(
              grants: _model.grants,
              failures: _model.failures,
              selected: _model.selected,
              choosingDirectory: true,
              pending: _model.pending,
              parents: List.unmodifiable([..._model.parents, message.entry]),
            ),
          );
          _browse();
        }
      case FoldersBackRequested():
        if (_model.saving || (_model.busy && _model.pending == null)) return;
        if (!_model.choosingDirectory) {
          _emit(FoldersModel(grants: _model.grants, failures: _model.failures));
        } else if (_model.parents.isEmpty) {
          if (_model.pending != null) {
            dispatch(const FoldersCancelRequested());
          } else {
            _emit(
              FoldersModel(
                grants: _model.grants,
                failures: _model.failures,
                selected: _model.selected,
              ),
            );
          }
        } else {
          _emit(
            FoldersModel(
              grants: _model.grants,
              failures: _model.failures,
              selected: _model.selected,
              choosingDirectory: true,
              pending: _model.pending,
              parents: List.unmodifiable(
                _model.parents.take(_model.parents.length - 1),
              ),
            ),
          );
          _browse();
        }
      case FoldersNextRequested():
        if (!_model.busy && _model.nextCursor != null) {
          _browse(cursor: _model.nextCursor);
        }
      case FoldersRemoveRequested():
        if (_model.busy) return;
        final grant = _model.grants.firstWhere(
          (entry) => entry.id == message.id,
        );
        _effect((revision, cancellation) async {
          if (!await _confirmRemoval(grant)) {
            return _FoldersLoaded(
              revision,
              await _folders.list(),
              failures: _folders.failures,
            );
          }
          cancellation.throwIfCancelled();
          return _committing(() async {
            Object? failure;
            try {
              // A sign-in that cannot be deleted yet is kept by the library
              // as [cleanupPending]; the source is gone either way.
              await _folders.remove(grant.id);
            } catch (error) {
              failure = error;
            }
            _changed = true;
            final grants = await _folders.list();
            // Only a removal that was not saved reports as a failure.
            if (failure != null &&
                grants.any((entry) => entry.id == grant.id)) {
              throw failure;
            }
            return _FoldersLoaded(
              revision,
              grants,
              failures: _folders.failures,
            );
          });
        });
      case _FoldersLoaded():
        if (message.revision != _revision) return;
        _emit(
          FoldersModel(
            grants: List.unmodifiable(message.grants),
            failures: message.failures,
            selected: message.selected,
            verification: message.verification,
          ),
        );
        if (message.then case final then?) dispatch(then);
      case _FoldersAuthorized():
        if (message.revision != _revision) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: _model.failures,
            selected: message.grant.id,
            pending: message.grant,
            choosingDirectory: true,
          ),
        );
        _browse();
      case _FoldersListed():
        if (message.revision != _revision) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: _model.failures,
            selected: _model.selected,
            choosingDirectory: true,
            pending: _model.pending,
            parents: _model.parents,
            entries: message.page.entries,
            nextCursor: message.page.nextCursor,
          ),
        );
      case _FoldersFailed():
        if (message.revision != _revision) return;
        _emit(
          FoldersModel(
            grants: _model.grants,
            failures: _model.failures,
            selected: _model.selected,
            choosingDirectory: _model.choosingDirectory,
            pending: _model.pending,
            parents: _model.parents,
            entries: _model.entries,
            nextCursor: _model.nextCursor,
            error: message.error,
          ),
        );
    }
  }

  Future<T> _committing<T>(Future<T> Function() run) async {
    final commit = Completer<void>();
    _commits.add(commit.future);
    try {
      return await run();
    } finally {
      _commits.remove(commit.future);
      commit.complete();
    }
  }

  // Cancellation and disposal can overlap. Retain successful cleanup for this
  // dialog's lifetime, but allow a failed credential-store deletion to retry.
  Future<void> _discard(LibraryConnection grant) => _discards[grant] ??=
      _folders.discard(grant).onError<Object>((error, stack) {
        _discards.remove(grant);
        Error.throwWithStackTrace(error, stack);
      });

  void _browse({String? cursor}) {
    final id = _model.selected!;
    final pending = _model.pending;
    final directory = _model.parents.lastOrNull?.key;
    _effect(
      (revision, cancellation) async => _FoldersListed(
        revision,
        pending != null
            ? await _folders.browsePending(
                pending,
                directory: directory,
                cursor: cursor,
                cancellation: cancellation,
              )
            : await _folders.browse(
                id,
                directory: directory,
                cursor: cursor,
                cancellation: cancellation,
              ),
      ),
    );
  }

  void _effect(
    Future<FoldersMessage> Function(int, CancellationToken) run, {
    bool saving = false,
  }) {
    final revision = ++_revision;
    _cancellation?.cancel();
    final cancellation = _cancellation = CancellationToken();
    _emit(
      FoldersModel(
        grants: _model.grants,
        failures: _model.failures,
        selected: _model.selected,
        choosingDirectory: _model.choosingDirectory,
        pending: _model.pending,
        saving: saving,
        parents: _model.parents,
        entries: _model.entries,
        nextCursor: _model.nextCursor,
        busy: true,
      ),
    );
    late final Future<void> pending;
    pending = () async {
      try {
        dispatch(await run(revision, cancellation));
      } catch (error) {
        dispatch(_FoldersFailed(revision, error));
      }
    }().whenComplete(() => _running.remove(pending));
    _running.add(pending);
    unawaited(pending);
  }

  @override
  void dispose() {
    _closed = true;
    _revision++;
    _cancellation?.cancel();
    if (_model.pending case final grant?) {
      // Serialized discard skips an already-adopted grant if confirmation was
      // in flight; otherwise it releases only this unused local credential.
      _effect((revision, _) async {
        await _discard(grant);
        return _FoldersLoaded(revision, const []);
      });
    }
    if (cleanupPending.isNotEmpty) {
      _effect((revision, _) async {
        await _folders.releasePending();
        return _FoldersLoaded(revision, const []);
      });
    }
    super.dispose();
  }
}
