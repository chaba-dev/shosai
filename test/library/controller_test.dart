import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/library/view.dart';
import 'package:shosai_flutter/core/bridge.dart';
import 'package:shosai_flutter/core/document_access.dart';
import 'package:shosai_flutter/opened_documents.dart';
import 'package:shosai_flutter/reader/controller.dart' show ReaderPlace;
import '../support/bridge_pdf_engine.dart';
import '../support/bridge_records.dart';

FlutterLibraryBook _book(
  int id,
  String title, {
  FlutterBookProtection protection = FlutterBookProtection.none,
}) => FlutterLibraryBook(
  bookId: id,
  title: title,
  format: FlutterBookFormat.pdf,
  pathKey: '/books/$id.pdf',
  managed: false,
  progress: 0,
  dateAdded: '2026-09-10',
  protection: protection,
);

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _StubLibraryBridge
    with BridgePdfEngine, BridgeRecords
    implements FlutterBridge {
  final pages = <Completer<FlutterLibraryPage>>[];
  final queries = <String?>[];
  final formats = <FlutterBookFormat?>[];
  final sorts = <FlutterLibrarySort>[];
  final offsets = <int>[];
  var disposeCount = 0;
  var removeCalls = 0;
  bool failCancellationCreation = false;
  var _nextCancellation = BigInt.one;

  @override
  bool get isDisposed => disposeCount != 0;

  @override
  void dispose() => disposeCount += 1;

  @override
  BigInt createCancellation() {
    if (failCancellationCreation) {
      throw StateError('the bridge cannot create a cancellation');
    }
    _nextCancellation += BigInt.one;
    return _nextCancellation;
  }

  @override
  bool cancel({required BigInt id}) => true;

  @override
  bool releaseCancellation({required BigInt id}) => true;

  @override
  Future<FlutterLibraryPage> libraryPage({
    String? query,
    FlutterBookFormat? format,
    FlutterLibrarySort sort = FlutterLibrarySort.recent,
    required int limit,
    required int offset,
    required BigInt cancellationId,
  }) {
    queries.add(query);
    formats.add(format);
    sorts.add(sort);
    offsets.add(offset);
    final completer = Completer<FlutterLibraryPage>();
    pages.add(completer);
    return completer.future;
  }

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({
    required int bookId,
  }) async {
    removeCalls += 1;
    return const FlutterLibraryRemoveOutcome(
      removed: true,
      managedFileDeletionPending: false,
    );
  }

  FlutterReaderSettings storedSettings = const FlutterReaderSettings(
    continuous: false,
    theme: 'light',
    epubFontSize: 18,
    epubLineSpacing: 1.5,
    pdfZoom: 0,
  );
  final savedSettings = <FlutterReaderSettings>[];

  /// Holds each settings write's completion until it completes. The store
  /// applies writes in the order they are made, as SQLite does.
  Completer<void>? saveGate;

  /// When set, every settings write fails with it.
  Object? saveError;

  @override
  Future<FlutterReaderSettings> loadReaderSettings({
    required BigInt cancellationId,
  }) async => storedSettings;

  @override
  Future<void> saveReaderSettings({
    required FlutterReaderSettings value,
  }) async {
    await saveGate?.future;
    if (saveError case final error?) throw error;
    savedSettings.add(value);
    storedSettings = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ProtectedLibraryBridge extends _StubLibraryBridge
    implements DocumentAccessHost {
  @override
  Future<FlutterBookProtection> bookProtection({
    required int bookId,
    required BigInt cancellationId,
  }) async =>
      bookId == 2 ? FlutterBookProtection.drm : FlutterBookProtection.password;

  @override
  Future<bool> unlockPdf({
    int? bookId,
    required String pathKey,
    String? password,
    required BigInt cancellationId,
  }) async => password == 'synthetic-correct';
}

LibraryController _controller(_StubLibraryBridge bridge) => LibraryController(
  bridge: bridge,
  confirmRemoval: (_) async => true,
  pickImport: () async => null,
  openBook: (_) async {},
  drainReaderSaves: (_) async {},
);

/// A controller that records whether a model notification arrived while a
/// dispatch was running.
///
/// Package 3B requires asynchronous results to report back as typed messages
/// and the message handler to own the transition, so the removal-pending state
/// must be published from inside `dispatch`.
class _ObservingController extends LibraryController {
  _ObservingController({
    required super.bridge,
    required super.confirmRemoval,
    required super.pickImport,
    required super.openBook,
    required super.drainReaderSaves,
  });

  bool inDispatch = false;
  final List<int?> removingBookIds = <int?>[];

  @override
  void dispatch(LibraryMessage message) {
    inDispatch = true;
    try {
      super.dispatch(message);
    } finally {
      inDispatch = false;
    }
  }
}

void main() {
  test(
    'locked PDFs open only after successful unlock; DRM stays on the shelf',
    () async {
      final bridge = _ProtectedLibraryBridge();
      final opened = <FlutterLibraryBook>[];
      final requests = <PdfPasswordRequest>[];
      var explanations = 0;
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => true,
        pickImport: () async => null,
        openBook: (book) async => opened.add(book),
        drainReaderSaves: (_) async {},
        showLockedBook: () async {
          explanations++;
        },
        passwordPrompt: (request) async {
          requests.add(request);
          expect(opened, isEmpty);
          return requests.length == 1 ? 'synthetic-wrong' : 'synthetic-correct';
        },
      );
      addTearDown(controller.dispose);
      controller.dispatch(
        LibraryBookOpened(
          _book(1, 'Locked PDF', protection: FlutterBookProtection.password),
        ),
      );
      await _settle();
      expect(requests.map((r) => r.error), [
        null,
        'That password didn’t work. Try again.',
      ]);
      expect(opened.map((b) => b.bookId), [1]);
      for (final page in bridge.pages.where((page) => !page.isCompleted)) {
        page.complete(const FlutterLibraryPage(books: [], hasMore: false));
      }
      await _settle();
      expect(controller.model.busy, isFalse);
      controller.dispatch(
        LibraryBookOpened(
          _book(2, 'DRM EPUB', protection: FlutterBookProtection.drm),
        ),
      );
      await _settle();
      expect(explanations, 1);
      expect(opened.map((b) => b.bookId), [1]);
      bridge.pages.last.complete(
        const FlutterLibraryPage(books: [], hasMore: false),
      );
      await _settle();
      expect(controller.model.error, isNull);
      expect(controller.model.busy, isFalse);
    },
  );

  test(
    'cancelled and superseded unlocks never navigate and release the shelf',
    () async {
      for (final superseded in [false, true]) {
        final bridge = _ProtectedLibraryBridge();
        final prompt = Completer<String?>();
        final opened = <FlutterLibraryBook>[];
        final controller = LibraryController(
          bridge: bridge,
          confirmRemoval: (_) async => true,
          pickImport: () async => null,
          openBook: (book) async => opened.add(book),
          drainReaderSaves: (_) async {},
          passwordPrompt: (_) => prompt.future,
        );
        controller.dispatch(
          LibraryBookOpened(
            _book(1, 'Locked PDF', protection: FlutterBookProtection.password),
          ),
        );
        await _settle();
        if (superseded) controller.dispatch(const LibraryOperationCancelled());
        prompt.complete(superseded ? 'synthetic-correct' : null);
        await _settle();
        expect(opened, isEmpty);
        bridge.pages.last.complete(
          const FlutterLibraryPage(books: [], hasMore: false),
        );
        await _settle();
        expect(controller.model.error, isNull);
        expect(controller.model.busy, isFalse);
        controller.dispose();
      }
    },
  );

  test('a completed page publishes books and reader settings', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    expect(bridge.pages, hasLength(1));
    expect(controller.model.busy, isTrue);
    expect(
      controller.model.settings,
      isNotNull,
      reason: 'connection recovery does not wait for the shelf load',
    );

    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    expect(controller.model.loaded, isTrue);
    expect(controller.model.books.single.title, 'A Book');
    expect(controller.model.hasMore, isTrue);
    expect(controller.model.settings, isNotNull);
    expect(controller.model.busy, isFalse);

    controller.dispose();
    await _settle();
  });

  test(
    'a shelf load failure leaves settings available for connection recovery',
    () async {
      final bridge = _StubLibraryBridge();
      final controller = _controller(bridge);
      controller.dispatch(const LibraryStarted());
      await _settle();
      bridge.pages.single.completeError(StateError('source scan failed'));
      await _settle();
      expect(controller.model.settings, isNotNull);
      expect(controller.model.loading, isFalse);
      expect(controller.model.loadError, isNotNull);
      controller.dispose();
      await _settle();
    },
  );

  test('a stale page cannot replace a newer query result', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();

    controller.dispatch(const LibraryQueryChanged('new'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await _settle();
    expect(bridge.pages, hasLength(2));

    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'New')], hasMore: false),
    );
    await _settle();
    bridge.pages.first.complete(
      FlutterLibraryPage(books: [_book(1, 'Old')], hasMore: false),
    );
    await _settle();

    expect(controller.model.books.single.title, 'New');
    expect(controller.model.query, 'new');

    controller.dispose();
    await _settle();
  });

  test('changing the format filter reloads with that format', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();

    controller.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await _settle();

    expect(bridge.formats.last, FlutterBookFormat.epub);
    expect(controller.model.format, FlutterBookFormat.epub);

    controller.dispose();
    await _settle();
  });

  test('changing the sort reloads page one in that order', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(
        books: [_book(1, 'B Book')],
        hasMore: true,
        bookCount: 60,
      ),
    );
    await _settle();
    expect(controller.model.bookCount, 60);

    controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await _settle();
    expect(bridge.sorts.last, FlutterLibrarySort.title);
    expect(bridge.offsets.last, 0);
    expect(controller.model.sort, FlutterLibrarySort.title);

    // The shelf still shows the old order until its page arrives; the scroll
    // trigger cannot append a page in either order meanwhile.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.pages, hasLength(2));

    // Choosing the order already shown asks for nothing.
    controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await _settle();
    expect(bridge.pages, hasLength(2));

    // The order is saved with the settings.
    expect(bridge.savedSettings.single.librarySort, FlutterLibrarySort.title);
    expect(controller.model.settings?.librarySort, FlutterLibrarySort.title);
    expect(controller.model.error, isNull);

    controller.dispose();
    await _settle();
  });

  test('the first page lists the shelf in its saved order', () async {
    final bridge = _StubLibraryBridge()
      ..storedSettings = const FlutterReaderSettings(
        continuous: false,
        theme: 'light',
        epubFontSize: 18,
        epubLineSpacing: 1.5,
        pdfZoom: 0,
        librarySort: FlutterLibrarySort.author,
      );
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    expect(bridge.sorts.single, FlutterLibrarySort.author);
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    expect(controller.model.sort, FlutterLibrarySort.author);

    // The next page continues in that order.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.sorts.last, FlutterLibrarySort.author);
    expect(bridge.offsets.last, 1);

    controller.dispose();
    await _settle();
  });

  test('an order chosen before the settings arrive is kept', () async {
    final bridge = _StubLibraryBridge()
      ..storedSettings = const FlutterReaderSettings(
        continuous: false,
        theme: 'light',
        epubFontSize: 18,
        epubLineSpacing: 1.5,
        pdfZoom: 0,
        librarySort: FlutterLibrarySort.author,
      );
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    await _settle();
    expect(bridge.sorts.last, FlutterLibrarySort.title);
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();

    expect(controller.model.sort, FlutterLibrarySort.title);
    expect(controller.model.settings?.librarySort, FlutterLibrarySort.title);
    // It is saved too, so the next start lists the shelf in it.
    expect(bridge.storedSettings.librarySort, FlutterLibrarySort.title);

    controller.dispose();
    await _settle();
  });

  test('the layout is saved, and one chosen before the settings arrive is '
      'kept', () async {
    final bridge = _StubLibraryBridge()
      ..storedSettings = const FlutterReaderSettings(
        continuous: false,
        theme: 'light',
        epubFontSize: 18,
        epubLineSpacing: 1.5,
        pdfZoom: 0,
        libraryLayout: FlutterLibraryLayout.list,
      );
    final controller = _controller(bridge);

    // The grid is already on screen, but choosing it still outranks the
    // saved list that is loading.
    controller.dispatch(const LibraryStarted());
    controller.dispatch(const LibraryLayoutChanged(FlutterLibraryLayout.grid));
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();
    expect(controller.model.layout, FlutterLibraryLayout.grid);
    expect(bridge.storedSettings.libraryLayout, FlutterLibraryLayout.grid);

    // A later choice is shown and saved, without reloading the shelf.
    final pages = bridge.pages.length;
    controller.dispatch(const LibraryLayoutChanged(FlutterLibraryLayout.list));
    await _settle();
    expect(controller.model.layout, FlutterLibraryLayout.list);
    expect(bridge.storedSettings.libraryLayout, FlutterLibraryLayout.list);
    expect(bridge.pages, hasLength(pages));

    controller.dispose();
    await _settle();
  });

  test('changes made while the settings save are all kept', () async {
    final bridge = _StubLibraryBridge();
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();

    // The page's write is still running when the order and the Pages
    // setting change.
    bridge.saveGate = Completer<void>();
    controller.dispatch(
      LibrarySettingsChanged(
        controller.model.settings!.copyWith(theme: 'dark'),
      ),
    );
    await _settle();
    controller.dispatch(const LibrarySortChanged(FlutterLibrarySort.title));
    controller.dispatch(const LibraryDisplayChanged(twoPages: false));
    await _settle();
    bridge.saveGate!.complete();
    await _settle();

    const expected = (theme: 'dark', sort: FlutterLibrarySort.title);
    for (final settings in [
      bridge.storedSettings,
      controller.model.settings!,
    ]) {
      expect((theme: settings.theme, sort: settings.librarySort), expected);
      expect(settings.twoPages, isFalse);
    }
    expect(controller.model.error, isNull);

    controller.dispose();
    await _settle();
  });

  test('showing adult books waits for the 18+ confirmation', () async {
    final bridge = _StubLibraryBridge();
    var answer = false;
    var asked = 0;
    var hideSaved = 0;
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      onHideAdultSaved: () => hideSaved++,
      confirmAdult: () async {
        asked++;
        return answer;
      },
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();

    // Declined: nothing changes or is saved.
    controller.dispatch(const LibraryShowAdultRequested(true));
    await _settle();
    expect(asked, 1);
    expect(controller.model.settings!.showAdultBooks, isFalse);
    expect(bridge.savedSettings, isEmpty);

    answer = true;
    controller.dispatch(const LibraryShowAdultRequested(true));
    await _settle();
    expect(controller.model.settings!.showAdultBooks, isTrue);
    expect(bridge.storedSettings.showAdultBooks, isTrue);

    // Turning it off needs no confirmation.
    controller.dispatch(const LibraryShowAdultRequested(false));
    await _settle();
    expect(asked, 2);
    expect(bridge.storedSettings.showAdultBooks, isFalse);

    // Hiding adult personal books reloads the library once it is saved.
    final pages = bridge.pages.length;
    controller.dispatch(
      LibrarySettingsChanged(
        controller.model.settings!.copyWith(hideAdultBooks: true),
      ),
    );
    await _settle();
    expect(bridge.storedSettings.hideAdultBooks, isTrue);
    expect(bridge.pages.length, pages + 1);
    // Search's existing title matches are read again too, but only for Hide.
    expect(hideSaved, 1);

    controller.dispose();
    await _settle();
  });

  test(
    'adult settings survive stale edits, failed writes and closing',
    () async {
      final bridge = _StubLibraryBridge();
      final confirm = Completer<bool>();
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => true,
        confirmAdult: () => confirm.future,
        pickImport: () async => null,
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );
      controller.dispatch(const LibraryStarted());
      await _settle();
      bridge.pages.single.complete(
        FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
      );
      await _settle();

      // A stale snapshot cannot turn Show 18+ on without the confirmation.
      final stale = controller.model.settings!.copyWith(showAdultBooks: true);
      controller.dispatch(LibrarySettingsChanged(stale));
      await _settle();
      expect(bridge.storedSettings.showAdultBooks, isFalse);

      // Hide is saved, then a queued unrelated write fails: the shelf still
      // reloads for the saved Hide.
      final pages = bridge.pages.length;
      final hideWrite = bridge.saveGate = Completer<void>();
      controller.dispatch(
        LibrarySettingsChanged(
          controller.model.settings!.copyWith(hideAdultBooks: true),
        ),
      );
      await _settle();
      final themeWrite = bridge.saveGate = Completer<void>();
      controller.dispatch(
        LibrarySettingsChanged(
          controller.model.settings!.copyWith(theme: 'dark'),
        ),
      );
      await _settle();
      hideWrite.complete();
      await _settle();
      expect(bridge.storedSettings.hideAdultBooks, isTrue);
      bridge.saveError = StateError('disk full');
      themeWrite.complete();
      await _settle();
      expect(controller.model.failure, LibraryFailure.settings);
      expect(bridge.storedSettings.theme, isNot('dark'));
      expect(bridge.pages.length, pages + 1);
      bridge.saveGate = null;
      bridge.saveError = null;
      bridge.pages.last.complete(
        FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
      );
      await _settle();

      // Closing while the 18+ dialog is open still releases the bridge.
      controller.dispatch(const LibraryShowAdultRequested(true));
      await _settle();
      controller.dispose();
      confirm.complete(true);
      await _settle();
      expect(bridge.isDisposed, isTrue);
      expect(bridge.storedSettings.showAdultBooks, isFalse);
    },
  );

  test(
    'the Pages and Page turn settings are saved with the settings',
    () async {
      final bridge = _StubLibraryBridge();
      final controller = _controller(bridge);

      controller.dispatch(const LibraryStarted());
      await _settle();
      bridge.pages.single.complete(
        FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
      );
      await _settle();

      expect(controller.model.settings?.pageTurn, FlutterPageTurn.flip);
      controller.dispatch(
        const LibraryDisplayChanged(
          twoPages: false,
          pageTurn: FlutterPageTurn.none,
        ),
      );
      await _settle();
      expect(controller.model.settings?.twoPages, isFalse);
      expect(bridge.savedSettings.single.twoPages, isFalse);
      expect(controller.model.settings?.pageTurn, FlutterPageTurn.none);
      expect(bridge.savedSettings.single.pageTurn, FlutterPageTurn.none);

      // The setting already in place is not saved again.
      controller.dispatch(
        const LibraryDisplayChanged(
          twoPages: false,
          pageTurn: FlutterPageTurn.none,
        ),
      );
      await _settle();
      expect(bridge.savedSettings, hasLength(1));

      controller.dispose();
      await _settle();
    },
  );

  test(
    'Settings PDF default survives other Display changes and restart',
    () async {
      final bridge = _StubLibraryBridge();
      var controller = _controller(bridge);
      controller.dispatch(const LibraryStarted());
      await _settle();
      bridge.pages.single.complete(
        FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
      );
      await _settle();

      controller.dispatch(
        LibrarySettingsChanged(
          controller.model.settings!.copyWith(pdfFit: FlutterPdfFit.columns),
        ),
      );
      await _settle();
      controller.dispatch(
        LibrarySettingsChanged(
          controller.model.settings!.copyWith(pdfFit: FlutterPdfFit.fitPage),
        ),
      );
      controller.dispatch(const LibraryDisplayChanged(theme: 'sepia'));
      await _settle();
      expect(bridge.storedSettings.pdfFit, FlutterPdfFit.fitPage);

      controller.dispose();
      await _settle();
      final reopenedBridge = _StubLibraryBridge()
        ..storedSettings = bridge.storedSettings;
      controller = _controller(reopenedBridge);
      controller.dispatch(const LibraryStarted());
      await _settle();
      reopenedBridge.pages.single.complete(
        FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: false),
      );
      await _settle();
      expect(controller.model.settings?.pdfFit, FlutterPdfFit.fitPage);
      expect(controller.model.settings?.theme, 'sepia');
      controller.dispose();
      await _settle();
    },
  );

  test('the reader\'s theme, text size and line spacing are saved', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();
    final before = controller.model.settings!;

    controller.dispatch(const LibraryDisplayChanged(theme: 'sepia'));
    controller.dispatch(
      const LibraryDisplayChanged(fontSize: 22, lineSpacing: 1.8),
    );
    await _settle();
    final saved = bridge.storedSettings;
    expect(
      (
        theme: saved.theme,
        fontSize: saved.epubFontSize,
        lineSpacing: saved.epubLineSpacing,
      ),
      (theme: 'sepia', fontSize: 22.0, lineSpacing: 1.8),
    );
    // Everything else stays as it was.
    expect(
      saved,
      before.copyWith(theme: 'sepia', epubFontSize: 22, epubLineSpacing: 1.8),
    );
    expect(controller.model.settings, saved);

    controller.dispose();
    await _settle();
  });

  test('a failed settings write is retried in place, or dismissed', () async {
    final bridge = _StubLibraryBridge();
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: false),
    );
    await _settle();

    bridge.saveError = Exception('disk full');
    controller.dispatch(const LibraryDisplayChanged(twoPages: false));
    await _settle();
    expect(controller.model.failure, LibraryFailure.settings);

    // A retry saves the settings in place, without the dialog.
    bridge.saveError = null;
    controller.dispatch(const LibrarySettingsSaveRetried());
    await _settle();
    expect(bridge.storedSettings.twoPages, isFalse);
    expect(controller.model.failure, LibraryFailure.none);
    expect(controller.model.error, isNull);

    // A dismissed failure is gone; the setting stays as chosen.
    bridge.saveError = Exception('disk full');
    controller.dispatch(const LibraryDisplayChanged(twoPages: true));
    await _settle();
    expect(controller.model.failure, LibraryFailure.settings);
    controller.dispatch(const LibrarySettingsFailureDismissed());
    await _settle();
    expect(controller.model.failure, LibraryFailure.none);
    expect(controller.model.settings?.twoPages, isTrue);

    controller.dispose();
    await _settle();
  });

  test('the removal-pending transition is published from dispatch', () async {
    final bridge = _HeldRemovalBridge();
    final controller = _ObservingController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );
    controller.addListener(() {
      if (controller.inDispatch) {
        controller.removingBookIds.add(controller.model.removingBookId);
      }
    });

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(3, 'A Book')], hasMore: false),
    );
    await _settle();

    controller.dispatch(LibraryBookRemovalRequested(_book(3, 'A Book')));
    await _settle();
    await _settle();

    expect(
      controller.removingBookIds,
      contains(3),
      reason:
          'the confirmed removal reports back as a typed message and the '
          'handler publishes the pending book, so no continuation writes model '
          'state',
    );
    expect(controller.model.removingBookId, 3);

    // The held removal keeps the pending state until it completes.
    expect(bridge.removeCalls, 1);
    controller.dispose();
    await _settle();
  });

  test('a first-page load publishes the collection loading state', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();

    // The skeleton owns page one: the model says so before the page lands, and
    // the collection can pick its shape from the immutable state.
    expect(controller.model.loading, isTrue);
    expect(controller.model.loadingMore, isFalse);
    expect(controller.model.collectionState, LibraryCollectionState.loading);

    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    expect(controller.model.loading, isFalse);
    expect(controller.model.loadingMore, isFalse);
    expect(controller.model.collectionState, LibraryCollectionState.ready);

    controller.dispose();
    await _settle();
  });

  test('an appended page keeps the grid instead of the skeleton', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();

    expect(controller.model.loading, isTrue);
    expect(controller.model.loadingMore, isTrue);
    expect(
      controller.model.collectionState,
      LibraryCollectionState.ready,
      reason: 'a later page keeps the loaded grid, as the reference does',
    );

    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: false),
    );
    await _settle();

    expect(controller.model.loading, isFalse);
    expect(controller.model.loadingMore, isFalse);
    expect(controller.model.books.map((book) => book.bookId), [1, 2]);

    controller.dispose();
    await _settle();
  });

  test('a paging request while a page is in flight is refused', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();

    // Page one is still in flight: the scroll trigger cannot open a second
    // request for the same page.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.pages, hasLength(1));
    expect(bridge.offsets, [0]);

    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(
      bridge.offsets,
      [0, 1],
      reason: 'an appended page asks for the offset after the loaded books',
    );

    // The append is in flight now. The trigger can fire again before the model
    // it was built with is replaced; the controller refuses those requests, so
    // one page is fetched per completed page rather than two for one trigger.
    controller.dispatch(const LibraryMoreRequested());
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);

    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: false),
    );
    await _settle();
    expect(controller.model.books.map((book) => book.bookId), [1, 2]);
    expect(controller.model.loadingMore, isFalse);

    // Exhaustion: the completed page said there is no next page, so the trigger
    // cannot ask again.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);

    controller.dispose();
    await _settle();
  });

  test('a failed appended page keeps the next page advertised', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    bridge.pages.last.completeError(StateError('the next page failed'));
    await _settle();

    // A failed append keeps the loaded page and its own recovery, and it does
    // not claim the collection is exhausted: the alert's Retry recovers, and
    // the next page stays advertised until then.
    expect(controller.model.books.map((book) => book.bookId), [1]);
    expect(controller.model.loadError, isNotNull);
    expect(controller.model.pagingFailed, isTrue);
    expect(controller.model.hasMore, isTrue);
    expect(controller.model.loading, isFalse);
    expect(controller.model.loadingMore, isFalse);

    // A late trigger cannot retry the failed page by itself: the alert's Retry
    // is the explicit recovery.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);

    // That recovery retries the page that failed, in place, rather than
    // reloading the collection.
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    expect(bridge.offsets, [0, 1, 1]);
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: false),
    );
    await _settle();
    expect(controller.model.books.map((book) => book.bookId), [1, 2]);
    expect(controller.model.loadError, isNull);
    expect(controller.model.pagingFailed, isFalse);

    controller.dispose();
    await _settle();
  });

  test('the paging retry cannot run an unrelated mutation recovery', () async {
    final bridge = _PartialImportBridge();
    var pickerCalls = 0;
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async {
        pickerCalls += 1;
        return const LibraryImportSelection(
          paths: ['/books/a.pdf'],
          managed: false,
        );
      },
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );

    // A partial import leaves its own persistent failure on the alert above the
    // grid.
    controller.dispatch(const LibraryImportRequested());
    await _settle();
    await _settle();
    await _settle();
    expect(controller.model.failure, LibraryFailure.import);
    expect(pickerCalls, 1);
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(9, 'Imported')], hasMore: false),
    );
    await _settle();

    controller.dispatch(const LibraryRefreshed());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    // The append fails while the import failure is still on screen.
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    bridge.pages.last.completeError(StateError('the next page failed'));
    await _settle();
    expect(controller.model.pagingFailed, isTrue);
    expect(controller.model.failure, LibraryFailure.import);

    // The paging row's Retry retries the page. It must not run the mutation's
    // recovery: the two failures share a screen but not a surface.
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    // The partial import reloaded the collection and the refresh reloaded it
    // again before the append; the retry is the second request at the failed
    // offset and nothing else.
    expect(bridge.offsets, [0, 0, 1, 1]);
    expect(
      pickerCalls,
      1,
      reason: 'the paging Retry cannot open the import picker',
    );

    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: false),
    );
    await _settle();
    expect(controller.model.pagingFailed, isFalse);

    // The alert above the grid still recovers its own failure.
    controller.dispatch(const LibraryRetryRequested());
    await _settle();
    expect(pickerCalls, 2, reason: 'the mutation recovery is unchanged');
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(9, 'Imported')], hasMore: false),
    );
    await _settle();

    controller.dispose();
    await _settle();
  });

  test('the paging retry obeys the paging admission', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    Future<void> failAnAppend() async {
      controller.dispatch(const LibraryMoreRequested());
      await _settle();
      bridge.pages.last.completeError(StateError('the next page failed'));
      await _settle();
      expect(controller.model.pagingFailed, isTrue);
    }

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    await failAnAppend();

    // A retry while one is already in flight is refused: it is a recovery, not
    // a new trigger.
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    expect(bridge.offsets, [0, 1, 1]);
    controller.dispatch(const LibraryMoreRetryRequested());
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    expect(bridge.offsets, [0, 1, 1]);
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Another Book')], hasMore: true),
    );
    await _settle();
    await failAnAppend();

    // A filter change owns the collection: the retained failure is stale, so
    // its retry cannot ask for the new filter at the old collection's offset.
    controller.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await _settle();
    final afterFormatChange = List<int>.of(bridge.offsets);
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    expect(
      bridge.offsets,
      afterFormatChange,
      reason: 'a stale paging retry is refused',
    );
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    expect(controller.model.pagingFailed, isFalse);
    await failAnAppend();

    // The same holds inside the search debounce window, before the replacement
    // load has started.
    controller.dispatch(const LibraryQueryChanged('new'));
    await _settle();
    final afterQueryChange = List<int>.of(bridge.offsets);
    controller.dispatch(const LibraryMoreRetryRequested());
    await _settle();
    expect(bridge.offsets, afterQueryChange);

    controller.dispose();
    await _settle();
  });

  test('an append completing inside the debounce is not adopted', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    controller.dispatch(const LibraryMoreRequested());
    await _settle();

    // The query change invalidates the load revision at once, before its
    // debounce starts the replacement: the page that lands inside that window
    // belongs to the collection the user left.
    controller.dispatch(const LibraryQueryChanged('new'));
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Stale')], hasMore: false),
    );
    await _settle();
    expect(controller.model.books.map((book) => book.bookId), [1]);
    expect(controller.model.hasMore, isFalse);

    controller.dispose();
    await _settle();
  });

  test('a failure inside the debounce is not adopted', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    controller.dispatch(const LibraryMoreRequested());
    await _settle();

    controller.dispatch(const LibraryQueryChanged('new'));
    await _settle();
    bridge.pages.last.completeError(StateError('stale failure'));
    await _settle();
    expect(controller.model.loadError, isNull);
    expect(controller.model.pagingFailed, isFalse);

    controller.dispose();
    await _settle();
  });

  test('an append that adds no books is not asked for again', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);
    // The page claims another page but adds nothing, so asking for that offset
    // again would return the same empty page: the trigger is refused until the
    // collection changes.
    bridge.pages.last.complete(
      const FlutterLibraryPage(books: [], hasMore: true),
    );
    await _settle();
    expect(controller.model.hasMore, isTrue);

    controller.dispatch(const LibraryMoreRequested());
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);

    // A replacement load is a new collection, and its pages are asked for
    // normally.
    controller.dispatch(const LibraryRefreshed());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1, 0, 1]);

    controller.dispose();
    await _settle();
  });

  test('a completion after disposal cannot write the model', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 1]);

    controller.dispose();
    await _settle();

    // The disposed controller drains its effect but owns no model state: the
    // page that lands afterwards cannot append itself.
    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Late')], hasMore: false),
    );
    await _settle();
    expect(controller.model.books.map((book) => book.bookId), [1]);
    expect(controller.model.loadError, isNull);
    expect(bridge.disposeCount, 1);
  });

  test('a failure after disposal cannot write the model', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    controller.dispose();
    await _settle();

    bridge.pages.last.completeError(StateError('too late'));
    await _settle();
    expect(controller.model.loadError, isNull);
    expect(controller.model.books.map((book) => book.bookId), [1]);
    expect(bridge.disposeCount, 1);
  });

  test('an append that cannot start keeps the next page advertised', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();

    // The append cannot even create its cancellation: the loaded page and the
    // next page it was advertising survive, with the failure's own recovery.
    bridge.failCancellationCreation = true;
    controller.dispatch(const LibraryMoreRequested());
    await _settle();

    expect(controller.model.books.map((book) => book.bookId), [1]);
    expect(controller.model.loadError, isNotNull);
    expect(controller.model.pagingFailed, isTrue);
    expect(controller.model.hasMore, isTrue);

    controller.dispose();
    await _settle();
  });

  test('a failed replacement page does not advertise another page', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(books: [_book(1, 'A Book')], hasMore: true),
    );
    await _settle();
    expect(controller.model.hasMore, isTrue);

    // A refresh that fails replaces page one, so the collection's length is
    // unknown again: unlike a failed append, there is no next page to advertise
    // until the load is retried, and the trigger cannot ask for one.
    controller.dispatch(const LibraryRefreshed());
    await _settle();
    bridge.pages.last.completeError(StateError('refresh failed'));
    await _settle();

    expect(controller.model.loadError, isNotNull);
    expect(controller.model.pagingFailed, isFalse);
    expect(controller.model.hasMore, isFalse);

    controller.dispatch(const LibraryMoreRequested());
    await _settle();
    expect(bridge.offsets, [0, 0]);

    controller.dispose();
    await _settle();
  });

  test('a load that cannot start still ends the skeleton', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();
    expect(bridge.pages, hasLength(1));
    expect(controller.model.loading, isTrue);

    // The replacement load cannot even create its cancellation, so nothing is
    // left in flight to end the skeleton it replaced.
    bridge.failCancellationCreation = true;
    controller.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await _settle();

    expect(controller.model.loading, isFalse);
    expect(controller.model.loadingMore, isFalse);
    expect(controller.model.loadError, isNotNull);

    // The superseded page is stale: it cannot replace the collection or revive
    // the skeleton.
    bridge.pages.first.complete(
      FlutterLibraryPage(books: [_book(1, 'Stale')], hasMore: false),
    );
    await _settle();
    expect(controller.model.books, isEmpty);
    expect(controller.model.loading, isFalse);

    controller.dispose();
    await _settle();
  });

  test('a stale completion cannot end a newer load skeleton', () async {
    final bridge = _StubLibraryBridge();
    final controller = _controller(bridge);

    controller.dispatch(const LibraryStarted());
    await _settle();

    // A format change starts a newer load; the older page's completion must not
    // clear the loading state the newer load owns.
    controller.dispatch(const LibraryFormatChanged(FlutterBookFormat.epub));
    await _settle();
    expect(bridge.pages, hasLength(2));

    bridge.pages.first.complete(
      FlutterLibraryPage(books: [_book(1, 'Stale')], hasMore: false),
    );
    await _settle();

    expect(controller.model.loading, isTrue);
    expect(controller.model.books, isEmpty);

    bridge.pages.last.complete(
      FlutterLibraryPage(books: [_book(2, 'Current')], hasMore: false),
    );
    await _settle();

    expect(controller.model.loading, isFalse);
    expect(controller.model.books.single.title, 'Current');

    controller.dispose();
    await _settle();
  });

  test('a cancelled import is neutral, not an error surface', () async {
    final bridge = _CancelledImportBridge();
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async =>
          const LibraryImportSelection(paths: ['/books/a.pdf'], managed: false),
      openBook: (_) async {},
      drainReaderSaves: (_) async {},
    );

    controller.dispatch(const LibraryImportRequested());
    await _settle();
    await _settle();
    await _settle();

    // Plan decision 13: cancellation is neutral. The books it did land are
    // reloaded into the grid instead of being reported as a failure.
    expect(controller.model.error, isNull);
    expect(controller.model.failure, LibraryFailure.none);
    expect(bridge.importCalls, 1);
    expect(bridge.pages, hasLength(1));

    controller.dispose();
    await _settle();
  });

  test(
    'a cancelled partial import keeps its failure summary visible',
    () async {
      final bridge = _PartialImportBridge();
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => true,
        pickImport: () async => const LibraryImportSelection(
          paths: ['/books/a.pdf'],
          managed: false,
        ),
        openBook: (_) async {},
        drainReaderSaves: (_) async {},
      );

      controller.dispatch(const LibraryImportRequested());
      await _settle();
      await _settle();
      await _settle();

      expect(controller.model.failure, LibraryFailure.import);
      expect(controller.model.error, contains('Imported 2 books.'));
      expect(controller.model.error, contains('1 failed.'));
      expect(
        controller.model.error,
        isNot(contains('cancelled')),
        reason: 'cancellation is not the failure being reported',
      );

      controller.dispose();
      await _settle();
    },
  );

  for (final closing in [false, true]) {
    test(
      'incoming copies while reading are ${closing ? 'released on disposal' : 'imported after closing the reader'}',
      () async {
        final inbox = await Directory.systemTemp.createTemp(
          'shosai-reader-inbox',
        );
        addTearDown(() => inbox.delete(recursive: true));
        final file = await File(
          '${inbox.path}/incoming.epub',
        ).writeAsString('book');
        final documents = _IncomingDocuments();
        final bridge = _IncomingImportBridge();
        final reader = Completer<void>();
        final controller = LibraryController(
          bridge: bridge,
          confirmRemoval: (_) async => true,
          pickImport: () async => null,
          openBook: (_) => reader.future,
          drainReaderSaves: (_) async {},
          openedDocuments: documents,
        );
        controller.dispatch(const LibraryStarted());
        await _settle();
        bridge.pages.single.complete(
          FlutterLibraryPage(books: [_book(1, 'Reading')], hasMore: false),
        );
        await _settle();
        controller.dispatch(LibraryBookOpened(controller.model.books.single));
        await _settle();
        documents.deliver([file.path]);
        expect(bridge.importedPaths, isEmpty);
        expect(await file.exists(), isTrue);
        if (closing) controller.dispose();
        reader.complete();
        await _settle();
        if (!closing) {
          bridge.pages.last.complete(
            FlutterLibraryPage(books: [_book(1, 'Reading')], hasMore: false),
          );
        }
        for (var attempt = 0; await file.exists() && attempt < 50; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await file.exists(), isFalse);
        expect(bridge.importedPaths, closing ? isEmpty : [file.path]);
        controller.dispose();
        for (final page in bridge.pages) {
          if (!page.isCompleted) {
            page.complete(const FlutterLibraryPage(books: [], hasMore: false));
          }
        }
        await _settle();
      },
    );
  }

  for (final (landed, imported) in [
    ('a new book', 1),
    ('a book already in the library', 0),
  ]) {
    test(
      'a document opened from another app lands $landed and opens it',
      () async {
        final inbox = await Directory.systemTemp.createTemp('shosai-opened');
        addTearDown(() => inbox.delete(recursive: true));
        final file = await File(
          '${inbox.path}/opened.epub',
        ).writeAsString('book');
        final documents = _IncomingDocuments();
        final bridge = _OpenedImportBridge(imported: imported);
        final opened = <int>[];
        final controller = LibraryController(
          bridge: bridge,
          confirmRemoval: (_) async => true,
          pickImport: () async => null,
          openBook: (book) async => opened.add(book.bookId),
          drainReaderSaves: (_) async {},
          openedDocuments: documents,
        );
        controller.dispatch(const LibraryStarted());
        await _settle();
        bridge.pages.single.complete(
          const FlutterLibraryPage(books: [], hasMore: false),
        );
        await _settle();
        documents.deliver([file.path]);
        for (var attempt = 0; opened.isEmpty && attempt < 50; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(bridge.importedPaths, [file.path]);
        expect(opened, [_OpenedImportBridge.firstBookId]);
        expect(controller.model.error, isNull);
        controller.dispose();
        for (final page in bridge.pages) {
          if (!page.isCompleted) {
            page.complete(const FlutterLibraryPage(books: [], hasMore: false));
          }
        }
        await _settle();
      },
    );
  }

  test('documents opened together are imported without opening one', () async {
    final inbox = await Directory.systemTemp.createTemp('shosai-opened');
    addTearDown(() => inbox.delete(recursive: true));
    final files = [
      for (final name in ['one', 'two'])
        (await File('${inbox.path}/$name.epub').writeAsString('book')).path,
    ];
    final documents = _IncomingDocuments();
    final bridge = _OpenedImportBridge(imported: 2);
    final opened = <int>[];
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (book) async => opened.add(book.bookId),
      drainReaderSaves: (_) async {},
      openedDocuments: documents,
    );
    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      const FlutterLibraryPage(books: [], hasMore: false),
    );
    await _settle();
    documents.deliver(files);
    for (var attempt = 0; bridge.pages.length < 2 && attempt < 50; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(bridge.importedPaths, files);
    expect(opened, isEmpty);
    controller.dispose();
    for (final page in bridge.pages) {
      if (!page.isCompleted) {
        page.complete(const FlutterLibraryPage(books: [], hasMore: false));
      }
    }
    await _settle();
  });

  for (final (nextId, disposed) in [(1, false), (2, false), (2, true)]) {
    test('Read during close saves: next=$nextId, disposed=$disposed', () async {
      final bridge = _StubLibraryBridge();
      final dismissed = Completer<void>();
      final saved = Completer<void>();
      final reopened = Completer<void>();
      final opened = <int>[];
      final controller = LibraryController(
        bridge: bridge,
        confirmRemoval: (_) async => true,
        pickImport: () async => null,
        openBook: (book) {
          opened.add(book.bookId);
          return opened.length == 1 ? dismissed.future : reopened.future;
        },
        drainReaderSaves: (_) => saved.future,
      );
      controller.dispatch(const LibraryStarted());
      await _settle();
      final book = _book(1, 'Slow save');
      final other = _book(2, 'Another book');
      bridge.pages.single.complete(
        FlutterLibraryPage(books: [book, other], hasMore: false),
      );
      await _settle();
      controller.dispatch(LibraryBookOpened(book));
      expect(opened, [1]);

      dismissed.complete();
      await _settle();
      // Only saving is delayed: no document operation or store worker is paused.
      controller.dispatch(
        LibraryBookOpened(book, place: const ReaderPlace(3, offset: 42)),
      );
      controller.dispatch(LibraryBookOpened(nextId == 1 ? book : other));
      await _settle();
      expect(opened, [
        1,
      ], reason: 'the old writes must finish before reopening');
      if (disposed) controller.dispose();
      saved.complete();
      await _settle();
      if (!bridge.pages.last.isCompleted) {
        bridge.pages.last.complete(
          FlutterLibraryPage(books: [book, other], hasMore: false),
        );
      }
      await _settle();
      expect(
        opened,
        disposed ? [1] : [1, nextId],
        reason: 'the last Read survives saving, but never controller disposal',
      );
      expect(
        controller.model.readerPlace,
        isNull,
        reason: 'the later ordinary Read supersedes the queued passage too',
      );

      controller.dispose();
      reopened.complete();
      for (final page in bridge.pages) {
        if (!page.isCompleted) {
          page.complete(const FlutterLibraryPage(books: [], hasMore: false));
        }
      }
      await _settle();
    });
  }

  test('an open effect keeps the book it was dispatched with', () async {
    final bridge = _StubLibraryBridge();
    final opened = <FlutterLibraryBook>[];
    final drained = <int>[];
    final openGate = Completer<void>();
    final drainGate = Completer<void>();
    final controller = LibraryController(
      bridge: bridge,
      confirmRemoval: (_) async => true,
      pickImport: () async => null,
      openBook: (book) async {
        opened.add(book);
        await openGate.future;
      },
      drainReaderSaves: (bookId) async {
        drained.add(bookId);
        await drainGate.future;
      },
    );

    final firstResumable = FlutterLibraryBook(
      bookId: 1,
      title: 'Resumable',
      format: FlutterBookFormat.pdf,
      pathKey: '/books/1.pdf',
      managed: true,
      progress: 0.42,
      dateAdded: '2026-09-10',
      lastRead: '2026-09-19T08:12:00Z',
    );
    final secondResumable = FlutterLibraryBook(
      bookId: 2,
      title: 'Second resumable',
      format: FlutterBookFormat.pdf,
      pathKey: '/books/2.pdf',
      managed: true,
      progress: 0.07,
      dateAdded: '2026-09-10',
      lastRead: '2026-09-18T08:12:00Z',
    );
    controller.dispatch(const LibraryStarted());
    await _settle();
    bridge.pages.single.complete(
      FlutterLibraryPage(
        books: [firstResumable, secondResumable],
        hasMore: false,
        continueReading: firstResumable,
      ),
    );
    await _settle();
    expect(controller.model.continueBook?.bookId, 1);

    controller.dispatch(LibraryBookOpened(controller.model.continueBook!));
    await _settle();

    // The open effect is in flight while a reload changes what the section
    // would select.
    controller.dispatch(const LibraryRefreshed());
    await _settle();
    bridge.pages.last.complete(
      FlutterLibraryPage(
        books: [secondResumable],
        hasMore: false,
        continueReading: secondResumable,
      ),
    );
    await _settle();
    expect(controller.model.continueBook?.bookId, 2);

    openGate.complete();
    await _settle();
    await _settle();

    expect(
      opened.map((book) => book.bookId),
      [1],
      reason:
          'the open effect carries the book the card dispatched, so a reload '
          'cannot change which book and durable position open',
    );

    // The drain that follows the reader is the dispatched book's too, and the
    // reader close only reports back once it has finished.
    expect(drained, [1]);
    expect(
      bridge.pages,
      hasLength(2),
      reason: 'no reader-close reload runs while the drain is still in flight',
    );

    drainGate.complete();
    await _settle();
    await _settle();
    expect(
      bridge.pages,
      hasLength(3),
      reason: 'the reader close reports back after the drain and reloads',
    );

    controller.dispose();
    await _settle();
  });
}

/// A stub bridge whose removal stays in flight.
class _HeldRemovalBridge extends _StubLibraryBridge {
  final removal = Completer<FlutterLibraryRemoveOutcome>();

  @override
  Future<FlutterLibraryRemoveOutcome> removeLibraryBook({required int bookId}) {
    removeCalls += 1;
    return removal.future;
  }
}

class _IncomingDocuments extends OpenedDocuments {
  late void Function(List<String>) deliver;

  @override
  Future<void> listen(void Function(List<String>) onOpened) async {
    deliver = onOpened;
  }

  @override
  Future<void> discard(Iterable<String> paths) async {
    for (final path in paths) {
      await File(path).delete();
    }
  }

  @override
  void cancel() {}
}

class _IncomingImportBridge extends _StubLibraryBridge {
  final importedPaths = <String>[];

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) async {
    expect(managed, isTrue);
    importedPaths.addAll(pathKeys);
    return FlutterImportReport(
      imported: BigInt.from(pathKeys.length),
      failed: BigInt.zero,
      cancelled: false,
      items: const [],
    );
  }
}

/// A stub bridge whose import lands every path as a book, counting [imported]
/// of them as new: the rest were already in the library, and the report names
/// the existing book for each.
class _OpenedImportBridge extends _StubLibraryBridge {
  _OpenedImportBridge({required this.imported});

  static const firstBookId = 100;

  final int imported;
  final importedPaths = <String>[];

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) async {
    expect(managed, isTrue);
    importedPaths.addAll(pathKeys);
    return FlutterImportReport(
      imported: BigInt.from(imported),
      failed: BigInt.zero,
      cancelled: false,
      items: [
        for (final (index, path) in pathKeys.indexed)
          FlutterImportItem(
            pathKey: path,
            book: _book(firstBookId + index, 'Opened $index'),
          ),
      ],
    );
  }
}

/// A stub bridge whose import is cancelled after landing two books.
class _CancelledImportBridge extends _StubLibraryBridge {
  int importCalls = 0;

  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) async {
    importCalls += 1;
    return FlutterImportReport(
      imported: BigInt.from(2),
      failed: BigInt.zero,
      cancelled: true,
      items: const [],
    );
  }
}

/// A stub bridge whose import lands two books and fails one.
class _PartialImportBridge extends _StubLibraryBridge {
  @override
  Future<FlutterImportReport> importPaths({
    required List<String> pathKeys,
    required bool managed,
    required BigInt cancellationId,
  }) async => FlutterImportReport(
    imported: BigInt.from(2),
    failed: BigInt.one,
    cancelled: true,
    items: const [
      FlutterImportItem(
        pathKey: '/books/broken.pdf',
        error: 'provider_error:readFailed',
      ),
    ],
  );
}
