/// Reader appearance and layout settings, stored as preferences.
library;

import '../errors.dart';
import '../preferences.dart';
import '../store/store.dart';

enum ReaderTheme { light, sepia, dark }

enum ReaderProgress { page, percent, off }

/// How a page turns: a curl, a horizontal slide, or at once.
enum ReaderPageTurn { flip, slide, none }

enum PdfFit { columns, fitWidth, fitPage }

/// The reader's settings.
///
/// [pdfZoom] is a scale from [minPdfZoom] to [maxPdfZoom], or one of the
/// fitting modes [pdfZoomFitPage] and [pdfZoomFitWidth].
final class ReaderSettings {
  const ReaderSettings({
    this.continuous = false,
    this.theme = ReaderTheme.light,
    this.epubFontSize = 16,
    this.epubLineSpacing = 1.6,
    this.pdfZoom = pdfZoomFitPage,
    this.pdfFit,
    this.twoPages = true,
    this.comicsRightToLeft = false,
    this.pageTurn = ReaderPageTurn.flip,
    this.progress = ReaderProgress.page,
    this.zonesHintDismissed = false,
  });

  static const pdfZoomFitPage = 0.0;
  static const pdfZoomFitWidth = -1.0;
  static const minPdfZoom = 0.25;
  static const maxPdfZoom = 8.0;
  static const minEpubFontSize = 8.0;
  static const maxEpubFontSize = 72.0;
  static const minEpubLineSpacing = 1.0;
  static const maxEpubLineSpacing = 3.0;

  /// Scroll through the book rather than turn pages.
  final bool continuous;
  final ReaderTheme theme;
  final double epubFontSize;
  final double epubLineSpacing;
  final double pdfZoom;

  /// Null until explicitly selected; phone defaults must not override a choice.
  final PdfFit? pdfFit;

  /// Show two pages side by side where there is room for them, rather than
  /// always one.
  final bool twoPages;

  /// Read comics without a manga mark right to left, rather than left to
  /// right. A comic marked as manga reads right to left either way, and a
  /// direction chosen for one comic overrides both.
  final bool comicsRightToLeft;

  /// How pages turn; [ReaderPageTurn.none] changes the page at once.
  final ReaderPageTurn pageTurn;

  final ReaderProgress progress;

  /// Local-device instruction, not a per-book preference.
  final bool zonesHintDismissed;

  /// Whether every value is within its supported range.
  bool get isValid =>
      _within(epubFontSize, minEpubFontSize, maxEpubFontSize) &&
      _within(epubLineSpacing, minEpubLineSpacing, maxEpubLineSpacing) &&
      (pdfZoom == pdfZoomFitPage ||
          pdfZoom == pdfZoomFitWidth ||
          _within(pdfZoom, minPdfZoom, maxPdfZoom));

  @override
  bool operator ==(Object other) =>
      other is ReaderSettings &&
      other.continuous == continuous &&
      other.theme == theme &&
      other.epubFontSize == epubFontSize &&
      other.epubLineSpacing == epubLineSpacing &&
      other.pdfZoom == pdfZoom &&
      other.pdfFit == pdfFit &&
      other.twoPages == twoPages &&
      other.comicsRightToLeft == comicsRightToLeft &&
      other.pageTurn == pageTurn &&
      other.progress == progress &&
      other.zonesHintDismissed == zonesHintDismissed;

  @override
  int get hashCode => Object.hash(
    continuous,
    theme,
    epubFontSize,
    epubLineSpacing,
    pdfZoom,
    pdfFit,
    twoPages,
    comicsRightToLeft,
    pageTurn,
    progress,
    zonesHintDismissed,
  );

  @override
  String toString() =>
      'ReaderSettings(continuous: $continuous, theme: ${theme.name}, '
      'epubFontSize: $epubFontSize, epubLineSpacing: $epubLineSpacing, '
      'pdfZoom: $pdfZoom, twoPages: $twoPages, pageTurn: ${pageTurn.name})';
}

bool _within(double value, double min, double max) =>
    value >= min && value <= max;

const _modeKey = 'reader.mode';
const _themeKey = 'reader.theme';
const _epubFontSizeKey = 'reader.epub_font_size';
const _epubLineSpacingKey = 'reader.epub_line_spacing';
const _pdfZoomKey = 'reader.pdf_zoom';
const _pdfFitKey = 'reader.pdf_fit';
const _pagesKey = 'reader.pages';
const _comicsDirectionKey = 'reader.comics_direction';
// Written before Page turn existed; still read when no Page turn is saved,
// and still written so an earlier build on the same schema agrees.
const _animationsKey = 'reader.animations';
const _pageTurnKey = 'reader.page_turn';
const _progressKey = 'reader.progress';
const _zonesHintKey = 'reader.zones_hint_dismissed';

/// Loads and saves [ReaderSettings].
final class ReaderSettingsStore {
  ReaderSettingsStore(Store store) : _preferences = Preferences(store);

  final Preferences _preferences;

  /// The saved settings. A missing or unreadable value takes its default, so
  /// a damaged preference never blocks the reader.
  Future<ReaderSettings> load() async {
    final stored = await _preferences.getAll();
    const defaults = ReaderSettings();
    double number(String key, double fallback, bool Function(double) valid) {
      final value = double.tryParse(stored[key] ?? '');
      return value != null && valid(value) ? value : fallback;
    }

    final loaded = ReaderSettings(
      continuous: stored[_modeKey] == 'continuous',
      theme:
          ReaderTheme.values.asNameMap()[stored[_themeKey]] ?? defaults.theme,
      epubFontSize: number(
        _epubFontSizeKey,
        defaults.epubFontSize,
        (v) => _within(
          v,
          ReaderSettings.minEpubFontSize,
          ReaderSettings.maxEpubFontSize,
        ),
      ),
      epubLineSpacing: number(
        _epubLineSpacingKey,
        defaults.epubLineSpacing,
        (v) => _within(
          v,
          ReaderSettings.minEpubLineSpacing,
          ReaderSettings.maxEpubLineSpacing,
        ),
      ),
      pdfZoom: number(
        _pdfZoomKey,
        defaults.pdfZoom,
        (v) => ReaderSettings(pdfZoom: v).isValid,
      ),
      pdfFit: PdfFit.values.asNameMap()[stored[_pdfFitKey]],
      twoPages: stored[_pagesKey] != 'one',
      comicsRightToLeft: stored[_comicsDirectionKey] == 'rtl',
      pageTurn:
          ReaderPageTurn.values.asNameMap()[stored[_pageTurnKey]] ??
          (stored[_animationsKey] == 'off'
              ? ReaderPageTurn.none
              : ReaderPageTurn.flip),
      progress:
          ReaderProgress.values.asNameMap()[stored[_progressKey]] ??
          ReaderProgress.page,
      zonesHintDismissed: stored[_zonesHintKey] == 'true',
    );
    return loaded;
  }

  /// Save every setting atomically.
  Future<void> save(ReaderSettings settings) async {
    if (!settings.isValid) {
      throw const CoreException.invalidRequest(
        'Reader settings are outside their supported ranges.',
      );
    }
    return _preferences.setAll({
      _modeKey: settings.continuous ? 'continuous' : 'paginated',
      _themeKey: settings.theme.name,
      _epubFontSizeKey: '${settings.epubFontSize}',
      _epubLineSpacingKey: '${settings.epubLineSpacing}',
      _pdfZoomKey: '${settings.pdfZoom}',
      _pdfFitKey: settings.pdfFit?.name ?? '',
      _pagesKey: settings.twoPages ? 'two' : 'one',
      _comicsDirectionKey: settings.comicsRightToLeft ? 'rtl' : 'ltr',
      _pageTurnKey: settings.pageTurn.name,
      _animationsKey: settings.pageTurn == ReaderPageTurn.none ? 'off' : 'on',
      _progressKey: settings.progress.name,
      _zonesHintKey: '${settings.zonesHintDismissed}',
    });
  }
}
