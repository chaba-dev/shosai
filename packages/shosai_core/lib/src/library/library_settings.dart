/// How the library is shown, stored as preferences.
library;

import '../preferences.dart';
import '../store/store.dart';
import 'book.dart';

const _sortKey = 'library.sort';
const _layoutKey = 'library.layout';
const _showAdultKey = 'catalog.show_adult';
const _hideAdultKey = 'library.hide_adult';

/// How the library shows its books: a shelf of covers, or rows.
enum LibraryLayout { grid, list }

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

  /// Whether free books for adults only appear in Browse and Search (RFD
  /// 25). Off until the reader confirms they are 18 or older.
  Future<bool> loadShowAdult() async =>
      await _preferences.get(_showAdultKey) == 'true';

  Future<void> saveShowAdult(bool show) =>
      _preferences.set(_showAdultKey, '$show');

  /// Whether the reader's own books whose file marks them adult are left
  /// out of the library. Off unless chosen.
  Future<bool> loadHideAdult() async =>
      await _preferences.get(_hideAdultKey) == 'true';

  Future<void> saveHideAdult(bool hide) =>
      _preferences.set(_hideAdultKey, '$hide');
}
