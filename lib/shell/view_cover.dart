part of 'view.dart';

/// How a typographic cover sets its text at one size
/// (`docs/design-system.md`, LibraryBook; `sh-cover` in the components).
final class ShellCoverType {
  const ShellCoverType({
    required this.titleSize,
    required this.titleLineHeight,
    required this.padding,
    this.showAuthor = true,
    this.showTitle = true,
  });

  /// A cover on the shelf.
  static const shelf = ShellCoverType(
    titleSize: 13,
    titleLineHeight: 17,
    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 12),
  );

  /// A cover on a phone's three-column shelf.
  static const phoneShelf = ShellCoverType(
    titleSize: 11,
    titleLineHeight: 14,
    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
  );

  /// The Continue reading hero's 168 px cover.
  static const hero = ShellCoverType(
    titleSize: 17,
    titleLineHeight: 22,
    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 16),
  );

  /// The hero's cover on a tablet.
  static const heroTablet = ShellCoverType(
    titleSize: 14,
    titleLineHeight: 18,
    padding: EdgeInsets.symmetric(horizontal: 11, vertical: 12),
  );

  /// The compact hero's 72 px cover, which drops the author.
  static const heroCompact = ShellCoverType(
    titleSize: 8,
    titleLineHeight: 10,
    padding: EdgeInsets.symmetric(horizontal: 7, vertical: 8),
    showAuthor: false,
  );

  /// A list row's thumbnail: too small to set a title, so it shows only the
  /// ground and its band.
  static const thumbnail = ShellCoverType(
    titleSize: 0,
    titleLineHeight: 0,
    padding: EdgeInsets.zero,
    showAuthor: false,
    showTitle: false,
  );

  final double titleSize;
  final double titleLineHeight;
  final EdgeInsets padding;
  final bool showAuthor;
  final bool showTitle;
}

/// A typographic cover for a book without its own: the title in the editorial
/// face and the author in small capitals on one of five fixed grounds chosen
/// by the title, under a `brand-gold` band, with a faint sheen. A Japanese
/// title is set vertically instead, as a bunko jacket sets it, in the layout
/// of a converted Aozora book's own cover ([VerticalCover]).
///
/// Generated covers never change with the app theme. The text is decoration:
/// the surface that shows the cover carries the book's title and author in
/// its own text or semantics, so the cover is excluded from semantics and
/// does not scale with the text size, which would only push it out of the
/// cover.
class ShellGeneratedCover extends StatelessWidget {
  const ShellGeneratedCover({
    super.key,
    required this.title,
    required this.author,
    required this.type,
    this.groundSeed,
    this.authors,
  });

  static const double radius = 3;
  static const double bandWidth = 3;

  final String title;
  final String? author;
  final ShellCoverType type;

  /// What chooses the ground, when not the whole [title]: a catalog book's
  /// primary title, as its file's own title and cover use it.
  final String? groundSeed;

  /// Every credited author, when the caller knows them, for the vertical
  /// cover, which sets up to two as a converted Aozora book's own cover
  /// does. Otherwise [author] alone.
  final List<String>? authors;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    final author = this.author;
    return ExcludeSemantics(
      child: MediaQuery.withNoTextScaling(
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.coverGround(groundSeed ?? title),
            borderRadius: BorderRadius.circular(radius),
            border: Border(
              top: BorderSide(color: palette.brandGold, width: bandWidth),
            ),
          ),
          position: DecorationPosition.background,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                // CSS's 100deg: from the spine towards the fore-edge.
                begin: const Alignment(-1, -.18),
                end: const Alignment(1, .18),
                colors: ShellPalette.coverSheen,
                stops: const [0, .3, 1],
              ),
            ),
            child:
                type.showTitle &&
                    shosaiInterfaceFontForText(title) ==
                        shosaiJapaneseInterfaceFontFamily
                ? _VerticalCoverText(
                    title: title,
                    authors: type.showAuthor ? authors ?? [?author] : const [],
                    topInset: type.padding.top,
                  )
                : Padding(
                    padding: type.padding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        if (type.showTitle)
                          Flexible(
                            child: Text(
                              title,
                              // A cover sets its text flush left whatever button it
                              // sits in.
                              textAlign: TextAlign.start,
                              overflow: TextOverflow.fade,
                              style: shellEditorialStyle(
                                type.titleSize,
                                type.titleLineHeight,
                              ).copyWith(color: ShellPalette.coverInk),
                            ),
                          ),
                        if (type.showAuthor && author != null)
                          _CoverAuthor(author: author),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// A Japanese title and author set vertically in [VerticalCover]'s layout,
/// scaled from its 600 × 900 box to the cover. Each character stands in its
/// own box under the font's vertical forms, so the ideographic comma, the
/// long vowel mark and brackets take their vertical glyphs; Latin letters,
/// digits and the ellipsis turn with the column, as in the SVG.
class _VerticalCoverText extends StatelessWidget {
  const _VerticalCoverText({
    required this.title,
    required this.authors,
    required this.topInset,
  });

  final String title;
  final List<String> authors;

  /// What the surface keeps clear at the cover's top, such as a shelf card's
  /// actions target. The title starts below it and its columns tighten to
  /// end where they would have.
  final double topInset;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = math.min(
        constraints.maxWidth / VerticalCover.width,
        constraints.maxHeight / VerticalCover.height,
      );
      // A line break in a title reads as a space in one vertical column.
      final cover = VerticalCover(
        title.trim().replaceAll(RegExp(r'\s*[\r\n]+\s*'), '\u3000'),
        authors,
      );
      // Below an inset the title starts lower, and a column that would then
      // pass the lowest point any column reaches (the authors' foot, above
      // the hairline) tightens, glyphs and all, to end there.
      final titleTop = math.max(VerticalCover.titleTop * scale, topInset);
      final longest = cover.titleColumns.fold(
        0,
        (most, column) => math.max(most, column.characters.length),
      );
      final length = longest * VerticalCover.advance(cover.titleSize) * scale;
      final room = VerticalCover.authorBottom * scale - titleTop;
      final squeeze = length <= room ? 1.0 : (room / length).clamp(.5, 1.0);
      Widget column(
        String text,
        double x,
        double size, {
        double? top,
        double? bottom,
        double squeeze = 1,
        required FontWeight weight,
        required double opacity,
      }) {
        final advance = VerticalCover.advance(size) * scale * squeeze;
        final base = shellEditorialStyle(
          size * scale * squeeze,
          size * scale * squeeze,
          weight: weight,
        ).copyWith(color: ShellPalette.coverInk.withValues(alpha: opacity));
        // Upright characters take the face's vertical forms; the rest are
        // set horizontally and turned with the column, as the SVG's tb-rl
        // sets them. Applying both would turn a vertical form twice.
        final upright = base.copyWith(
          fontFeatures: const [FontFeature.enable('vert')],
        );
        return Positioned(
          // A column a little wider than its em, so a glyph's ink, which
          // can pass its advance, is not clipped.
          left: (x - size * .65) * scale,
          top: top,
          bottom: bottom == null
              ? null
              : (VerticalCover.height - bottom) * scale,
          width: size * 1.3 * scale,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final character in text.characters)
                SizedBox(
                  height: advance,
                  child: Center(
                    child: isUprightInVertical(character.runes.first)
                        ? Text(
                            character,
                            maxLines: 1,
                            softWrap: false,
                            style: upright,
                          )
                        : RotatedBox(
                            quarterTurns: 1,
                            child: Text(
                              character,
                              maxLines: 1,
                              softWrap: false,
                              style: base,
                            ),
                          ),
                  ),
                ),
            ],
          ),
        );
      }

      return Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          for (final (i, text) in cover.titleColumns.indexed)
            column(
              text,
              cover.titleX(i),
              cover.titleSize,
              top: titleTop,
              squeeze: squeeze,
              weight: FontWeight.w600,
              opacity: 1,
            ),
          for (final (i, text) in cover.authors.indexed)
            column(
              text,
              cover.authorX(i),
              VerticalCover.authorSize,
              bottom: VerticalCover.authorBottom,
              weight: FontWeight.w400,
              opacity: .88,
            ),
          Positioned(
            left: VerticalCover.ruleLeft * scale,
            top: VerticalCover.ruleTop * scale,
            width: VerticalCover.ruleWidth * scale,
            height: math.max(1, VerticalCover.ruleHeight * scale),
            child: ColoredBox(
              color: ShellPalette.coverInk.withValues(alpha: .35),
            ),
          ),
        ],
      );
    },
  );
}

/// A book's cover at 2:3 under [shadow]: its own image, or a
/// [ShellGeneratedCover] while it has none, is loading or failed to decode.
class ShellBookCoverFace extends StatelessWidget {
  const ShellBookCoverFace({
    super.key,
    required this.book,
    required this.cover,
    required this.type,
    required this.shadow,
    this.semanticLabel,
    this.authors,
  });

  final FlutterLibraryBook book;

  /// Every credited author the book's file states, for the generated cover;
  /// null or empty uses the book's one author.
  final List<String>? authors;
  final Uint8List? cover;
  final ShellCoverType type;
  final List<BoxShadow> shadow;

  /// The image's label when the book's own cover is shown.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final bytes = cover;
    final radius = BorderRadius.circular(ShellGeneratedCover.radius);
    final generated = ShellGeneratedCover(
      title: book.title,
      author: book.author,
      authors: authors?.isEmpty ?? true ? null : authors,
      type: type,
    );
    return AspectRatio(
      aspectRatio: 2 / 3,
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, boxShadow: shadow),
        child: ClipRRect(
          borderRadius: radius,
          child: bytes == null || bytes.isEmpty
              ? generated
              : Semantics(
                  container: true,
                  image: true,
                  label: semanticLabel,
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) => generated,
                  ),
                ),
        ),
      ),
    );
  }
}

/// The decorative covers on a collection or series card (RFD 24).
/// The first cover fills the same 2:3 box as a single cover; up to two more
/// peek into the trailing grid gap without affecting the cell's size.
class ShellStackedCover extends StatelessWidget {
  const ShellStackedCover({super.key, required this.covers})
    : assert(covers.length > 0 && covers.length <= 3);

  final List<Widget> covers;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AspectRatio(
      aspectRatio: 2 / 3,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          for (var i = covers.length - 1; i > 0; i--)
            Transform.translate(
              offset: Offset(
                i *
                    ShosaiTokens.space1 *
                    (Directionality.of(context) == TextDirection.ltr ? 1 : -1),
                0,
              ),
              child: covers[i],
            ),
          covers.first,
        ],
      ),
    ),
  );
}

/// A format badge: `EPUB` or `PDF` in 10 px small capitals on
/// `surface-sunken`.
class ShellFormatBadge extends StatelessWidget {
  const ShellFormatBadge({super.key, required this.format});

  final FlutterBookFormat format;

  @override
  Widget build(BuildContext context) {
    final palette = ShellPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: palette.surfaceSunken,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        format.displayName,
        maxLines: 1,
        style: shellInterfaceStyle(
          10,
          12,
          weight: FontWeight.w600,
        ).copyWith(letterSpacing: .4, color: palette.inkMuted),
      ),
    );
  }
}

/// The NewBadge (RFD 29): the FormatBadge's shape and `ui-badge` type on
/// `accent-soft`, untracked so a word in any language reads as a word. It
/// leads a card's meta line, before the format badge.
class ShellNewBadge extends StatelessWidget {
  const ShellNewBadge({super.key, required this.label});

  /// *New*, or a series card's count of New books (*3 new*).
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = ShadTheme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: colors.accent,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: shosaiInterfaceStyleForText(
          shellInterfaceStyle(10, 12, weight: FontWeight.w600),
          label,
        ).copyWith(color: colors.accentForeground),
      ),
    );
  }
}

/// A generated cover's author in `ui-label`: 11/14 capitals tracked by
/// 0.08em. `ui-label` is for Latin text, so a Japanese author, which has no
/// capitals to set, reads in `ui-caption`: 12/16 at weight 400, untracked.
class _CoverAuthor extends StatelessWidget {
  const _CoverAuthor({required this.author});

  final String author;

  @override
  Widget build(BuildContext context) {
    final japanese =
        shosaiInterfaceFontForText(author) == shosaiJapaneseInterfaceFontFamily;
    final style = japanese
        ? shellInterfaceStyle(12, 16)
        : shellInterfaceStyle(
            11,
            14,
            weight: FontWeight.w600,
          ).copyWith(letterSpacing: .88);
    return Text(
      japanese ? author : author.toUpperCase(),
      textAlign: TextAlign.start,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: shosaiInterfaceStyleForText(
        style.copyWith(color: ShellPalette.coverInk.withValues(alpha: .85)),
        author,
      ),
    );
  }
}
