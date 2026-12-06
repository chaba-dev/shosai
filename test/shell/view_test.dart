import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/shell/view.dart';
import 'package:shosai_flutter/core/bridge.dart';

import '../support/production_shell_harness.dart';

FlutterLibraryBook _book(int id, String title, {double progress = 0}) =>
    FlutterLibraryBook(
      bookId: id,
      title: title,
      format: FlutterBookFormat.epub,
      pathKey: '/books/$id.epub',
      managed: true,
      progress: progress,
      dateAdded: '2026-10-21',
    );

final _origin = _book(1, 'On the Origin of Species', progress: .04);
final _shannon = _book(2, 'A Mathematical Theory of Communication');
final _neko = _book(3, '吾輩は猫である');

ShellModel _model({bool reading = false, ShellPlace? place}) {
  return ShellModel(
    openBooks: [
      for (final book in [_origin, _shannon, _neko])
        OpenBook(book: book, path: book.pathKey, bookId: book.bookId),
    ],
    currentBookId: 1,
    reading: reading,
    place: place ?? ShellPlace.library,
  );
}

class _Recorder {
  final places = <ShellPlace>[];
  final opened = <int>[];
  final closed = <int>[];
  final covers = <int>[];
  var adds = 0;
  var settings = 0;
  var switcherCloses = 0;

  /// Whether the library admits a cover request, as its four slots do.
  bool Function() admitCover = () => true;

  ShellActions get actions => ShellActions(
    selectPlace: places.add,
    openBook: (entry) => opened.add(entry.id),
    closeBook: (entry) => closed.add(entry.id),
    addBooks: () => adds += 1,
    settings: () => settings += 1,
    loadCover: (id) {
      if (!admitCover()) return false;
      covers.add(id);
      return true;
    },
    closeSwitcher: () => switcherCloses += 1,
  );
}

Future<void> _pumpFrame(
  WidgetTester tester, {
  required Size size,
  required ShellModel model,
  required _Recorder recorder,
  Locale? locale,
  Map<int, Uint8List> covers = const {},
  Widget content = const SizedBox.expand(key: Key('content')),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    productionShell(
      locale: locale,
      home: Scaffold(
        body: ShellFrame(
          layout: ShellLayout.forWidth(size.width),
          model: model,
          covers: covers,
          actions: recorder.actions,
          child: content,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadHarnessFonts);

  for (final dark in [false, true]) {
    testWidgets('stacked covers keep the shelf footprint (dark=$dark)', (
      tester,
    ) async {
      const HarnessView(
        size: Size(820, 500),
        devicePixelRatio: 2,
      ).apply(tester);
      tester.platformDispatcher.platformBrightnessTestValue = dark
          ? Brightness.dark
          : Brightness.light;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      Widget cover(String title, String? author) => ShellGeneratedCover(
        key: ValueKey(title),
        title: title,
        author: author,
        type: ShellCoverType.shelf,
      );
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 130,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: cover('Walden', 'Henry David Thoreau'),
                    ),
                  ),
                  const SizedBox(width: 28),
                  SizedBox(
                    width: 130,
                    child: ShellStackedCover(
                      covers: [
                        cover('Nature writing', null),
                        cover('Meditations', 'Marcus Aurelius'),
                        cover('The Warden', 'Anthony Trollope'),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Rect box(String title) => tester.getRect(find.byKey(ValueKey(title)));
      final front = box('Nature writing');
      expect(front.size, box('Walden').size);
      expect(front.top, box('Walden').top);
      expect(box('Meditations').topLeft - front.topLeft, const Offset(4, 0));
      expect(box('The Warden').topLeft - front.topLeft, const Offset(8, 0));
      await captureHarnessArtifact(
        tester,
        'native-stack-${dark ? 'dark' : 'light'}',
      );
    });
  }

  for (final (width, reading) in [
    (390.0, false),
    (900.0, false),
    (1280.0, false),
    (1280.0, true),
  ]) {
    testWidgets(
      'Settings opens from shell navigation ($width, reading=$reading)',
      (tester) async {
        final recorder = _Recorder();
        await _pumpFrame(
          tester,
          size: Size(width, 900),
          model: _model(reading: reading),
          recorder: recorder,
        );
        final settings = reading
            ? find.byTooltip('Settings')
            : find.text('Settings');
        expect(settings, findsOneWidget);
        await tester.tap(settings);
        await tester.pump();
        expect(recorder.settings, 1);
        expect(
          recorder.places,
          isEmpty,
          reason: 'settings navigation is routed through its dedicated action',
        );
      },
    );
  }

  test('window classes follow the design system breakpoints', () {
    expect(ShellLayout.forWidth(390), ShellLayout.phone);
    expect(ShellLayout.forWidth(599), ShellLayout.phone);
    expect(ShellLayout.forWidth(600), ShellLayout.tablet);
    expect(ShellLayout.forWidth(1199), ShellLayout.tablet);
    expect(ShellLayout.forWidth(1200), ShellLayout.desktop);
    expect(ShellLayout.desktop.sidebarWidth, 240);
    expect(ShellLayout.tablet.sidebarWidth, 220);
    expect(ShellLayout.desktop.railWidth, 64);
    expect(ShellLayout.tablet.railWidth, 56);
  });

  test('the reading status follows the progress, not its rounding', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(shellReadingStatus(l10n, 0), 'Not started');
    // A book under way never reads as not started or as complete.
    expect(shellReadingStatus(l10n, .001), '1%');
    expect(shellReadingStatus(l10n, .004), '1%');
    expect(shellReadingStatus(l10n, .21), '21%');
    expect(shellReadingStatus(l10n, .995), '99%');
    expect(shellReadingStatus(l10n, .999), '99%');
    expect(shellReadingStatus(l10n, 1), 'Finished');
  });

  testWidgets('a book barely started shows its bar in the sidebar', (
    tester,
  ) async {
    final model = update(
      const ShellModel(),
      ShellBookOpened(_book(4, 'Walden', progress: .001)),
    ).copyWith(reading: false);
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: model,
      recorder: _Recorder(),
    );
    expect(find.text('1%'), findsOneWidget);
    expect(find.byType(ShellProgressBar), findsOneWidget);
  });

  testWidgets('the desktop library side has the full sidebar', (tester) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    expect(find.byType(ShellSidebar), findsOneWidget);
    expect(find.byType(ShellRail), findsNothing);
    expect(find.byType(ShellBottomNav), findsNothing);
    expect(tester.getSize(find.byType(ShellSidebar)).width, 240);
    expect(tester.getSize(find.byKey(const Key('content'))).width, 1200);

    expect(find.text('Shōsai'), findsOneWidget);
    for (final label in ['Library', 'Notes', 'Bookmarks', 'Add books']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // The field-shaped button and the place both read Search on desktop.
    expect(find.text('Search'), findsNWidgets(2));
    expect(find.text('READING NOW'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('On the Origin of Species'), findsOneWidget);
    expect(find.text('4%'), findsOneWidget);
    expect(find.text('Not started'), findsNWidgets(2));

    await tester.tap(find.text('Notes'));
    await tester.tap(find.text('A Mathematical Theory of Communication'));
    await tester.tap(find.text('Add books'));
    await tester.tap(find.text('Search').first);
    expect(recorder.places, [ShellPlace.notes, ShellPlace.search]);
    expect(recorder.opened, [2]);
    expect(recorder.adds, 1);
  });

  testWidgets('the current place is marked for assistive technology', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(place: ShellPlace.bookmarks),
      recorder: _Recorder(),
    );
    expect(
      tester.getSemantics(find.text('Bookmarks')),
      isSemantics(isButton: true, isSelected: true),
    );
    expect(
      tester.getSemantics(find.text('Library')),
      isSemantics(isButton: true, isSelected: false),
    );
    handle.dispose();
  });

  testWidgets('labeled shell controls activate through their semantics', (
    tester,
  ) async {
    // The rail's icon places, its covers and the close buttons carry their
    // own labels; a screen reader must still be able to press them.
    final handle = tester.ensureSemantics();
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(reading: true),
      recorder: recorder,
    );
    expect(find.byType(ShellRail), findsOneWidget);
    for (final label in ['Notes', 'A Mathematical Theory of Communication']) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(isButton: true, hasTapAction: true, isFocusable: true),
        reason: label,
      );
    }
    tester.semantics.tap(find.semantics.byLabel('Notes'));
    tester.semantics.tap(
      find.semantics.byLabel('A Mathematical Theory of Communication'),
    );
    expect(recorder.places, [ShellPlace.notes]);
    expect(recorder.opened, [2]);

    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    tester.semantics.tap(
      find.semantics.byLabel('Close On the Origin of Species'),
    );
    expect(recorder.closed, [1]);
    handle.dispose();
  });

  testWidgets('an open book closes from the hover button on desktop', (
    tester,
  ) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    final close = find.byTooltip('Close 吾輩は猫である');
    expect(close, findsOneWidget);
    expect(
      tester
          .widget<Visibility>(
            find.ancestor(of: close, matching: find.byType(Visibility)).first,
          )
          .visible,
      isFalse,
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('吾輩は猫である')));
    await tester.pumpAndSettle();
    await tester.tap(close);
    expect(recorder.closed, [3]);
  });

  testWidgets('a desktop close button shows while the keyboard is on it', (
    tester,
  ) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    final close = find.byTooltip('Close 吾輩は猫である');
    bool visible() => tester
        .widget<Visibility>(
          find.ancestor(of: close, matching: find.byType(Visibility)).first,
        )
        .visible;
    bool onClose() {
      final focused = FocusManager.instance.primaryFocus?.context;
      return focused != null &&
          find
              .descendant(of: close, matching: find.byWidget(focused.widget))
              .evaluate()
              .isNotEmpty;
    }

    expect(visible(), isFalse);
    for (var i = 0; i < 40 && !onClose(); i += 1) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(onClose(), isTrue, reason: 'Tab reaches the close button');
    expect(visible(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(recorder.closed, [3]);
  });

  testWidgets('a control removed right after taking focus does not throw', (
    tester,
  ) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    // Focus a place row, then remove the sidebar before the next frame runs
    // the row's reveal callback.
    final focus = Focus.of(
      tester.element(
        find.descendant(
          of: find.ancestor(
            of: find.text('Notes'),
            matching: find.byType(InkWell),
          ),
          matching: find.byType(Text),
        ),
      ),
    );
    focus.requestFocus();
    await tester.idle();
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tablet sidebar is narrower and has no search button', (
    tester,
  ) async {
    await _pumpFrame(
      tester,
      size: const Size(1180, 820),
      model: _model(),
      recorder: _Recorder(),
    );
    expect(tester.getSize(find.byType(ShellSidebar)).width, 220);
    expect(find.text('Search'), findsOneWidget);
    // Touch layouts always show the close buttons.
    for (final visibility in tester.widgetList<Visibility>(
      find.byType(Visibility),
    )) {
      expect(visibility.visible, isTrue);
    }
  });

  testWidgets('reading collapses the sidebar to the rail', (tester) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(reading: true),
      recorder: recorder,
    );
    expect(find.byType(ShellSidebar), findsNothing);
    expect(tester.getSize(find.byType(ShellRail)).width, 64);
    expect(find.text('Library'), findsNothing);
    for (final label in [
      'Library',
      'Notes',
      'Bookmarks',
      'Search',
      'Add books',
      'On the Origin of Species',
      'A Mathematical Theory of Communication',
      '吾輩は猫である',
    ]) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
    }
    await tester.tap(find.byTooltip('Library'));
    await tester.tap(find.byTooltip('吾輩は猫である'));
    expect(recorder.places, [ShellPlace.library]);
    expect(recorder.opened, [3]);
  });

  for (final (switcher, current) in [
    (false, 1),
    (true, 1),
    (false, 2),
    (true, 2),
  ]) {
    testWidgets(
      'phone books lead after reading, not dragging (switcher: $switcher, current: $current)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var model = _model(reading: switcher)
            .copyWith(switching: switcher, currentBookId: current);
        final opened = <int>[];
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  final actions = ShellActions(
                    selectPlace: (_) {},
                    openBook: (entry) {
                      opened.add(entry.id);
                      setState(
                        () => model = update(
                          model,
                          switcher
                              ? ShellBookActivated(entry.id)
                              : ShellBookOpened(entry.book),
                        ),
                      );
                    },
                    closeBook: (_) {},
                    addBooks: null,
                    loadCover: (_) => false,
                  );
                  return switcher
                      ? ShellTabSwitcher(
                          model: model,
                          covers: const {},
                          actions: actions,
                        )
                      : Align(
                          alignment: Alignment.topLeft,
                          child: ShellReadingNowCards(
                            model: model,
                            covers: const {},
                            actions: actions,
                          ),
                        );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final from = tester.getCenter(find.text(_origin.title));
        final target = tester.getRect(find.text(_shannon.title)).center;
        final drag = await tester.startGesture(from);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        await drag.moveTo(Offset(target.dx.clamp(5, 385), target.dy));
        await tester.pump(const Duration(milliseconds: 300));
        await drag.up();
        await tester.pumpAndSettle();
        expect(model.openBooks.map((entry) => entry.id), [1, 2, 3]);
        expect(opened, isEmpty);
        await tester.ensureVisible(find.text(_shannon.title));
        await tester.pumpAndSettle();
        await tester.tap(find.text(_shannon.title));
        await tester.pumpAndSettle();
        expect(model.openBooks.map((entry) => entry.id), [2, 1, 3]);
        expect(opened, [2]);
        if (switcher) {
          // The real shell dismisses the switcher after activation.
          expect(model.switching, isFalse);
        }
        final first = tester.getTopLeft(find.text(_shannon.title));
        final second = tester.getTopLeft(find.text(_origin.title));
        expect(first.dx, greaterThanOrEqualTo(0));
        expect(find.text(_shannon.title).hitTestable(), findsOneWidget);
        expect(first.dx, lessThan(second.dx));
      },
    );
  }

  testWidgets('the tablet rail is 56 px', (tester) async {
    await _pumpFrame(
      tester,
      size: const Size(1180, 820),
      model: _model(reading: true),
      recorder: _Recorder(),
    );
    expect(tester.getSize(find.byType(ShellRail)).width, 56);
  });

  testWidgets('the sidebar and rail keep clear of the status bar', (
    tester,
  ) async {
    // An iPad in landscape: the clock above, the home indicator below.
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 20);
    for (final reading in [false, true]) {
      await _pumpFrame(
        tester,
        size: const Size(1180, 820),
        model: _model(reading: reading),
        recorder: _Recorder(),
      );
      final mark = find.byType(ShellMark);
      expect(tester.getTopLeft(mark).dy, greaterThanOrEqualTo(24 + 16));
      final add = reading
          ? find.byTooltip('Add books')
          : find.text('Add books');
      expect(tester.getBottomLeft(add).dy, lessThanOrEqualTo(820 - 20));
      // The content beside them keeps its own top and bottom insets.
      final content = MediaQuery.paddingOf(
        tester.element(find.byKey(const Key('content'))),
      );
      expect(content, const EdgeInsets.only(top: 24, bottom: 20));
    }
  });

  testWidgets('the reading rail stays put when the iPad status bar toggles', (
    tester,
  ) async {
    tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 20);
    tester.view.padding = const FakeViewPadding(bottom: 20);
    await _pumpFrame(
      tester,
      size: const Size(1180, 820),
      model: _model(reading: true),
      recorder: _Recorder(),
    );
    final controls = [
      find.byType(ShellMark),
      find.byTooltip('Library'),
      find.byTooltip('Search'),
      find.byTooltip('Add books'),
    ];
    final rects = controls.map(tester.getRect).toList();
    expect(rects.first.top, greaterThanOrEqualTo(32 + 16));
    for (final top in [32.0, 0.0, 32.0, 0.0]) {
      tester.view.padding = FakeViewPadding(top: top, bottom: 20);
      await tester.pumpAndSettle();
      expect(controls.map(tester.getRect).toList(), rects);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the sidebar and rail take a landscape notch, not the content', (
    tester,
  ) async {
    // An iPhone in landscape is a tablet window with the notch at the start.
    tester.view.padding = const FakeViewPadding(left: 59, bottom: 21);
    for (final (reading, width) in [(false, 220.0), (true, 56.0)]) {
      await _pumpFrame(
        tester,
        size: const Size(932, 430),
        model: _model(reading: reading),
        recorder: _Recorder(),
      );
      final side = find.byType(reading ? ShellRail : ShellSidebar);
      expect(tester.getSize(side).width, width + 59);
      expect(tester.getTopLeft(find.byType(ShellMark)).dx, greaterThan(59));
      final content = MediaQuery.paddingOf(
        tester.element(find.byKey(const Key('content'))),
      );
      expect(content, const EdgeInsets.only(bottom: 21));
    }
  });

  testWidgets('a short inset rail scrolls to its books and Add books', (
    tester,
  ) async {
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(800, 360),
      model: _model(reading: true),
      recorder: recorder,
    );
    expect(tester.takeException(), isNull);
    final add = find.byTooltip('Add books');
    await tester.ensureVisible(add);
    await tester.tap(add);
    expect(recorder.adds, 1);
    final book = find.byTooltip('吾輩は猫である');
    await tester.ensureVisible(book);
    await tester.tap(book);
    expect(recorder.opened, [3]);
    expect(tester.takeException(), isNull);
  });

  for (final (height, keyboard, current) in [
    (900.0, false, 1),
    (400.0, false, 1),
    (900.0, true, 1),
    (400.0, true, 1),
    // A legacy session can have its current book farther down the list.
    (900.0, false, 15),
    (400.0, false, 15),
  ]) {
    testWidgets(
      'rail promotion preserves visibility and focus (height $height, keyboard $keyboard, current $current)',
      (tester) async {
        tester.view.physicalSize = Size(1280, height);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var model = ShellModel(
          openBooks: [
            for (var id = 1; id <= 20; id++)
              OpenBook(book: _book(id, 'Volume $id'), path: '/books/$id.epub'),
          ],
          currentBookId: current,
          reading: true,
        );
        await tester.pumpWidget(
          productionShell(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) => ShellFrame(
                  layout: ShellLayout.desktop,
                  model: model,
                  covers: const {},
                  actions: ShellActions(
                    selectPlace: (_) {},
                    openBook: (entry) => setState(
                      () => model = update(model, ShellBookActivated(entry.id)),
                    ),
                    closeBook: (_) {},
                    addBooks: null,
                    loadCover: (_) => false,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final book = find.byTooltip('Volume 15');
        final scroll = find
            .descendant(
              of: find.byType(ShellRail),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.scrollUntilVisible(book, 250, scrollable: scroll);
        await tester.pumpAndSettle();
        String? focused() => FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<Tooltip>()
            ?.message;
        if (keyboard) {
          for (var i = 0; i < 35 && focused() != 'Volume 15'; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();
          }
          expect(focused(), 'Volume 15');
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        } else {
          await tester.tap(book);
        }
        await tester.pumpAndSettle();
        expect(model.currentBookId, 15);
        expect(model.openBooks.first.id, 15);
        expect(book.hitTestable(), findsOneWidget);
        if (keyboard) {
          expect(focused(), 'Volume 15');
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(model.currentBookId, 15);
          expect(model.openBooks.first.id, 15);
          expect(book.hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a phone gets the bottom bar, and nothing while reading', (
    tester,
  ) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: _model(),
      recorder: recorder,
    );
    expect(find.byType(ShellSidebar), findsNothing);
    expect(find.byType(ShellBottomNav), findsOneWidget);
    expect(tester.getSize(find.byType(ShellBottomNav)).height, 64);
    await tester.tap(find.text('Bookmarks'));
    expect(recorder.places, [ShellPlace.bookmarks]);

    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: _model(reading: true),
      recorder: recorder,
    );
    expect(find.byType(ShellBottomNav), findsNothing);
    expect(find.byType(ShellRail), findsNothing);
    expect(tester.getSize(find.byKey(const Key('content'))).width, 390);
  });

  testWidgets('the home indicator takes the bottom bar’s own padding', (
    tester,
  ) async {
    // A Face ID iPhone: the 34 px inset replaces the bar's 10 px bottom
    // padding, so the bar is 24 px taller, not 34, and its labels stay clear.
    tester.view.padding = const FakeViewPadding(bottom: 34);
    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: _model(),
      recorder: _Recorder(),
    );
    expect(tester.getSize(find.byType(ShellBottomNav)).height, 64 + 24);
    expect(
      tester.getBottomLeft(find.text('Bookmarks')).dy,
      lessThanOrEqualTo(844 - 34),
    );
  });

  testWidgets('the phone tab switcher lists the open books over the reader', (
    tester,
  ) async {
    final recorder = _Recorder();
    final reading = _model(reading: true);
    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: update(reading, const ShellSwitcherOpened()),
      recorder: recorder,
    );
    // The reader stays mounted under the switcher.
    expect(find.byKey(const Key('content')), findsOneWidget);
    expect(find.byType(ShellTabSwitcher), findsOneWidget);
    expect(find.text('3 open books'), findsOneWidget);
    final titles = [
      for (final book in [_origin, _shannon, _neko])
        tester.getTopLeft(find.text(book.title)),
    ];
    expect(titles[0].dy, titles[1].dy, reason: 'two cards across');
    expect(titles[2].dy, greaterThan(titles[0].dy));

    await tester.tap(find.text(_shannon.title));
    await tester.tap(find.byTooltip('Close ${_neko.title}'));
    await tester.tap(find.text('Library'));
    await tester.tap(find.text('Done'));
    expect(recorder.opened, [2]);
    expect(recorder.closed, [3]);
    expect(recorder.places, [ShellPlace.library]);
    expect(recorder.switcherCloses, 1);

    // The system back gesture closes it too.
    await tester.binding.handlePopRoute();
    expect(recorder.switcherCloses, 2);
    expectOnlyKnownDefects(
      await findRenderDefects(tester),
      const <KnownRenderDefect>[],
    );

    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: reading,
      recorder: recorder,
    );
    expect(find.byType(ShellTabSwitcher), findsNothing);
  });

  testWidgets(
    'the switcher keeps focus and assistive technology off the reader',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final recorder = _Recorder();
      final reading = _model(reading: true);
      final switching = update(reading, const ShellSwitcherOpened());
      final readerFocus = FocusNode(debugLabel: 'reader');
      addTearDown(readerFocus.dispose);
      final reader = Center(
        child: TextButton(
          focusNode: readerFocus,
          onPressed: () {},
          child: const Text('Reader control'),
        ),
      );
      Future<void> pump(ShellModel model, {Size size = const Size(390, 844)}) =>
          _pumpFrame(
            tester,
            size: size,
            model: model,
            recorder: recorder,
            content: reader,
          );

      await pump(reading);
      readerFocus.requestFocus();
      await tester.pump();
      expect(readerFocus.hasPrimaryFocus, isTrue);

      await pump(switching);
      expect(
        find.text('Reader control'),
        findsOneWidget,
        reason: 'still mounted',
      );
      expect(find.semantics.byLabel('Reader control'), findsNothing);
      expect(readerFocus.hasFocus, isFalse);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<ShellTabSwitcher>(),
        isNotNull,
        reason: 'focus moves into the switcher',
      );
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(readerFocus.hasFocus, isFalse, reason: 'tab $i');
      }

      // Leaving the phone layout hides the switcher but keeps it open: the
      // sidebar's rail shows the open books there, and the reader is reachable.
      await pump(switching, size: const Size(900, 700));
      expect(find.byType(ShellTabSwitcher), findsNothing);
      expect(find.semantics.byLabel('Reader control'), findsOneWidget);
      await pump(switching);
      expect(find.byType(ShellTabSwitcher), findsOneWidget);

      await pump(reading);
      expect(find.semantics.byLabel('Reader control'), findsOneWidget);
      expect(readerFocus.hasPrimaryFocus, isTrue, reason: 'focus comes back');
      semantics.dispose();
    },
  );

  testWidgets('the switcher fits 200% text in English and Japanese', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    final switching = update(
      _model(reading: true),
      const ShellSwitcherOpened(),
    );
    for (final (locale, header) in const [
      (Locale('en'), '3 open books'),
      (Locale('ja'), '読書中の本 3冊'),
    ]) {
      await _pumpFrame(
        tester,
        size: const Size(360, 740),
        model: switching,
        recorder: _Recorder(),
        locale: locale,
      );
      expect(find.text(header), findsOneWidget);
      expectOnlyKnownDefects(
        await findRenderDefects(tester),
        const <KnownRenderDefect>[],
      );
      expect(tester.takeException(), isNull, reason: locale.languageCode);
    }
  });

  testWidgets('the open-book count is a labelled touch target', (tester) async {
    var presses = 0;
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: Center(
            child: ShellOpenBooksButton(count: 3, onPressed: () => presses++),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    expect(
      tester.getSize(find.byType(ShellOpenBooksButton)),
      const Size.square(44),
    );
    await tester.tap(find.byTooltip('3 open books'));
    expect(presses, 1);
  });

  testWidgets('phone Reading now cards open and close books', (tester) async {
    final recorder = _Recorder();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellReadingNowCards(
            model: _model(),
            covers: const {},
            actions: recorder.actions,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Reading now'), findsOneWidget);
    await tester.tap(find.text('On the Origin of Species'));
    await tester.tap(find.byTooltip('Close On the Origin of Species'));
    expect(recorder.opened, [1]);
    expect(recorder.closed, [1]);
  });

  testWidgets('every shell control on touch layouts is a touch target', (
    tester,
  ) async {
    // docs/design-system.md: `touch-target` (44 px) for every control on
    // tablet and phone. The InkWell is each control's pressable bound.
    void expectTargets(Finder surface, String name) {
      final wells = find.descendant(
        of: surface,
        matching: find.byType(InkWell),
      );
      expect(wells, findsWidgets, reason: name);
      for (final well in wells.evaluate()) {
        final size = tester.getSize(find.byWidget(well.widget));
        expect(
          size.width >= 44 && size.height >= 44,
          isTrue,
          reason: '$name control is $size',
        );
      }
    }

    final recorder = _Recorder();
    for (final reading in [false, true]) {
      await _pumpFrame(
        tester,
        size: const Size(1180, 820),
        model: _model(reading: reading),
        recorder: recorder,
      );
      expectTargets(
        find.byType(reading ? ShellRail : ShellSidebar),
        reading ? 'tablet rail' : 'tablet sidebar',
      );
    }
    expect(tester.getSize(find.byType(ShellRail)).width, 56);

    await _pumpFrame(
      tester,
      size: const Size(390, 844),
      model: _model(),
      recorder: recorder,
    );
    expectTargets(find.byType(ShellBottomNav), 'phone bottom bar');
    await tester.pumpWidget(
      productionShell(
        home: Scaffold(
          body: ShellReadingNowCards(
            model: _model(),
            covers: const {},
            actions: recorder.actions,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expectTargets(find.byType(ShellReadingNowCards), 'phone Reading now');
  });

  testWidgets(
    'a short sidebar with open books scrolls instead of overflowing',
    (tester) async {
      // 900 x 400 at 200% text: the wordmark, places, Reading now and Add books
      // need more height than the window has.
      const HarnessView(size: Size(900, 400), textScale: 2).apply(tester);
      final recorder = _Recorder();
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: ShellFrame(
              layout: ShellLayout.forWidth(900),
              model: _model(),
              covers: const {},
              actions: recorder.actions,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expectOnlyKnownDefects(
        await findRenderDefects(tester),
        const <KnownRenderDefect>[],
      );

      // The keyboard reaches the last open book and Add books, and each is
      // scrolled into the window when it takes focus.
      final sidebar = tester.getRect(find.byType(ShellSidebar));
      for (final label in ['吾輩は猫である', 'Add books']) {
        final target = find.text(label);
        bool focused() {
          final context = FocusManager.instance.primaryFocus?.context;
          return context != null &&
              find
                  .ancestor(of: target, matching: find.byWidget(context.widget))
                  .evaluate()
                  .isNotEmpty;
        }

        for (var i = 0; i < 40 && !focused(); i += 1) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
        }
        expect(focused(), isTrue, reason: '$label takes focus');
        // The focus ring is drawn 2 px outside the control; the viewport's
        // clip must leave room for it.
        final viewport = tester.getRect(
          find.descendant(
            of: find.byType(ShellSidebar),
            matching: find.byType(Viewport),
          ),
        );
        final ring = tester
            .getRect(
              find.ancestor(of: target, matching: find.byType(InkWell)).first,
            )
            .inflate(2);
        expect(
          viewport.contains(ring.topLeft) &&
              viewport.contains(ring.bottomRight - const Offset(.01, .01)),
          isTrue,
          reason: '$label focus ring $ring inside the viewport $viewport',
        );
        final rect = tester.getRect(target);
        expect(
          rect.top >= sidebar.top && rect.bottom <= sidebar.bottom,
          isTrue,
          reason: '$label at $rect is inside the sidebar $sidebar',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
      }
      expect(recorder.opened, [3]);
      expect(recorder.adds, 1);
    },
  );

  group('a long Reading now list', () {
    // Twenty open books overflow a 600 px window several times over, so the
    // later rows are past the list's build cache when the sidebar first lays
    // out.
    final books = [
      for (var id = 1; id <= 20; id += 1)
        _book(id, 'Volume ${id.toString().padLeft(2, '0')}'),
    ];

    /// Pumps the desktop sidebar over a model that applies opens, as
    /// the shell controller does, and returns the model's current ids.
    Future<List<int> Function()> pumpLive(
      WidgetTester tester, {
      int current = 1,
    }) async {
      var model = ShellModel(
        openBooks: [
          for (final book in books) OpenBook(book: book, path: book.pathKey),
        ],
        currentBookId: current,
      );
      tester.view.physicalSize = const Size(1440, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final recorder = _Recorder();
      await tester.pumpWidget(
        productionShell(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ShellFrame(
                layout: ShellLayout.desktop,
                model: model,
                covers: const {},
                actions: ShellActions(
                  selectPlace: recorder.places.add,
                  openBook: (entry) => setState(
                    () => model = update(
                      model,
                      ShellBookOpened(entry.book),
                    ).copyWith(reading: false),
                  ),
                  closeBook: (entry) => recorder.closed.add(entry.id),
                  addBooks: () => recorder.adds += 1,
                  loadCover: (_) => true,
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return () => [for (final entry in model.openBooks) entry.id];
    }

    /// The titles of the built rows, top to bottom as drawn.
    List<String> drawnTitles(WidgetTester tester) {
      final titles = find.textContaining(RegExp(r'^Volume \d\d$'));
      final drawn = titles.evaluate().map((element) {
        final text = element.widget as Text;
        return (text.data!, tester.getRect(find.byWidget(text)).top);
      }).toList()..sort((a, b) => a.$2.compareTo(b.$2));
      return [for (final (title, _) in drawn) title];
    }

    testWidgets('reading a sidebar book moves it first', (tester) async {
      final ids = await pumpLive(tester);
      await tester.tap(find.text('Volume 03'));
      await tester.pumpAndSettle();
      expect(ids().take(5), [3, 1, 2, 4, 5]);
      expect(drawnTitles(tester).take(4), [
        'Volume 03',
        'Volume 01',
        'Volume 02',
        'Volume 04',
      ]);
      expect(ids()..sort(), [for (var id = 1; id <= 20; id += 1) id]);
    });

    testWidgets('reopening the current legacy sidebar book reveals it first', (
      tester,
    ) async {
      final ids = await pumpLive(tester, current: 15);
      final book = find.text('Volume 15');
      final scroll = find
          .descendant(
            of: find.byType(ShellSidebar),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(book, 250, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(book);
      await tester.pumpAndSettle();
      expect(ids().take(3), [15, 1, 2]);
      expect(book.hitTestable(), findsOneWidget);
    });

    testWidgets('the keyboard walks every row and close button, both ways', (
      tester,
    ) async {
      await pumpLive(tester);
      expect(
        find.text('Volume 20'),
        findsNothing,
        reason: 'the last row starts outside the build cache',
      );

      /// The focused control: a close button by its tooltip, else the first
      /// text inside it.
      String? focused() {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return null;
        final tooltip = context.findAncestorWidgetOfExactType<Tooltip>();
        if (tooltip != null) return tooltip.message;
        String? text;
        void visit(Element element) {
          if (text != null) return;
          if (element.widget case Text(:final data?)) {
            text = data;
            return;
          }
          element.visitChildren(visit);
        }

        (context as Element).visitChildren(visit);
        return text;
      }

      final expected = [
        for (final book in books) ...[book.title, 'Close ${book.title}'],
        'Add books',
      ];
      Future<List<String>> walk(bool backwards, String until) async {
        final walked = <String>[];
        for (var i = 0; i < 80; i += 1) {
          if (backwards) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          if (backwards) {
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.pumpAndSettle();
          final label = focused();
          if (label != null && expected.contains(label)) {
            walked.add(label);
            // Whatever the keyboard is on is in the window, ring and all.
            final viewport = tester.getRect(
              find.descendant(
                of: find.byType(ShellSidebar),
                matching: find.byType(Viewport),
              ),
            );
            final control = FocusManager.instance.primaryFocus!.context!;
            final ring = tester
                .getRect(find.byElementPredicate((e) => e == control))
                .inflate(2);
            expect(
              viewport.contains(ring.topLeft) &&
                  viewport.contains(ring.bottomRight - const Offset(.01, .01)),
              isTrue,
              reason: '$label focus ring $ring inside the viewport $viewport',
            );
          }
          if (label == until) return walked;
        }
        fail('$until never took focus; walked $walked');
      }

      expect(await walk(false, 'Add books'), expected);
      expect(await walk(true, 'Volume 01'), expected.reversed.skip(1).toList());
    });
  });

  testWidgets('the Japanese sidebar keeps its labels unspaced', (tester) async {
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: _Recorder(),
      locale: const Locale('ja'),
    );
    expect(find.text('読書中'), findsOneWidget);
    expect(find.text('ライブラリ'), findsOneWidget);
    expect(find.text('本を追加'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('place pages say what to do', (tester) async {
    await tester.pumpWidget(
      productionShell(
        home: const Scaffold(
          body: ShellPlacePage(
            layout: ShellLayout.desktop,
            place: ShellPlace.bookmarks,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bookmarks'), findsOneWidget);
    expect(find.text('No bookmarks yet'), findsOneWidget);
  });

  testWidgets('covers are requested once per visible book', (tester) async {
    final recorder = _Recorder();
    await _pumpFrame(
      tester,
      size: const Size(1440, 900),
      model: _model(),
      recorder: recorder,
    );
    await tester.pump();
    expect(recorder.covers..sort(), [1, 2, 3]);
  });

  testWidgets('a cover the library turns away is asked for again', (
    tester,
  ) async {
    // The library admits one cover at a time here; each delivered cover
    // frees the slot and rebuilds the shell with the new cover map.
    final recorder = _Recorder();
    var slots = 1;
    recorder.admitCover = () => slots > 0 && slots-- > 0;
    final delivered = <int, Uint8List>{};
    for (var round = 0; round < 3; round += 1) {
      await _pumpFrame(
        tester,
        size: const Size(1440, 900),
        model: _model(),
        recorder: recorder,
        covers: Map.of(delivered),
      );
      await tester.pump();
      for (final id in recorder.covers) {
        delivered[id] = Uint8List(0);
      }
      slots = 1;
    }
    expect(recorder.covers..sort(), [1, 2, 3]);
  });
}
