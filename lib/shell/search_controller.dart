import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/records.dart';
import 'package:shosai_flutter/theme_tokens.dart';

/// Which books a search covers.
enum ShellSearchScope { thisBook, allBooks }

/// What a search finds.
enum ShellSearchFilter { everything, text, notes }

/// The search palette: book text and notes across the library or in the book
/// being read (RFD 16, Search; `docs/design-system.md`, SearchPalette).
///
/// It follows the shell's Elm boundary (`docs/flutter-architecture.md`): the
/// palette renders the immutable [ShellSearchModel] and dispatches
/// [ShellSearchMessage] values, and the controller runs the searches. A query
/// waits for typing to pause; each search carries the revision it was started
/// for, so results of a search a newer query superseded are dropped, and the
/// superseded search is cancelled.
class ShellSearchController extends ChangeNotifier {
  ShellSearchController({
    required FlutterBridge bridge,
    this.includeLibraryTitles = false,
    this.debounce = const Duration(
      milliseconds: ShosaiTokens.layoutLibrarySearchDebounceMs,
    ),
  }) : _bridge = bridge,
       _records = recordsOf(bridge);

  final FlutterBridge _bridge;
  final ShosaiRecords _records;
  final bool includeLibraryTitles;

  /// How long typing must pause before a query is searched.
  final Duration debounce;
  ShellSearchModel _model = const ShellSearchModel();
  final Set<BigInt> _cancellations = {};
  Timer? _timer;
  int _revision = 0;
  int _active = 0;
  bool _disposed = false;
  Set<int>? _bookIds;
  Map<String, String> _genreKinds = const {};

  ShellSearchModel get model => _model;

  void dispatch(ShellSearchMessage message) {
    if (_disposed) return;
    switch (message) {
      case ShellSearchBrowseChanged(
        :final query,
        :final filter,
        :final genres,
        :final genreKinds,
        :final browse,
      ):
        _genreKinds = genreKinds;
        final immediate = query == _model.query;
        _emit(
          _model.copyWith(
            query: query,
            filter: filter,
            genres: genres,
            browseLibrary: browse,
          ),
        );
        _search(immediately: immediate);
      case _ShellSearchGenreScopeLoaded(:final revision, :final bookIds):
        if (revision != _revision) return;
        _bookIds = bookIds;
        _startSearch(revision);
      case ShellSearchOpened(:final book, :final query):
        // The palette opens on the book being read, when there is one; the
        // query and filter carry over from the last search unless it opens
        // to search for given text (a reader's selection).
        final next = _model.copyWith(
          query: query,
          book: () => book,
          scope: book == null
              ? ShellSearchScope.allBooks
              : ShellSearchScope.thisBook,
        );
        _emit(next);
        _search(immediately: true);
      case ShellSearchQueryChanged(:final query):
        if (query == _model.query) return;
        _emit(_model.copyWith(query: query));
        _search();
      case ShellSearchScopeChanged(:final scope):
        if (scope == _model.scope ||
            (scope == ShellSearchScope.thisBook && _model.book == null)) {
          return;
        }
        _emit(_model.copyWith(scope: scope));
        _search(immediately: true);
      case ShellSearchFilterChanged(:final filter):
        if (filter == _model.filter) return;
        _emit(_model.copyWith(filter: filter));
        _search(immediately: true);
      case ShellSearchRefreshed():
        _search(immediately: true);
      case _ShellSearchDue(:final revision):
        if (revision == _revision) _start(revision);
      case _ShellSearchNotesFound(:final revision, :final books):
        if (revision != _revision) return;
        _emit(_model.copyWith(notes: books, notesBusy: false));
      case ShellSearchMoreTitlesRequested():
        if (_model.titlesMore && !_model.titlesBusy) _titles(_revision);
      case _ShellSearchTitlesFound(:final revision, :final books, :final more):
        if (revision != _revision) return;
        _emit(
          _model.copyWith(
            books: [..._model.books, ...books],
            titlesBusy: false,
            titlesMore: more,
          ),
        );
      case _ShellSearchTextFound(:final revision, :final book):
        if (revision != _revision) return;
        _emit(_model.copyWith(text: [..._model.text, book]));
      case _ShellSearchTextFinished(:final revision):
        if (revision != _revision) return;
        _emit(_model.copyWith(textBusy: false));
      case _ShellSearchFailed(:final revision, :final error):
        if (revision != _revision) return;
        _emit(
          _model.copyWith(
            notesBusy: false,
            textBusy: false,
            titlesBusy: false,
            error: () => error,
          ),
        );
    }
  }

  /// Supersedes the running search and, unless [immediately], waits for
  /// typing to pause before starting the next.
  void _search({bool immediately = false}) {
    final revision = ++_revision;
    _timer?.cancel();
    for (final cancellation in _cancellations) {
      _bridge.cancel(id: cancellation);
    }
    final query = _model.query.trim();
    final browse = includeLibraryTitles && _model.browseLibrary;
    _emit(
      _model.copyWith(
        notes: const [],
        text: const [],
        books: const [],
        titlesMore: false,
        notesBusy: query.isNotEmpty,
        textBusy: query.isNotEmpty,
        titlesBusy: (query.isNotEmpty || browse) && includeLibraryTitles,
        error: () => null,
      ),
    );
    if (query.isEmpty && !browse) return;
    if (immediately) {
      _start(revision);
    } else {
      _timer = Timer(debounce, () => dispatch(_ShellSearchDue(revision)));
    }
  }

  void _start(int revision) {
    if (!includeLibraryTitles) {
      _startSearch(revision);
      return;
    }
    final genres = _model.genres;
    final notesOnly = _model.filter == ShellSearchFilter.notes;
    _effect(revision, (cancellation) async {
      final bookIds = await _records.librarySearchBookIds(
        genres: genres,
        genreKinds: _genreKinds,
        notesOnly: notesOnly && _model.query.trim().isEmpty,
        cancellationId: cancellation,
      );
      dispatch(_ShellSearchGenreScopeLoaded(revision, bookIds));
    });
  }

  void _startSearch(int revision) {
    final model = _model;
    final query = model.query.trim();
    final bookId = model.scope == ShellSearchScope.thisBook
        ? model.book?.bookId
        : null;
    final notes = model.filter != ShellSearchFilter.text;
    final text = model.filter != ShellSearchFilter.notes;
    final bookIds = _bookIds;
    if (includeLibraryTitles && (text || query.isEmpty)) {
      _titles(revision);
    } else {
      _emit(_model.copyWith(titlesBusy: false));
    }
    if (!notes || query.isEmpty) _emit(_model.copyWith(notesBusy: false));
    if (!text || query.isEmpty) _emit(_model.copyWith(textBusy: false));
    if (notes && query.isNotEmpty) {
      _effect(revision, (cancellation) async {
        final books = await _records.searchLibraryNotes(
          query: query,
          bookId: bookId,
          bookIds: bookIds,
          cancellationId: cancellation,
        );
        dispatch(_ShellSearchNotesFound(revision, books));
      });
    }
    if (text && query.isNotEmpty) {
      _effect(revision, (cancellation) async {
        await _records.searchLibraryText(
          query: query,
          bookId: bookId,
          bookIds: bookIds,
          onBook: (book) => dispatch(_ShellSearchTextFound(revision, book)),
          cancellationId: cancellation,
        );
        dispatch(_ShellSearchTextFinished(revision));
      });
    }
  }

  void _titles(int revision) {
    final query = _model.query.trim();
    final offset = _model.books.length;
    final bookIds = _bookIds;
    _emit(_model.copyWith(titlesBusy: true));
    _effect(revision, (cancellation) async {
      final page = await _records.libraryPage(
        query: query,
        bookIds: bookIds,
        limit: 30,
        offset: offset,
        cancellationId: cancellation,
      );
      dispatch(_ShellSearchTitlesFound(revision, page.books, page.hasMore));
    });
  }

  void _effect(int revision, Future<void> Function(BigInt) body) {
    final BigInt cancellation;
    try {
      cancellation = _bridge.createCancellation();
    } catch (error) {
      dispatch(_ShellSearchFailed(revision, _describe(error)));
      return;
    }
    _cancellations.add(cancellation);
    _active += 1;
    unawaited(() async {
      try {
        await body(cancellation);
      } on FlutterBridgeError catch (error) {
        // A superseded search is cancelled; its failure is no one's.
        if (error.kind != FlutterBridgeErrorKind.cancelled) {
          dispatch(_ShellSearchFailed(revision, error.message));
        }
      } catch (error) {
        dispatch(_ShellSearchFailed(revision, _describe(error)));
      } finally {
        _cancellations.remove(cancellation);
        _bridge.releaseCancellation(id: cancellation);
        _active -= 1;
        _disposeBridgeIfIdle();
      }
    }());
  }

  void _emit(ShellSearchModel next) {
    _model = next;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _revision += 1;
    _timer?.cancel();
    for (final cancellation in _cancellations) {
      _bridge.cancel(id: cancellation);
    }
    _disposeBridgeIfIdle();
    super.dispose();
  }

  /// The bridge outlives the controller until its last search settles.
  void _disposeBridgeIfIdle() {
    if (_disposed && _active == 0 && !_bridge.isDisposed) _bridge.dispose();
  }
}

String _describe(Object error) => switch (error) {
  FlutterBridgeError(:final message) => message,
  _ => 'The search could not be completed.',
};

final class ShellSearchModel {
  const ShellSearchModel({
    this.query = '',
    this.genres = const [],
    this.browseLibrary = false,
    this.book,
    this.scope = ShellSearchScope.allBooks,
    this.filter = ShellSearchFilter.everything,
    this.notes = const [],
    this.text = const [],
    this.books = const [],
    this.notesBusy = false,
    this.textBusy = false,
    this.titlesBusy = false,
    this.titlesMore = false,
    this.error,
  });

  final String query;
  final List<String> genres;
  final bool browseLibrary;

  /// The book being read, which This book searches; null from the library.
  final FlutterLibraryBook? book;
  final ShellSearchScope scope;
  final ShellSearchFilter filter;

  /// Books whose notes hold the query, most recently read first.
  final List<FlutterBookNoteHits> notes;

  /// Books whose text holds the query, in the order they were searched.
  final List<FlutterBookTextHits> text;
  final List<FlutterLibraryBook> books;
  final bool notesBusy;
  final bool textBusy;
  final bool titlesBusy;
  final bool titlesMore;
  final String? error;

  bool get busy => notesBusy || textBusy || titlesBusy;

  ShellSearchModel copyWith({
    String? query,
    List<String>? genres,
    bool? browseLibrary,
    FlutterLibraryBook? Function()? book,
    ShellSearchScope? scope,
    ShellSearchFilter? filter,
    List<FlutterBookNoteHits>? notes,
    List<FlutterBookTextHits>? text,
    List<FlutterLibraryBook>? books,
    bool? notesBusy,
    bool? textBusy,
    bool? titlesBusy,
    bool? titlesMore,
    String? Function()? error,
  }) => ShellSearchModel(
    query: query ?? this.query,
    genres: genres == null ? this.genres : List.unmodifiable(genres),
    browseLibrary: browseLibrary ?? this.browseLibrary,
    book: book == null ? this.book : book(),
    scope: scope ?? this.scope,
    filter: filter ?? this.filter,
    notes: notes == null ? this.notes : List.unmodifiable(notes),
    text: text == null ? this.text : List.unmodifiable(text),
    books: books == null ? this.books : List.unmodifiable(books),
    notesBusy: notesBusy ?? this.notesBusy,
    textBusy: textBusy ?? this.textBusy,
    titlesBusy: titlesBusy ?? this.titlesBusy,
    titlesMore: titlesMore ?? this.titlesMore,
    error: error == null ? this.error : error(),
  );
}

sealed class ShellSearchMessage {
  const ShellSearchMessage();
}

/// Unified Search changes its local criteria atomically, including an empty
/// query used to browse a scope or genre.
final class ShellSearchBrowseChanged extends ShellSearchMessage {
  const ShellSearchBrowseChanged({
    required this.query,
    required this.filter,
    required this.genres,
    this.genreKinds = const {},
    required this.browse,
  });
  final String query;
  final ShellSearchFilter filter;
  final List<String> genres;
  final Map<String, String> genreKinds;
  final bool browse;
}

final class _ShellSearchGenreScopeLoaded extends ShellSearchMessage {
  const _ShellSearchGenreScopeLoaded(this.revision, this.bookIds);
  final int revision;
  final Set<int>? bookIds;
}

/// The personal library changed without changing the active search criteria.
final class ShellSearchRefreshed extends ShellSearchMessage {
  const ShellSearchRefreshed();
}

final class ShellSearchMoreTitlesRequested extends ShellSearchMessage {
  const ShellSearchMoreTitlesRequested();
}

/// The palette opened; [book] is the book being read, if any, and [query]
/// the text to search for, if it opened for some.
final class ShellSearchOpened extends ShellSearchMessage {
  const ShellSearchOpened({this.book, this.query});
  final FlutterLibraryBook? book;
  final String? query;
}

final class ShellSearchQueryChanged extends ShellSearchMessage {
  const ShellSearchQueryChanged(this.query);
  final String query;
}

final class ShellSearchScopeChanged extends ShellSearchMessage {
  const ShellSearchScopeChanged(this.scope);
  final ShellSearchScope scope;
}

final class ShellSearchFilterChanged extends ShellSearchMessage {
  const ShellSearchFilterChanged(this.filter);
  final ShellSearchFilter filter;
}

final class _ShellSearchDue extends ShellSearchMessage {
  const _ShellSearchDue(this.revision);
  final int revision;
}

final class _ShellSearchNotesFound extends ShellSearchMessage {
  const _ShellSearchNotesFound(this.revision, this.books);
  final int revision;
  final List<FlutterBookNoteHits> books;
}

final class _ShellSearchTextFound extends ShellSearchMessage {
  const _ShellSearchTextFound(this.revision, this.book);
  final int revision;
  final FlutterBookTextHits book;
}

final class _ShellSearchTitlesFound extends ShellSearchMessage {
  const _ShellSearchTitlesFound(this.revision, this.books, this.more);
  final int revision;
  final List<FlutterLibraryBook> books;
  final bool more;
}

final class _ShellSearchTextFinished extends ShellSearchMessage {
  const _ShellSearchTextFinished(this.revision);
  final int revision;
}

final class _ShellSearchFailed extends ShellSearchMessage {
  const _ShellSearchFailed(this.revision, this.error);
  final int revision;
  final String error;
}
