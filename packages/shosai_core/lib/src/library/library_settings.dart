/// How the library is shown, stored as preferences.
library;

import '../preferences.dart';
import '../store/store.dart';
import 'book.dart';

const _sortKey = 'library.sort';
const _layoutKey = 'library.layout';
const _viewKey = 'library.view';
const _groupSeriesKey = 'library.group_series';
const _showAdultKey = 'catalog.show_adult';
const _hideAdultKey = 'library.hide_adult';

/// How the library shows its books: a shelf of covers, or rows.
enum LibraryLayout { grid, list }

/// Which view the Library shows (RFD 24): every book, or the collections.
enum LibraryView { books, collections }

/// Loads and saves the order the library lists books in and its layout.
final class LibrarySettingsStore {
  LibrarySettingsStore(Store store) : _preferences = Preferences(store);

  final Preferences _preferences;

  /// The saved order, or [LibrarySort.recent] when none is saved or the
  /// saved one is unknown.
  Future<LibrarySort> loadSort() async =>
      LibrarySort.values.asNameMap()[await _preferences.get(_sortKey)] ??
      LibrarySort.recent;

  Future<void> saveSort(LibrarySort sort) =>
      _preferences.set(_sortKey, sort.name);

  /// The saved layout, or [LibraryLayout.grid] when none is saved or the
  /// saved one is unknown.
  Future<LibraryLayout> loadLayout() async =>
      LibraryLayout.values.asNameMap()[await _preferences.get(_layoutKey)] ??
      LibraryLayout.grid;

  Future<void> saveLayout(LibraryLayout layout) =>
      _preferences.set(_layoutKey, layout.name);

  /// The saved view, or [LibraryView.books] when none is saved or the saved
  /// one is unknown.
  Future<LibraryView> loadView() async =>
      LibraryView.values.asNameMap()[await _preferences.get(_viewKey)] ??
      LibraryView.books;

  Future<void> saveView(LibraryView view) =>
      _preferences.set(_viewKey, view.name);

  /// Whether All books folds each series into one card (RFD 24, *Group
  /// series*). On unless the reader turned it off.
  Future<bool> loadGroupSeries() async =>
      await _preferences.get(_groupSeriesKey) != 'false';

  Future<void> saveGroupSeries(bool group) =>
      _preferences.set(_groupSeriesKey, '$group');

  /// Whether free books for adults only appear in Browse and Search (RFD
  /// 25). Off until the reader confirms they are 18 or older.
  Future<bool> loadShowAdult() async =>
      await _preferences.get(_showAdultKey) == 'true';

  Future<void> saveShowAdult(bool show) =>
      _preferences.set(_showAdultKey, '$show');

  /// The saved Hide 18+ choice once read or written. Every library page
  /// asks for it, and every bridge of a core shares this store, so it is
  /// kept here rather than read from the database each time.
  bool? _hideAdult;

  /// Counts Hide 18+ writes, so a read that started before one cannot
  /// replace what it saved.
  int _hideAdultWrites = 0;

  /// Whether the reader's own books whose file marks them adult are left
  /// out of the library. Off unless chosen.
  Future<bool> loadHideAdult() async {
    if (_hideAdult case final hide?) return hide;
    final writes = _hideAdultWrites;
    final hide = await _preferences.get(_hideAdultKey) == 'true';
    if (writes == _hideAdultWrites) _hideAdult ??= hide;
    return _hideAdult ?? hide;
  }

  Future<void> saveHideAdult(bool hide) async {
    _hideAdultWrites++;
    _hideAdult = null;
    await _preferences.set(_hideAdultKey, '$hide');
    _hideAdult = hide;
  }
}
