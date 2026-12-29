# Design system

Shōsai (書斎, "the study") is a reader for EPUB and PDF on desktop, tablet and phone. This document is how it looks and speaks: one reading experience whatever the format or the screen. It serves the first release defined in [RFD 12](https://chaba-rfds.pages.dev/rfd/0012/) and follows [typography.md](typography.md) for fonts.

## Where it lives

| Path | Role |
| --- | --- |
| `docs/design-system.md` | The rules and words (this file). |
| `docs/design-system/tokens.json` | The tokens: colour, type, space, radius, elevation and layout sizes, each with its use. Edit this file only. |
| `docs/design-system/tokens.css` | CSS custom properties generated from `tokens.json` by `scripts/generate-design-system-css.py`. |
| `docs/design-system/components.css` | The reference styling of every component (`sh-*` classes). |
| `docs/design-system/components/*.html` | One preview per component, in both app themes. |
| `docs/design-system/icons/*.svg` | The Lucide glyphs the components use. |
| `docs/design-system/index.html` | The development viewer. |

### Viewing it in development

```sh
make design-system          # serves http://127.0.0.1:8765/docs/design-system/
make design-system-catalog  # render the real Flutter catalog specimens first
make design-system-css      # regenerate tokens.css after editing tokens.json
make check-design-system-css
```

The viewer renders the foundations straight from `tokens.json` and shows every component preview, with a switch between the light and dark app themes. It serves the repository root on localhost so fonts and the app icon load from `assets/`. Set `DESIGN_SYSTEM_PORT` to use another port. `make test-scripts` checks that `tokens.css` matches its source and that every preview the viewer lists exists.

The previews with Japanese text also load Shippori Mincho from Google Fonts, so the copies in the design system artifact, which does not carry the family's 35 MB of binaries, render the same as the repository's.

### Relationship to the application tokens

The Flutter application renders from `assets/theme/tokens.json` (see [assets/theme/README.md](../assets/theme/README.md)), never by reading `docs/design-system/` at runtime. Since 2026-10-21 that file transcribes this system's colors, radii, spacing and sizes under the same names in camelCase: `ink-muted` is `color.light.inkMuted` and `color.dark.inkMuted` there, and `ShosaiTokens.colorLightInkMuted` in Dart; `space-3` is `space.3`, `sidebar-width` is `size.sidebarWidth`. The application themes' roles (`app.*`, `reader.*`) reference those tokens, so the current screens already paint in D1 paper, and `scripts/tests/test_generate_theme_tokens.py` fails when the two files disagree. The type styles and layered shadows are not transcribed yet; the type sizes and layout metrics the current screens use are still the Iced-era values until the Bookshelf composition replaces them.

### Decisions

Recorded 2026-10-14:

- The accent stays the application's slate (`#4d5e86`). The app icon's vermilion marks only the reader's own bookmarks. The website's green (`#275A47`) is a separate decision.
- `ink-muted` darkens to `#625F57`. The repository's `#726F67` fell to 3.9:1 on the darkest chrome; the new value holds 4.5:1 on every chrome ground.
- Phones in portrait show one page; desktop and tablet in landscape show two by default.

Recorded 2026-10-20, the **Bookshelf** look (D1, paper), chosen over colour-only variants of the first draft and then over a study (walnut and brass) and a desk (flat, vermilion) iteration of the same layout:

- A **sidebar** replaces the tab strip on desktop and tablet: the places (Library, Notes, Bookmarks, Search) and the open books as a **Reading now** list, most recently read first. While reading it collapses to a 64 px **rail** of icons and the open books' covers. Phones get a **bottom bar** for the places and keep the tab switcher for open books.
- The library is a **shelf**: a Continue reading hero, then the covers in a grid. The hero carries no recent list; the sidebar does.
- Chrome is warm paper in both themes, and the sidebar, rail, toolbar, status line and panels sit on `chrome` (`#ece5d6`), a shade deeper than the library's `canvas` (`#f6f1e6`); no pure grey anywhere. `ink` is a warm black (`#221d18`) and `ink-muted` `#675d4f`, which holds 4.5:1 on every chrome ground.
- Book titles are set in the editorial serif wherever they name a book, and the screen, section and panel titles with them: the library title at 40 px. Controls, labels and meta lines stay in Inter.
- The accent deepens to `#2b3a5c` on light chrome and lifts to `#a8b8df` in dark; the application's `#4d5e86` remains the brand slate for covers and the website.
- The current sidebar entry, note cards, phone tab cards and the library hero are lifted by `shadow-raised` instead of a border; popovers and peeks carry their hairline in their shadow. The reading stage is a radial gradient from `stage` to `stage-edge`.

Recorded 2026-11-03:

- The library header drops its subtitle, its Refresh button and, beside a sidebar, its Add books; the phone header becomes one row with a search icon and a "+" (about 125 pt more shelf on an iPhone). Rescans happen on returning to the app and on pull-to-refresh.
- Phones and tablets never read device folders. Add books there offers Choose files and the storage accounts; desktop keeps Connect a folder, in place by default.

## Principles

1. **The page is the product.** Chrome is quiet, warm and out of the way. Colour lives on the page (highlights, links) and in one accent; the chrome itself is paper, not plastic.
2. **Format is metadata, not a mode.** EPUB and PDF get the same controls in the same places. A small badge is the only sign of the format.
3. **Layout adapts, behaviour does not.** Panels become sheets, the sidebar becomes a rail and then a bottom bar, and the open books move from the sidebar to a switcher; gestures, words and outcomes stay the same.
4. **The book keeps its voice.** EPUB fonts and writing direction are honoured; PDF pages keep their appearance. Shōsai never restyles a book's words with its own fonts.
5. **Peek before you jump, and always a way back.** Every jump records where it left from.

## Voice and words

Shōsai speaks like a well-made book's front matter: plain, exact and brief.

- **Sentence case** everywhere: *Page note*, *All books*, *Display settings*.
- **Buttons are verbs** that name the outcome: *Go to*, *Back to page 61*, *Add note*, *Delete note*. Never *OK*, *Submit* or *Click here*.
- **Places use the reader's terms**, in one order: section, then page, then percentage. `Chapter IV · page 104`, `21% · pages 104–105 of 502`. EPUB and PDF both say "page".
- **Typography in copy**: curly quotes and apostrophes (’), an en dash for ranges (104–105), a middle dot between facts (·), real ellipses (…). No exclamation marks, no emoji.
- **Quote the book exactly**, including its spelling and punctuation (*favourable*, ‘Beagle’).
- **Empty states say what to do**: *No notes yet. Select text to highlight it, or add a note to this page.*
- **Errors say what happened and what to try**: *This PDF is password-protected. Enter the password to open it.*
- **Counts agree with their number**: *1 note*, *12 notes*.

| Write | Not |
| --- | --- |
| Back to page 61 | Back |
| 12 notes | 12 Note(s) |
| Pages re-render at each zoom, so text stays sharp. | High-DPI rendering enabled! |
| Remove from library | Delete |

Japanese UI copy follows the same rules: plain form, no decorative symbols, and full-width punctuation only inside Japanese text.

## Colour

Three layers, each with its own tokens. Never mix their roles. Every value, with its use, is in `tokens.json` and on the viewer's Colour page.

### Chrome

The app frame in light and dark themes: `canvas` (the library's ground), `chrome` (the sidebar and rail, the reader toolbar and status line, panels and sheets), `surface` (cards, menus, the current sidebar entry), `surface-sunken` (progress tracks, skeletons), `stage` and `stage-edge` (the reading stage, centre and rim), `shelf` (the dark theme's shadow ink and a generated cover's fore-edge shade), `hover`, `line`, `line-strong`, `ink` and `ink-muted`.

- Light chrome is warm paper, and the frame is a shade deeper than the room: `canvas` `#f6f1e6`, `chrome` `#ece5d6`, `surface` `#fdfaf3`. Dark chrome is the same paper by lamplight, a warm near-black rather than grey: `canvas` `#1d1915`, `chrome` `#171412`, `surface` `#2a241e`. Neither theme uses a pure grey.
- Text is `ink` (a warm black), or `ink-muted` for secondary text. Both hold 4.5:1 on every chrome ground in both themes.
- `line` is decorative. A control that must be seen (inputs, secondary buttons) uses `line-strong`, which holds 3:1 on every chrome ground except a raised segment, which is lifted by its shadow instead.
- `control-raised` lifts the chosen segment of a segmented control; in dark it is lighter than `surface` so the choice still reads.
- The reading stage is a radial gradient from `stage` at the centre to `stage-edge` at the rim, so the pages sit in light. It is the only gradient in the system.
- `scrim` dims the page behind slide-over panels and sheets.

### Accent and brand

- `accent` is Shōsai slate, the one interactive colour: primary buttons, selected states (`accent-soft` with `on-accent-soft`), focus rings, progress, the current note. One primary button per surface. On light paper the slate deepens to `#2b3a5c` so it reads as ink rather than paint; in dark it lifts to `#a8b8df`. The application's `#4d5e86` remains the brand slate for generated covers and the website.
- `vermilion` is a seal red. It marks only the reader's own marks: a filled bookmark and bookmark ticks on the progress track. Never a button, never an error.
- `brand-navy` and `brand-cream` are the colours of the app icon and the 書 mark; `brand-mark` picks the one the mark takes on the current theme. `brand-charcoal` and `brand-gold` are for generated covers and marketing. None of them appears in a control.
- `success`, `warning` and `danger` always come with a word or an icon. `warning` is 4.1:1 on `surface` in light, so warning text is set in `ink` beside a `warning` icon.
- `inverse` capsules (back pill, selection toolbar) stay dark in both app themes so they stand off any page theme.

### Pages

Page themes are separate from the app theme: a dark app can show a Paper page.
The reader itself uses dark chrome for Night and light chrome for Paper and
Sepia, for both EPUB and PDF. This supersedes the older light-only reader
chrome mapping; it does not change the library's application theme.

| Theme | Ground | Ink | Links |
| --- | --- | --- | --- |
| Paper | `page-paper` | `page-paper-ink` | `page-paper-link` |
| Sepia | `page-sepia` | `page-sepia-ink` | `page-sepia-link` |
| Night | `page-night` | `page-night-ink` | `page-night-link` |

Paper PDFs keep their original pixels. Columns uses `page-pdf-white` behind
the whole strip, including gaps and internal padding, so white crops blend
into one sheet. Sepia and Night use their filtered page ground instead; PDF
navigation furniture may keep the page theme's tint.

Highlights use the `hl-*` fills (yellow, green, blue, pink, purple) at 40% so ink stays legible on every page theme; the matching solid `swatch-*` tokens draw swatches and note dots. `selection` is the live drag selection, `search-hit` and `search-current` mark matches on the page, and `mark` marks matched words in the chrome's result lists. Highlight colours carry no meaning of their own.

## Typography

Follow [typography.md](typography.md). Three roles, never interchanged:

| Role | Family token | Faces (default set) | Use |
| --- | --- | --- | --- |
| Interface | `--font-ui` | Inter, Noto Sans JP | Every control, label, list, meta line and panel body |
| Editorial | `--font-editorial` | Literata, Shippori Mincho | Book titles wherever they name a book (the sidebar's Reading now list, toolbar, library cards, hero, tab cards), screen, section and panel titles, the wordmark, empty-state headlines, generated covers, and quoted book text in notes, peeks and search |
| Book | `--font-book` | The book's own fonts, else Literata and Shippori Mincho | EPUB content only. PDFs keep their embedded fonts |

The faces come from a **type set**, chosen in the Typeface setting (decided 2026-10-21). The default set is Inter + Literata, with Noto Sans JP + Shippori Mincho behind them for Japanese; the five alternatives are Inter + Source Serif 4, IBM Plex Sans + Newsreader, Source Sans 3 + Crimson Pro, Figtree + Fraunces and Manrope + Spectral, each with its own Japanese pair (`type.sets` in `tokens.json`). A set fills all three roles at once: its sans is the interface, its serif the editorial face and the reader's **Serif** choice, its sans the reader's **Sans** choice. The styles below keep their sizes whatever the set. Only the default set is bundled today; the others ship with the setting.

- Interface styles: `ui-title` 20/26, `ui-heading` 16/22, `ui-body` 14/20, `ui-control` 13/18, `ui-caption` 12/16, `ui-label` 11/14 uppercase, `ui-badge` 10/12. Weights 400, 500 and 600 only.
- Editorial styles: `ed-display` 40/44 (the library and other screen titles; 34/38 on tablet, 30/34 on phone), `ed-screen` 34/40 (the Continue reading hero's title), `ed-section` 22/26 (section heads such as *All books*, and panel titles at 20/24), `ed-wordmark` 22/26, `ed-title` 14/19 (book titles in the sidebar, cards and lists; 17/24 in the reader toolbar), `ed-quote` 15/23 (18/27 in the hero). The serif is reserved for what names or quotes a book and for the titles of screens, sections and panels; a serif on a button, a label or a meta line is wrong.
- Book styles: `book-body` 19/31 and `book-body-ja` 20/38 are the defaults when a book sets none; the text-size control scales them from 70% to 160%. `book-chapter` is the fallback chapter label; `book-folio` sets running heads and folios at 60% of the page ink.
- Never synthesize bold or italic. Set figures in places and counts with `font-variant-numeric: tabular-nums`.
- `ui-label` is for Latin text. Japanese labels use `ui-caption` without letter spacing.

## Space, size and layout

Spacing runs on a 4 px base: `space-1` 4, `space-2` 8, `space-3` 12, `space-4` 16, `space-5` 24, `space-6` 32, `space-7` 48. Card padding is `space-3`; sheet padding and phone gutters `space-4`; the reading stage `space-5`.

| Token | Value | Use |
| --- | --- | --- |
| `control-height` | 32 px | Buttons and fields with a pointer |
| `touch-target` | 44 px | Every control on tablet and phone |
| `sidebar-width` | 240 px | The library sidebar on desktop; 220 px on tablet |
| `rail-width` | 64 px | The rail the sidebar collapses to while reading; 56 px on tablet |
| `bottomnav-height` | 64 px | The phone's bottom bar |
| `toolbar-height` | 56 px | Reader toolbar, on every layout |
| `statusbar-height` | 36 px | Status line under the page |
| `panel-width` | 340 px | Docked notes panel; 360 px as a slide-over on tablet |
| `spread-min-width` | 720 px | Narrowest stage that shows two pages |
| `measure` | 36em | Widest EPUB text column |

Layouts by width: **phone** below 600 px (one page, sheets, bottom bar, tab switcher), **tablet** 600–1199 px (sidebar and rail, slide-over panels, two pages in landscape), **desktop** 1200 px and up (sidebar and rail, docked panels, two pages).

Radii: `radius-xs` 2 (highlights), 3 px for pages and covers, `radius-sm` 6 (buttons), 8 px for sidebar rows and the search field, `radius-md` 10 (cards, popovers, peeks), 12 px for dialogs and phone Reading now cards, 16 px for the library hero, `radius-lg` 16 (sheet tops). Capsules are fully round.

Elevation is five layered shadows per theme, each a tight contact shadow under a soft ambient one: `shadow-raised` for the current sidebar entry, note cards, phone tab cards and the library hero (a card lifted a millimetre off the paper), `shadow-page` for pages on the stage, `shadow-cover` for library covers, `shadow-menu` for capsules, `shadow-modal` for search, popovers, peeks, dialogs and sheets. Cards that carry `shadow-raised` have no border, and popovers and peeks carry their hairline inside `shadow-modal`; borders separate everything else.

## Reading surfaces

The page is set like print, on a stage lit from the centre.

- **Two pages by default** on desktop and tablet in landscape whenever the stage is at least `spread-min-width` wide; **one page** on phones and in portrait. The reader can choose one or two in Display settings, for EPUB and PDF alike.
- **No clipped lines.** Text flows from page to page and breaks at real line starts, so a page holds whole lines only and leftover space at the foot is less than one line. A paragraph that crosses a page continues without an indent, and its last line on the earlier page is justified.
- **Justified text is hyphenated**, so narrow phone pages do not open wide gaps between words. A hyphenated word never splits across a page turn.
- **Chapter openings** drop the running head and sink the title. Other pages carry a running head and a centred folio in `book-folio`.
- **EPUB page numbers** are Shōsai's own pagination at the current size and margins, counted from the start of the book, not each chapter (decided 2026-10-30); the same numbers appear in the status line, notes and search results. Earlier chapters are counted in the background when a book opens mid-way or the size changes; until then the folio is blank and the status line shows only the percentage.
- **The book's direction.** Right-to-left books turn leftward with the first page on the right; vertical Japanese keeps `vertical-rl`. Undeclared books read horizontally. There is no override.
- **PDF stays the PDF.** Pages re-render at the current zoom so text is sharp on any screen; on phones they fit the width. Paper keeps the original raster. Sepia tints it between the page ink and ground; Night inverts luminance between those colours while retaining chroma, rather than making a colour negative. Saturated image colours may clip to the display gamut. These paint-only transforms never change layout or filter selection, search or saved-highlight overlays.
- **Comics keep their own colours.** CBZ and CBR artwork stays unfiltered in Paper, Sepia and Night, including black-and-white pages. Page themes still colour the reader chrome and the area around the artwork, in paged, spread and scrolling views and during page turns.
- **Pages flip by default.** Aa's **Page turn** offers **Flip**, **Slide** and **None** (decided 2026-12-02; it replaces the Page animations switch). Flip keeps the curl (decided 2026-10-31): the page lifts from the edge being turned and curls over to show the next page beneath, its back in `page` with faint mirrored ink and a soft fold shadow; a spread's leaf turns over the spine. Slide pushes the whole page or spread horizontally, following the book's direction without mirroring its contents. A swipe follows the finger and, on release, completes past halfway or with a flick, otherwise returning to the original page. Taps, keys and chevrons play the chosen transition. With **None**, or when the system asks for reduced motion, the page changes at once. Continuous scrolling has no page-turn transition; PDF Columns keeps its vertical screen slide, which None and reduced motion also stop.
- **The quiet page** (decided 2026-10-24, every device since 2026-10-25). Nothing but the page is on screen while reading: no toolbar, no status line or bottom bar, no page-turn arrows. On phone and tablet a tap in the outer quarter of the page, or of the whole spread when two pages show, turns it, as does a horizontal swipe, in the book's direction, so a right-to-left or vertical book turns leftward and its left side is next. The middle half between them brings the chrome. On desktop the page sits beside the rail, keys turn it, and moving the pointer brings the toolbar, status line and margin chevrons, which leave again once it has been still for two seconds, on a page turn or when it leaves the window. The running head and folio carry the place, and a PDF, which has no folio of its own, shows its place in `ink-muted` under the page or spread on every device (tablet and desktop since 2026-11-02). It is not a mode: there is nothing to switch on.

Layout, pagination and durable anchors come from the Dart document engines and application core; Flutter renders the laid-out pages (see [flutter-architecture.md](flutter-architecture.md)).

## Components

Each component has a preview in `docs/design-system/components/` and its reference styling in `components.css`. The consumer of a component supplies its content and handlers; the component never reaches into reader state itself.

### Actions

**Button.** One primary, one secondary and one quiet style, plus states.

| Class | Use |
| --- | --- |
| `sh-btn--primary` | The one action a surface exists for: **Go to** in a reference peek, **Save** in a note editor. At most one per surface. |
| `sh-btn--secondary` | The alternative beside a primary (**Cancel**), and standalone actions that need a visible boundary. Border `line-strong`. |
| `sh-btn` (quiet) | Toolbar and panel actions. Fill appears on hover. |
| `sh-btn--selected` | A toggle that is on (the Notes panel). `accent-soft` with `on-accent-soft` and `aria-pressed="true"`. |
| `sh-btn--icon` | Icon-only and square. Needs an `aria-label` and a tooltip with the same words. |
| `sh-btn--touch` | 44 px target for tablet and phone; icons grow to 20 px. |
| `sh-btn--danger` | Destructive, always a word (**Delete note**), never icon-only. |

`sh-count` inside a toggle shows how many items it holds; hide it at zero. Labels are verbs in sentence case with no trailing ellipsis unless the button opens a dialog that asks for more.

**Link.** Words that go somewhere rather than change something: an author's books, a source's page, its donation page, **All 36** after a shelf heading. `accent` text in the surrounding text role, no fill, border or padding, underlined on hover, with the shared focus ring and a `touch-target` minimum height and width that grow with the label, announced to assistive technology as one labelled link rather than a button (`sh-link`; Flutter `ShellLink`). A trailing `chevron-right` marks a link to a list. Anything that saves, deletes or downloads stays a Button, and a link never sits alone as the only action of a surface.

**SegmentedControl.** Two to four exclusive views of the same content: scope (**This book** / **All books**), pages (**One** / **Two**), search filters (**Everything** / **Text** / **Notes**). Options are short nouns; an icon may lead when it carries the meaning, or stand alone in a square option when it carries it fully, with the noun as the option's tooltip and accessible name (the free-book and library **Grid** / **List** switches). The chosen option is raised on `control-raised` with `shadow-menu`. Each option is a `button` with `aria-pressed` inside a `role="group"` with an `aria-label`. Never put an action in a segmented control.

**FormatBadge.** The format in capitals (`EPUB`, `PDF`) in `ui-badge` on `surface-sunken`, beside a title in the sidebar's Reading now list, library rows, search results and note cards. It never sits next to a control, is never colour-coded, and is left out where one book is in view and the title already identifies it. The NewBadge beside it is not a format badge, and is the one badge with a colour.

### Navigation

**Sidebar** (desktop and tablet). The study's left wall: the places you can go and the books you have open. It replaces the tab strip.

1. The 書 mark and the wordmark, then a field-shaped **Search** button with its shortcut (desktop only).
2. The places **Library**, **Notes**, **Bookmarks** and **Search**, followed by **Settings**, as 34 px rows with 8 px corners. The current place is a `surface` card lifted by `shadow-raised`, its icon in `accent`; the others sit flat on `chrome` in `ink` and take `hover` under the pointer. Notes and Bookmarks open the library-side lists across all books. Settings is a full page for application preferences and library connections (**SettingsPage**), with changes saved as they are made; the sidebar or bottom navigation remains available. Each connection configures a source directory; its EPUB and PDF files, including subfolders, appear automatically on the library shelf. Desktop connects device folders as well as Dropbox and Google Drive; phones and tablets connect only the storage accounts and never read a device folder. Connection details never offer individual book imports. An unopened EPUB or PDF shows its own cover (a PDF's first page), title and author once a background preview has read them through a few byte ranges, without downloading the book; until then, and for a file too heavy to preview that way, unopened files use filename titles and generated covers. Opening a file identifies its content and reads its book metadata. The library's filter row contains only book filters.
3. **Reading now**: every open book, most recently read first, a 34 px cover, the title in `ed-title` at 13/17, the place in `ui-caption` and a 3 px progress bar. Opening or switching to a book moves it to the front, keeping the other books' relative order; reading progress and library refreshes do not reorder it. The current book is lifted like the current place. The close button shows on hover and always on touch; closing the current book selects the one below it, else above, and with none left the library shows. The sidebar, rail, phone cards and tab switcher share this order, which survives relaunch. There is no manual reordering. Previously saved order is retained until books are opened or switched to; historical reading order is not reconstructed.
4. **Add books** at the foot opens the **AddBooks** choices. It is the only Add books beside a shelf: the library header does not repeat it.

While reading the sidebar collapses to the **rail** (`sh-sidebar--rail`, `rail-width`): the mark, the four places and Settings as icon buttons with tooltips, then the open books as 30 px covers under a hairline, the current one outlined in `accent`. The rail never hides; the reader toolbar sits beside it. Width is `sidebar-width`; the sidebar does not resize.

**BottomNav** (phone). The sidebar's four places and Settings as icons over 10 px labels in a `bottomnav-height` bar on `chrome`; the current place is `accent`. Over a home indicator the bar runs to the screen's edge, and the indicator's inset takes the place of the bar's own 10 px bottom padding instead of adding to it. It shows on the library-side screens only; the reader's own bottom bar appears with its chrome, and the library is reached through the toolbar's back chevron. On the phone's library the open books appear as **Reading now** cards above the grid instead of a hero.

**TabSwitcher** (phone). The open books, in the sidebar's order, as a grid of cards behind the tab-count button in the reader toolbar. Each card shows the title (`ed-title`, two lines), a miniature of the open page in the book's face (whole lines only, ending in an ellipsis), the format badge, the place and a progress bar; cards are `surface` lifted by `shadow-raised`, and the current one is outlined in `accent`. The library card comes last. **Done** returns to the current book.

**ReaderToolbar.** Title, current place and every reader action.

| Position | Desktop and tablet | Phone |
| --- | --- | --- |
| Leading | Contents (`list`) | Back to the library (`chevron-left`) |
| Centre | Book title in the editorial serif (17/24), then the current section in `ui-caption` `ink-muted` | Title, then the section |
| Trailing | Display settings (**Aa**), Bookmark (`bookmark`), Notes toggle with count | Search, open-book count |

On phones, Contents, Aa, Bookmark and Notes move to the bottom bar. Search lives in the rail on desktop and tablet, so the toolbar leads with Contents alone. The same controls appear for EPUB and PDF. The bookmark fills with `vermilion` when the page is bookmarked. The toolbar sits on `chrome` and is `toolbar-height` tall on every layout. It is hidden while reading on every layout. On phone and tablet it slides down over the page, with the bottom bar sliding up, after a tap in the middle half of the page; a tap on the page, a page turn, a swipe up on the toolbar or three seconds without a touch hides both, and the timer waits while a panel, menu or popover is open. On desktop it slides down, with the status line and the margin chevrons, when the pointer moves; it stays while the pointer rests on it or a panel, menu or popover is open, and leaves once the pointer has been still for two seconds, on a page turn or when the pointer leaves the window. Keys turn pages without bringing it back. The page never moves or reflows under the chrome. The system status bar shows and hides with it on phones.

**StatusBar.** Section title, progress track, then `percent · pages a–b of n` in tabular figures; one page in view reads `page 104 of 502`. The fill is `accent`; bookmarks are `vermilion` ticks. Clicking or dragging the track jumps, and the jump is recorded for Back. On desktop and tablet it shows and hides with the toolbar. On phones it is the bottom bar of the chrome that appears on tap: the track with its ticks runs along the top edge, over a `touch-target`-tall row of Contents, Aa, the place as `percent` then `page 104 of 502`, Bookmark and Notes with its count. While the chrome is hidden the place is the page's folio.

**ZonesHint.** The first time a book opens on a phone or tablet, a `scrim`-dark overlay in three columns, a quarter, a half and a quarter wide, names the zones in `on-inverse`: **Previous page**, **Controls**, **Next page**, each over a ringed glyph (`chevron-left`, `list`, `chevron-right`), with one line under them (*Tap the sides to turn, the middle for controls. You can also swipe.*). For a right-to-left or vertical book the side labels swap, and the line says the book turns leftward. Any tap dismisses it and it does not return on that device. It is the only instruction the reader ever sees on the page. Desktop has no hint, because moving the pointer reveals the controls; a touch screen on a desktop uses the zones as a tablet does.

**BackPill.** After any jump (a reference, a contents entry, a search result, a note, the progress track) an `inverse` capsule floats bottom centre and names the origin in the reader's terms: **Back to page 61**, **Back to Chapter III**, or the book's title when a hit or note opened another book, never "Back" alone. It stays until you go back, close it, or turn three pages away. Jumps stack; each Back steps one level. Keyboard: Alt+← on Linux and Windows, ⌘[ on macOS.

### Reading

**PageSpread.** The reading surface; see [Reading surfaces](#reading-surfaces). Right-to-left spreads use `sh-spread--rtl`; vertical pages `sh-page--vertical`.

**Highlight.** One selection and highlight model for EPUB and PDF (RFD 16), stored with durable anchors computed in the Dart application core.

- Selecting text raises an `inverse` capsule above the selection (below when there is no room): five colour swatches that save at once, a hairline, then **Note** (saves yellow and opens the editor), **Copy** and **Search**.
- A swatch is a 24 px disc in its `swatch-*` colour, ringed in `on-inverse` so it reads on the dark capsule. It is a button named for its colour (*Yellow highlight*), with a tooltip of the same words. Colours are never written out as text buttons.
- With a pointer each control is `control-height` (32 px); on tablet and phone every swatch and action is a `touch-target` (44 px). The capsule keeps one row: where the labelled actions do not fit (a phone), **Note**, **Copy** and **Search** become icons (`message-square-text`, `copy`, `search`) named and tooltipped with the same words. Only when even that does not fit (large text on a narrow screen) do the actions move to a second row under the swatches.
- On touch the range shows two handles: a 2 px `accent` stem along each end, with a 12 px `accent` knob beyond the start's leading edge and the end's trailing edge (above and below on a horizontal line). Each is a `touch-target` the reader drags to move that end; dragging past the other end reverses the range, and a tap on a handle leaves the selection. The capsule never covers a handle. A pointer selection shows none.
- There is no **Cancel**: Esc, a click outside the selection or, on touch, a tap anywhere on the page dismisses the capsule and the selection (the tap neither turns the page nor follows a link).
- Fills are `hl-*` at 40% with `radius-xs` corners that wrap per line. A highlight with a note gets a dotted underline (`sh-hl--noted`); the one open in the notes panel or just jumped to gets a 2 px `accent` ring (`sh-hl--focus`).
- Tapping a highlight opens the swatches with **Edit note**, **Copy** and **Delete**. Never label colours ("Important").

**ReferencePeek.** In-text footnotes, cross-references and figure links open a peek first. Choices in the Contents panel navigate directly to their target, close the panel and show the BackPill.

- Kicker in `ui-label` (`FOOTNOTE 1 · PAGE 2`), a title for sections and figures, then the first lines of the target in `ed-quote`, clamped to five lines with an ellipsis. Figures show the image.
- **Close** and **Go to**. **Go to** records the current place and shows the BackPill.
- Opens under the reference, flipping above when there is no room; a bottom sheet on phones. External web links skip the peek and ask before opening the browser. Esc or a tap outside closes it.

### Notes and search

**NoteCard.** One note or highlight, in the notes panel and in search.

| Kind | Meta line | Body |
| --- | --- | --- |
| Highlight | Colour dot, section and page | The quote in `ed-quote` (four lines at most), then the note if any |
| Page note | `file` icon, **Page note · page 61** | The note |
| Book note | `book` icon, **Book note** | The note |

In **All books** the meta line leads with the format badge and the book title. Cards are `surface` lifted by `shadow-raised`, with no border; under the pointer they take a `line-strong` ring, and the card for the highlight in view or just opened takes `aria-current="true"`, a 2 px `accent` ring. Selecting a card jumps to its place; editing happens in place with **Save** and **Cancel**. A highlight without a note shows only its quote.

**NotesPanel.** Every note and highlight for this book or all books, grouped by where they sit.

| Device | Form |
| --- | --- |
| Desktop | Docked right at `panel-width`; the spread narrows, and falls back to one page below `spread-min-width` |
| Tablet | Slides over the page from the right with a `scrim` |
| Phone | A bottom sheet at half height, draggable to full |

Head, then scope and count, then the book note and groups per section in reading order (books, most recently read first, in **All books**), then **Page note** and **Book note** in the foot. Highlights are made from the page, not from here.

**SearchPalette.** Find book text and notes while reading. Ctrl+K or ⌘K, `/`, the reader's Search action or a selected passage opens it. Scope is **This book** / **All books** with **Everything** / **Text** / **Notes**. Results are grouped, notes first, then one group per book with its match count (a long title truncates before the count). Each hit has a meta line and a snippet that starts and ends on whole words, with the match marked. Opening a hit jumps there with the match in `search-current` and shows the BackPill. On phones the palette is full screen. Outside the reader, these shortcuts open SearchBrowse instead.

**SearchBrowse.** One Search place, with Browse inside it; never a separate Discover place. The field searches personal book titles/authors, passages and notes alongside the locally installed free-book catalog. The search field ends with a **Filters** button (`sliders-horizontal`) carrying a ShellCount of the applied filters; its accessible name says how many apply. With nothing applied there is no chip row. Applied filters show under the field as one row of removable chips with a selected fill, what Search shows first, then the free-book filters, then genres in the order chosen; the row scrolls sideways with a fade at its end and ends with a **Clear all** Link when two or more apply. The filter panel starts with **Show**: **All**, **Your books**, **Notes**, **Free books**, **Authors**; Language and Source menus follow while free books are shown, using values present in the catalog, then **For** (audiences) and **Genre**, grouped **Fiction**, **Forms** (the form values with poetry, plays and essays) and **Nonfiction**. Audience and genre chips carry a ShellCount of the books they find and are multi-select: a book matches any chosen value of a kind and every kind chosen. Only values with books in the shown scope are listed, so manga audiences appear only when there are such books. A catalog-only filter, including a category opened from Browse, shows free books alone. On phones the panel is a bottom sheet on `chrome` with a grabber, Clear all and a primary **Show {n} results**; on tablet and desktop it docks right at `panel-width` and applies at once. Escape, the close button and, on phones, Back and the scrim close it. Personal matches come before free books; desktop may put notes beside personal book matches. With an empty query, catalog categories provide Browse entry points. Do not show a length filter without length data. Updating and offline messages stay inline and never replace usable results. The first download needs a connection; searches, filters and paging read the installed catalog without network access. The sidebar or phone bottom navigation stays visible.

**CatalogResult.** A free book opens its detail, not a download. In mixed desktop/tablet results it is a horizontal cover shelf by default; an icon-only **Grid** / **List** SegmentedControl (`layout-grid`, `layout-list`) at the end of the section's heading, as beside the library shelf's heading, switches it to the rows, where long titles stay readable, and the choice is remembered on the device. The Free books scope and phone always use compact cover/title/author/source rows and offer no choice. Use the book's own 2:3 thumbnail, with the existing typographic cover while loading or unavailable. Thumbnails may need the network; their failure must not prevent local browsing. Titles use the editorial serif, metadata the interface face. Long titles get two lines and an ellipsis in rows, and three on shelf cards: enough for the volume that often ends a title or its subtitle line, which Gutenberg titles carry on a line of their own. A shelf title longer than three lines that names a volume or part keeps it on the third line (**Volume 03**, or the whole subtitle line **England, vol. 1 of 2** when it fits one line, otherwise **vol. 1 of 2**) and shortens the rest to two; the accessible label still reads the whole title. The shelf's height grows and shrinks with the caption's text size, never the cover's. Results and author lists page explicitly with **Show more**. Do not infer an **In your library** badge from matching titles: it needs a verified acquisition identity.

**CatalogEditionChoice.** Book details place the cover left when the content pane can fit both columns, and stack the metadata below it on phone or in a narrow tablet pane. Above the title, the work's sources in the sidebar's small-caps label style. Below it, each author as a Link to their free books, followed in muted interface text by their life years when known. The selected edition's language and the source's reading-ease score follow a sole author on the same line; with several authors or none they take their own muted line below the authors, so they never read as the last author's. Each appears only when the catalog has it; never a publication year inferred from a release date. The source's summary follows in the editorial serif at regular weight, then subjects as outlined pills (`surface` with a `line-strong` stadium border and `ink` interface text 14/20, the same capsule as recent searches), each Library of Congress heading shortened to its first term (whether its subdivisions are written `A -- B` or `A--B`) and shown once, with the full heading as its accessible label; on phone only the first five show, followed by a **+{count} more** chip in the pill shape with `accent` text that reveals the rest for that book, then an **Edition** label over a single-choice edition dropdown in catalog order; the first is selected initially. The dropdown fills its metadata column rather than imposing a separate maximum width. The closed control shows the selected source, variant, format, language and size only when supplied; sizes use decimal units, MB to one decimal from 0.1 MB and whole KB below it. Book cards and shelves name each author by the catalog's display name, never its inverted heading with life years. The scrollable menu shows the same metadata for each option, with a check beside the selected edition; do not assume a fixed number of variants. The source rights, catalog credit and source/support actions remain below the dropdown and follow the selected edition, never a generic rights claim for the work. **View at source** and **Support {project}** are both Links in one row, `space-5` apart, wrapping only when they do not fit. Use the source's catalog name for the project; show Support only when that source configures a donation `support_url`, otherwise omit it. Missing summaries, dates and sizes are omitted, not invented. After the source actions (on phone, after the acquisition group), **About this book** follows a `line` hairline: an `ed-section` heading, the source's long description in the editorial serif at regular weight with one paragraph per blank-line block, then a two-column list of muted interface labels and `ink` values for **Genre** (each genre a Link to Search filtered by it alone), **Form** and **Audience**, **Series** (each series, with "book {n}" when numbered), **Length** (a locale-formatted word count) and **Released** (the edition's locale-formatted release date followed by the releasing source's catalog name when the catalog records it, "25 May 2014 by Standard Ebooks"; never presented as a publication date). Each part appears only when the catalog has it, and the section is omitted when it has none. Below both columns, **More by {author}** shows up to twelve of the first author's other books as a cover shelf, with a rule running behind the heading and an **All {count}** Link to the author's list; narrow panes put the Link under the heading. The section is omitted when the author has no other book. The dropdown and source actions remain reachable by keyboard and by scrolling at enlarged text sizes. Source actions open the external browser through a controller adapter.

**CatalogAcquisition.** On desktop and tablet, group the destination, Add/Read, progress, cancellation and result messages beneath the cover. On phone, keep this group after the selected edition's rights and source actions. **Save to** offers the connected book sources and **Private library on this device**. Keep the last explicit choice on this device; otherwise default to the first connected source, or private storage when there is none. Phones and tablets never offer local-folder sources. **Add to library** stays on details: show inline progress and **Cancel**, disable edition and destination changes while saving, and offer retry after an error. After success show **Added to your library**, or **Already in your library** for known identical content, with a separate **Read** action. Add never opens the reader. Identical SHA-256 content reuses its existing library identity without another write or filename suffix. A differing or unverified collision gets a non-replacing filename; this does not promise a global search for unknown copies under other filenames. Cancellation before publication leaves no book; once publication commits, finish the library association and report success rather than imply that the committed save was undone.

These patterns reuse the existing canvas/surface/ink/accent roles, `ed-display`, `ed-section`, `ed-title`, interface metadata styles, spacing, touch targets and radii. Their [extension inventory](design-system/catalog.md) and **CatalogSearch** viewer specimen refer to real Flutter renders, not a second HTML implementation.

### Settings

**SettingsPage**, the Settings place. The screen title, then its sections: **Sources**, **Reading**, **PDF & comics**, **Content** and **Storage**, on one scrolling page on every device, each under an `ed-section` heading with a hairline that runs to the edge (decided 2026-12-02; tablets and desktop showed one section per tab before). On desktop, where a 560 px page column still fits beside it, an index of the sections sits on the trailing side of the page and stays in place while it scrolls: a `line` hairline with each section's name in `ui-control`, the section being read in `ink` against a 2 px `accent` bar and the others `ink-muted`. Choosing a name scrolls to that section; Sources carries a `warning` triangle while a source must be reconnected. Narrower windows, tablets and phones have no index, so the bottom bar stays a phone's only navigation. Changes apply and save as they are made.

- **Sources.** The connections as rows in a `surface` card under `shadow-raised`: the provider's icon (a cloud for an account, a folder for a device folder) on `surface-sunken`, the name, "Source folder: …", the status as an icon with words (**Connected**, **Reconnect needed**, **Couldn’t refresh**), never colour alone, and a chevron; on phones the status sits under the folder. Under an **ADD A SOURCE** label, a second card offers Dropbox and Google Drive, and on desktop **A folder on this computer**. Connections do not record which account they use, so no account is shown.
- **Source details.** Choosing a connection opens its details: docked at `panel-width` on `chrome` beside the page on desktop, a bottom sheet over the whole screen, bottom bar included, on phones and tablets. The header shows the name and status. A source that stopped allowing access leads with a notice, "{source} stopped allowing access", and a primary **Reconnect** that signs the account in again, keeping the saved connection and its source folder. A desktop folder is not chosen again in place, because another folder with the same layout could take its place: its notice says to disconnect it and add the folder again. Under the name the header shows the source's kind (Dropbox, Google Drive or Folder), which list rows also lead with, so two accounts of one kind stay apart by the **Name** the reader gives each: a field with an outline **Save**, kept on this device and changing nothing else about the source; its **Source folder** keeps the folder's own name, "My Drive" or "Dropbox app folder" at an account's root. Then **Source folder** with a **Change** link that browses the folders in place, **Book access** with **Check book access**, for an account **Sign-in** with an outline **Reconnect** while the source works, a hairline, and **Disconnect {source}** in `danger` text with what it does. Disconnecting asks first, with Cancel and a destructive **Disconnect**: it removes this device's credentials, never books or notes. If the source is removed but its sign-in cannot be deleted from the device, Sources says so with **Retry**, one line per source, until deleting it succeeds; the library saves that sign-in's reference with the removal, so the notice returns after leaving Settings or restarting, and leaving Settings tries again. **Retry** waits while a folder is being chosen. A new Dropbox or Google Drive connection opens its details on the folder chooser and is saved only by **Use this folder**; closing first releases it, and until then the other sources and **Add a source** wait. Closing details abandons a sign-in still open in the browser at once and releases it if it returns; closing waits only for a change already being saved, and the list shows its result. On desktop the panel takes focus for each source it opens, however it was chosen, and Escape closes it. On phones and tablets the sheet holds focus: Escape, Back and the scrim close it, and the shell's shortcuts wait until it does. The library's reconnect notice opens Settings on the source that must be reconnected; leaving Settings after a change rescans the sources at once, without waiting for a sign-in abandoned in the browser.
- **Reading.** Aa's page and page-turning rows as the settings every book opens with: under **PAGE**, Page theme tiles, the **Page turn** Flip / Slide / None segmented control, Text size and Line spacing steppers; under **TURNING PAGES**, Pages and Progress segmented controls and a switch for Continuous reading.
- **PDF & comics.** The PDF zoom default (Automatic, Columns, Fit page, Fit width, 100%, 150%, 200%, or a saved custom zoom) and **Comics read** as a segmented Left to right / Right to left.
- **Content.** Two switches (RFD 25), both off by default. **Show 18+ free books** first asks "Are you 18 or older?" in an alert dialog with **I’m 18 or older** (primary) and Cancel; only a confirmation turns it on, and turning it off asks nothing. While it is off, free books with the adult audience are left out of Search, its counts and its filters, though a book's page still opens from a link. **Hide 18+ books in my library** leaves the reader's own books whose audience is adult off the shelf, by the reader's correction when there is one, else the catalog's audiences, else the file's. Words say "18+", never what the content is.
- **Storage.** This device's copies of books opened from a source. **Automatic download limit** is a select of 256 MB (default), 512 MB, 1 GB, 2 GB and 4 GB, with the space those copies take now in its hint; kept books and books copied into Shōsai never count toward it, and a smaller limit removes the copies used longest ago at once. **Remove downloads unread for 30 days** is a switch, on by default: when the app starts, a copy whose book has not been read for 30 days is removed, a copy never read counting from when it was fetched, so fetching a book for search does not keep it. Kept books are never removed, and a removed book downloads again when next opened, with its notes and place intact.

Each setting is a row in a card: its label and hint on the leading side and the control on the trailing side, or under the label on phones; switches stay beside their label everywhere, and the whole row toggles them.

**DisplaySettings**, behind **Aa**: the same rows in the same order for both formats.

| Row | EPUB | PDF |
| --- | --- | --- |
| Page theme | Paper, Sepia, Night | Same; Night inverts page luminance |
| Page turn | **Flip** (default), **Slide** horizontally, including spreads, or **None** to change at once; reduced motion always changes at once | Same for whole PDF and comic pages; Columns slides vertically unless None |
| Size | **Text size**, 70%–160% in 10% steps; pages reflow and the place is kept | **Zoom**: Columns, Fit width, Fit page; size steps re-render sharp. Columns uses 50%–100% of fitted column size; 100% is marked maximum and + is disabled |
| Pages | One or Two; Two by default where the stage is wide enough | Same |
| Font | **Book’s own** (default), Serif, Sans | Not shown: PDF pages keep their fonts |
| Typeface | The current type set’s name, opening the TypefacePicker | Same |
| Progress | **Page** (default), **Percent**, **Off**: what the folio shows while the chrome is hidden | Same, for the place under a PDF's page or spread |

Theme tiles preview the page colours and take a 2 px `accent` ring when chosen. Changes apply live. Zoom and the explicit Aa PDF fit choice (Columns, Fit width or Fit page) are kept per paper; choosing a fit in Aa never changes the global Settings default. A paper without an Aa override inherits Settings, including later default changes. Theme, Page turn, text size, line spacing, Pages and Progress are saved as the settings every book opens with, and Typeface is one choice for the whole application. Writing direction is not a setting. On phones the popover is a bottom sheet and Pages is hidden in portrait.

**PDF Columns.** A strip of original PDF crops, not reflowed text: full-width
bands and figures alternate with ordered columns, including declared
right-to-left column order. Each piece is rendered at its fitted size and
display density, never by enlarging a page bitmap. Wider bands shrink to fit;
uncertain layouts and scans stay complete at fit width inside the same strip.
The strip and its folio stay within the device's safe cutout/home insets.
Screens break between painted physical lines, including inside paragraphs;
a heading or a new block's first row carries forward rather than sitting alone
at the bottom. Figures and tables remain indivisible and fit a whole screen.
Screens may contain the end of one column
and the start of the next, or continue across pages. A short muted rule marks
a column change; a light band naming the new page marks a page change.

The quiet outer quarters and swipes move one **screen**, not one PDF page;
the middle half reveals chrome. PageUp/PageDown and edge controls use the same
screen step. The top folio follows Display's Progress choice: **Page** names
every visible original page, “page x of y” or “pages x–z of y”, beside a 12 × 15 pt page
outline shading the top page's visible area; **Percent** shows the existing
book-wide percentage without the outline; **Off** hides both. Its reserved
header space stays fixed so changing Progress never moves the reading crop.
Column rules and page-change bands remain content boundaries in every setting.
Neither fit-width fallback nor Columns uses facing-page layout. Columns
slides over about 200 ms unless Page turn is None, and changes instantly then or when the
platform requests reduced motion; it never curls. Selection, highlights, notes,
search hits and links follow each crop's original-page offset and scale, not a
second text layout. The saved place is the visible original page and x+y point,
including detail panning over a textless figure; switching fits or reopening
keeps it. A double tap on a fitted column opens
Columns there; a double tap in Columns returns to Fit page. On PDFs and comics,
double tap belongs to the middle half of the page wherever the outer quarters
turn pages: a touch tap there turns at once, so quick taps turn as many pages.
Where edge taps do not turn (such as Columns detail), double tap works anywhere. Phones without a
saved fit choice sample the first three pages: two or more columns opens
Columns, otherwise Fit width. Tablets and desktops keep Fit page unless the
reader chooses otherwise. A paper's saved Aa choice wins over the Settings default;
without an override, Settings applies, including its Automatic phone detection.

Column Size never forces horizontal panning. Pinch a figure, table or genuine
no-column fallback page for detail: the controller renders its safe original
region at the new density, without magnifying the strip bitmap. Detail pans in
both axes without advancing the strip; pinch back to fit to resume the same
screen. This transient detail zoom does not change the Columns Size preference.
Detail stops at the existing renderer's pixel/edge limits, including device
density and crop rounding. If an exceptionally tall whole region cannot admit
an enlargement, retain its crisp screen strip rather than blur, shrink or fail.

**TypefacePicker.** The six type sets as a radio list (`role="radiogroup"`), each row showing the set’s name in its sans, its faces in `ui-caption` and a one-line specimen in its serif, so the choice is made by looking rather than by name. The current set carries a check in `accent`. Choosing applies at once to the interface, the editorial text and the reader’s Serif and Sans fonts; a book’s own fonts are untouched. Rows never preview with system fallbacks: a set that is not bundled is not listed.

### Library

**ContinueReading.** The library opens on the book you were in: a `surface` hero with 16 px corners, lifted by `shadow-raised` and a soft ambient shadow, the one lifted card on the library canvas.

- Cover at 168 px under a deep cover shadow, the kicker *Continue reading* in `ui-label`, the title in `ed-screen`, author and format badge, then the book's latest highlight or note quoted in the editorial face at 18/27 (hidden when there is none, never a placeholder), the place in the reader's terms over a 4 px progress bar at most 480 px wide, and **Continue** (primary) beside **Notes** with its count.
- It shows the book last opened for reading, not the last added, and carries no recent list: the other open books are in the sidebar's Reading now. The compact form (`sh-hero--compact`) for narrow tablets drops the quote and puts the cover at 72 px; phones replace the hero with Reading now cards.
- The library screen is titled *Library* in `ed-display` with the book and open counts beside it and the title/author filter at the right, capped at 380 px; the shelf below sits under an **All books** section head (`ed-section`) that runs a `line` rule to the right edge, with the sort control at its end. The header carries no subtitle, no Refresh and, beside a sidebar, no Add books.
- **Phone header.** One row on `surface`: *Library* at 26/32 in the editorial serif with the book count beside it, then two `touch-target` icon buttons, `search` (ghost) and `plus` (primary, **Add books**). The search icon turns the row into the filter field with **Cancel**, which clears the filter and brings the title back; the row opens in that state while a filter is applied.
- **Rescanning.** The library rescans its connections when the app returns to the foreground (at most once a minute) and, on touch, when the shelf is pulled down; Ctrl+R or ⌘R rescans from a keyboard. There is no Refresh button.

**AddBooks.** **Choose files** comes first everywhere and copies the chosen EPUB and PDF files into Shōsai. Phones and tablets follow it with **Connect Dropbox** and **Connect Google Drive**, which open the connection on that account; they never offer a folder. Desktop follows it with **Connect a folder**, which connects the folder in place like Settings does, and a **Copy into Shōsai instead** switch, off by default, that copies the folder's books in rather than connecting it. Each choice is a `surface` card with its icon, title and one-line hint. On a phone the choices rise in a bottom sheet on `chrome` with a grabber; elsewhere they are a dialog.

**LibraryBook.** Cover, title, format, place and progress, on the shelf.

- The book's own cover at 2:3, or a typographic cover: title in `ed-quote` weight 600 and author in `ui-label` on one of five fixed grounds chosen by a hash of the title (`brand-navy`, `brand-charcoal`, and the light-theme `vermilion`, `accent` and `success`), with a `brand-gold` band at the top. Generated covers never change with the app theme, carry a faint sheen (`sh-cover::after`) and stand off the paper under `shadow-cover`. A Japanese title is set vertically instead, as a bunko jacket sets it, in the layout of a converted Aozora book's own SVG cover (`VerticalCover`): the title in `ed-quote` weight 600 from the top right, in more columns at a smaller size when it is long, and the author in the editorial face at weight 400 from the bottom left above a hairline. Each character takes the face's vertical forms, so the ideographic comma, the long vowel mark and brackets stand as vertical text sets them, and Latin letters and digits turn with the column. A list thumbnail, which sets no title, keeps the plain ground.
- Title in `ed-title`, two lines at most; the meta line is the format badge then `21%`, `Not started` or `Finished`; a 3 px progress bar hides when not started or finished.
- **Series line** (RFD 24). Outside its series page, a book in a series names it under the title: the series it folds into, as a Link in `ui-caption` (*Mountain Trails · Book 2*, *Volume 3* or *Chapter 21* in a manga series), or the series name alone when the position is unknown, not a number, or conflicting. It takes two lines at most, breaks before the position and never inside it, and keeps the Link's `touch-target` height, the text at its top. Tapping it opens that series page. While the shelf is choosing books it is the same words in `ink-muted`, not a link. Series cards and books on a series page have none. A shelf where any card has one keeps the run on every card, so rows stay level, as the *Open* tag does; in the list the line sits between the title and the author.
- Click opens the book, or switches to it if it is already open. The context menu holds **Open**, **Book note**, **Show file** and **Remove from library**.
- The shelf (`sh-shelf`) fills with columns of at least 118 px at a 28 px gap (seven across at 1440 px, six on a tablet) and three columns on phones.
- **Grid / List.** An icon-only **Grid** / **List** SegmentedControl (`layout-grid`, `layout-list`) follows the sort control at the end of the section head, on every device. Where the head is too narrow for both, as on a phone, they take their own line under it, the sort at its start and Grid / List at its end; when even that line is too narrow, Grid / List takes the next line, at the end. The choice is saved on the device with the sort. On All books, **Group series** (RFD 24) follows Grid / List: an icon-only toggle (`layers-2`) that folds each series into one card, on by default, with the `accent-soft` fill of `sh-btn--selected` while on, its name as tooltip and accessible name, and announced as toggled; it wraps with Grid / List, and series pages, collections and *Add from library* do not show it. The list is one column of rows, each separated by a `line` hairline and taking `hover` under the pointer, with the whole title (two lines at most) in `ed-title` 14/19 over the author in `ui-caption` `ink-muted`, *Open* after it in `accent`, and the same status, lock and actions as the card. Where the content is at least 900 px wide it is a ledger: a 28 px cover, the title, then **Format**, **Progress** (a 72 px bar, the same in every row, then the percentage; a status too long to follow it, such as a scaled *Unavailable*, takes the column above the bar), **Last read** and **Added** (short dates, with the year only for another year) under kicker column labels (`ui-label` uppercase, Japanese in `ui-caption` untracked), and `•••` at the end. The column labels are not announced, so each date is announced with its column's name, and a missing date's dash is silent. Narrower (tablets and phones) a row stacks: a 40 px cover beside the title, the author, the format and status, and the progress bar while the book is under way. List covers show only their ground and band, never a title.
- **Select mode** (grouping books into a series, RFD 24). **Select** ends the section head's rule, or sits before the open series' or collection's header actions, and a long press on any book starts it with that book chosen. The head becomes **Cancel**, the count (*3 selected*) and **Select all**, which chooses every book the shelf lists, loaded or not. A tap then chooses or unchooses a book: a 24 px disc at the cover's lower right, `accent` with a check when chosen, outlined in `ink-muted` otherwise (at the row's end in the list); a screen reader hears the book as selected, not the disc. Series cards cannot be chosen and fade under `canvas`. An `inverse` capsule with `shadow-menu` floats bottom centre over the shelf, which leaves room under its last row: the count, **Select through…**, the action, and a close button. **Select through…** makes the next tap choose every book from the last chosen one to it, in shelf order, and the head asks for that book until then. The action is **Add to series** on All books and **Remove** in an open series or collection, whose header already names it. In a collection, **Remove** takes the chosen books out of it in one change, checked against the page they were chosen on; they stay in the library and in other collections. Books are chosen on one page of a collection: if it changed since, nothing is removed, or the page reads again, the selection empties with *The collection changed. Look again.* and the reader chooses on the page shown now. A collection offers **Select** only while it shows books, and a selection whose shelf a filter empties keeps its head, with **Cancel**. **Collection** (`LibraryBig`, unfilled) sits before it and adds the chosen books, in shelf order, to a collection the reader picks; on a phone, where the capsule has no room for a third action, it is an icon button at the end of the head instead, named *Add to collection…*. Removing a series' last book returns to All books. Every capsule control is a `touch-target`.
- **Series picker.** **Add to series** and **Merge into…** open one picker: a bottom sheet on `chrome` with a grabber on phones, a dialog elsewhere. Its title names what happens (*Add 3 books to a series*, *Merge {series} into…*) over a one-line `ink-muted` reassurance, then a search field, **New series…** (adding only; it asks for a name), and the series by name in `ed-title` with *Series · 12 books* under each, adding the first book's author when two series share a name and *Volume {run}* when the series names a run. It lists one-book series too, which have no card. The list is bounded and searched by name, never loaded whole; a failed search says so in place of the list, never as *No series match*. On phones the open series' name opens the shelf's scroll view, under the header's actions, which wrap when they do not fit; a long name wraps between words where each word fits on a line, breaks a word only when it is wider than the line, and scrolls with the shelf instead of taking its height. An open series' header is the shelf's: **All books** (ghost, the way back; **Collections** when it was opened from there), the series name in `ed-section`, then **Select** (ghost), **Ungroup** (outline) on a series only the reader's own decision forms (grouped from a suggestion or made with **New series…**) while nothing has been merged into it, no split made it and its runs are not treated as one, and `•••` (named *Series actions*) holding **Rename series…**; **Use original name** while a rename is in effect (it clears only that name; the name a series was created with is not a rename); **Merge into…**; **Undo split** while a standing split made the series or put books in it, including a series those books were merged into since; and **Use source metadata** while the series holds runs read as one, by *Treat as one series* or because runs were merged into it by hand, whatever its name is now; it resets how `Volume` is read and leaves a merge by hand in place. **Rename series…** opens a dialog with the name field. Each book's **Read as…** dialog, the same `ShadDialog` (at most 560 px wide) on phones, tablets and desktop, lists the book's files that the format filter shows and then, as ghost buttons in this order, **Group with…** (*Review possible matches (2)* when the book has some), **Add to series…**, **Edit series…**, **Edit genres…**, **Remove from series** inside a series or, outside it, **Open {series}** for the series the book folds into when one is shown, which is how a series with one book, and so no card, is reached, then **Add to collection…** and, inside a collection, **Remove from collection**. Nothing is written into the book's files.
- **Series folding** (RFD 24). With **Group series** on, All books folds each series into one StackedCover card. Each book counts toward one series only: the one with the most members, then the first by name, then by its stable ID. A series gets a card only when two or more books count toward it, and a book counted toward no card stays on its own. The card sorts by the series name under Title, under Recent by its most recent assigned book (last read, or added if unread), and by the author of its first book in series order under Author; its front cover is the last-read of its books, or the first in series order, and its *n of m read* counts only the books assigned to it. A title search or a format filter unfolds every series, and a series whose name matches the search brings its books with it. When every book the unfiltered, grouped All books would otherwise show folds into a series that **Hide 18+** hides, the shelf keeps its head, **Group series** included, over *No books to show* and *Each book here is in a series with a hidden 18+ book. Turn off Group series to see them.*
- **Series page** (RFD 24). A series' shelf is in series order. Each card's title line leads with its position (*Book 2 · title*; *Volume 3*, *Chapter 21*, or both values of a conflict); in the list the position takes the author's place under the title. A manga series with more than one unit splits it into **Volumes**, **Chapters**, **Books** and **Other**, only those it has, each under an `ed-section` heading with a `line` rule; a series of one unit, and every other series, keeps one shelf without a heading. Under a shelf's heading, or at the top of an unheaded shelf, one `ink-muted` line names its gaps (*Missing books: 3, 5*, *Missing chapters: 3–4, 6–8*; after eight ranges, *and 2 more*); a series with volumes names no gap among its chapters, and a search or format filter hides the gaps. A series whose books use different numbering reads *These books use different numbering systems. Numbered books are shown by title.* above the shelf. A filter that leaves the series empty keeps its name above *No matching books*.
- **Edit series** (RFD 24). **Edit series…** opens the series picker's surface (a bottom sheet on phones, a dialog of at most 520 px elsewhere) titled *Edit series* over the book's title in `ink-muted`, two lines at most. It shows a card for each series the book is in, and for each series a source names that the book is not in (one it was removed from or left by a rejection, or a creator-less name that forms no series yet), so the reader sees every claim and can reject or restore it: `surface` with a `line` border and `radius-md`, the series name in `ed-title` at 17/24 as a heading, with the book's position at the end of the line (*Book 6 or 7* when the sources disagree). Under a conflict, a `triangle-alert` in `warning` leads *These sources give different positions. Reject one to settle it.*; on a card whose position a split holds, *A split keeps this position until the split is cleared.* in `ink-muted` takes its place. Then, each after a `line` rule, a row for each source that names the series (*EPUB 3 metadata*, *calibre metadata*, *ComicInfo*, *Catalog acquisition*) with its own value in `ink-muted` and **Reject** (ghost, `accent`) at the end; a rejected source's name is struck through in `ink-muted`, *Rejected* follows its value (*Book 7 · Rejected*), and it offers **Restore**. A source a split holds can be rejected too; the card keeps the split's position until the split is cleared. **Remove from series** (ghost, `destructive`) ends a card the book is a member of. A card for a series the book is not in reads *This book isn't in this series.* in `ink-muted` under its heading and has no **Remove from series**. With no card at all it reads *This book isn't in a series.* The foot holds **Add to another series…** (ghost, `accent`, with `plus`; **Add to series…** while the book is a member of none) at the start and **Done** (filled) at the end. **Reject**, **Restore** and **Remove from series** are written at once and the dialog shows the result in place, an error above the cards; **Add to another series…** closes it and opens the series picker.
- **Split** (RFD 24). In an open series, select mode adds **Split off…** (`scissors`) to the capsule after **Collection**; on a phone, where the capsule has no room for it, it is an icon button in the head, named *Split off…*. It is enabled while nothing is being written and at least one book, but fewer than the series holds, is chosen. It opens the series picker's surface titled *Split into two series* over *Your files are not changed. You can undo the split later.* in `ink-muted`, then two name fields, each under a `ui-control` weight 600 label: *The 3 books you selected*, empty and focused, and *The other 5 books*, holding the series' name. **Cancel** (outline) and **Split** (filled) end it; **Split** stays disabled until both names, trimmed, are set and within 256 UTF-16 code units. The chosen books form one series and the rest the other, and the shelf returns to the view the series was opened over. **Undo split** in either series' `•••` clears the split's assignments and works memberships and positions out again from the sources as they read now and the corrections that remain.
- **Edit genres** (RFD 25). A book's **Read as…** dialog offers **Edit genres…** under **Edit series…**; a file known only by its listing is read through its connection first, as for a collection. It opens the series picker's sheet or dialog: *Edit genres* over the book's title in `ink-muted`, then **Genre**, **Audience** and **Form**, each a heading with the source of its values at the end of the line in `ui-caption` `ink-muted` (*From the catalog*, *From the file*, *Set by you*, *Varies by file* when the book's files disagree, or *Not set*) over every taxonomy value of that kind as a FilterChip, the chips the filter panel uses, the chosen ones filled. Genre says *The first genre you choose is the primary one.* and marks it with a `star`, which screen readers hear as *Primary*; the catalog's genres star only the one the catalog names primary, and the file's none; a value only a newer catalog knows shows as a chip too, so it stays removable; Form takes one value, and choosing another replaces it. A row the reader changed reads *Set by you*, and a row any file has a correction for ends with **Use source metadata** (ghost, `accent`), which returns it to the catalog's or the file's values. Only the rows the reader changed are saved. **Cancel** and **Save** stay in view while the values scroll. A correction stands over the catalog and the file for that kind only, applies to every file of the book, and is never written into a file.

**Collections** (RFD 24). An **All books** / **Collections** SegmentedControl sits under the Library header, left-aligned, and spans the content width on a phone; the choice is remembered on the device, and a series or collection page hides it behind its own way back. Collections lists one StackedCover card per collection by name under a **Collections** section head whose rule runs to **By name**, two across on a phone and in the shelf's columns elsewhere, ending with a dashed `line` **+ New collection** tile. With none, the view reads *No collections yet* with a primary **New collection**; a filter that matches none reads *No collections match*. A collection's page is the shelf under **Collections** (ghost, the way back), its name in `ed-section`, **+ Add from library** (outline; on a phone an icon-only ghost `plus` named *Add from library*), **Select** (ghost) and `•••` with **Rename…** and **Delete collection…**. **Add from library** chooses books on the shelf: every book shows, series unfolded, in select mode under the filter row, without the view switch. The head names the destination (*Add to Holiday reading*, `ui-label` weight 600) over the count in `ui-caption` `ink-muted`, between **Cancel** and **Select all**. A book the collection holds fades under `canvas`, its disc filled `ink-muted` with a check and its status *In this collection*; it cannot be chosen, and Select all and **Select through…** pass over it. The capsule's one action is **+ Add 2 books** (filled), which adds the chosen books without a picker and returns to the collection; **Cancel** or the close button returns without a change. Its section head is quiet: the book count in `ui-caption` `ink-muted`, the `line` rule, then the **Recent** / **Title** / **Author** sort control and an icon-only direction SegmentedControl (`arrow-up-narrow-wide`, `arrow-down-wide-narrow`) named **A to Z** / **Z to A**, or **Oldest first** / **Newest first** for Recent, wrapping under the head as the shelf's sort and Grid / List do. A collection starts by Title, A to Z; choosing a sort starts it in its own direction (Recent newest first, the others A to Z), and the collection keeps the last sort and direction chosen for it, on the device, which its card's covers follow too; an empty one reads *No books yet* and offers no import. Naming is one dialog with the name field; a name in use keeps the dialog open with the reason under the field in `destructive`. Deleting asks first and says the books stay. Each book's `•••` adds **Add to collection…**, and a series card gains a `•••` with **Add to collection…**, which adds every book on its series page in that page's order; which opens the series picker's sheet or dialog: *Add to collection* over a one-line `ink-muted` reassurance, a **COLLECTIONS** label, the collections by name in `ed-title` with their counts, each one the book is already in checked in `accent`, read as checked and not offered, and under a `line` rule **New collection…**, which asks for a name. Inside a collection the same menu adds **Remove from collection**, which leaves the book in the library. A book not yet known by its content is read first, and one that cannot be read says so instead of joining.

**StackedCover** (RFD 24; [specimen](design-system/components/StackedCover.html)). Collection and series cards keep the front cover at precisely the size and position of a single book's 2:3 cover. Up to two rear covers show only at the trailing edge, stepped 4 px each so the stack stays inside the grid gap. The title uses `ed-title`, the count uses `ui-caption`, and an empty collection replaces its stack with a dashed `line-strong` frame and **No books yet**. The open action announces the full name and count; decorative covers are silent. A collection’s card has no series badge. No new foundation tokens.

**NewBadge** (RFD 29; proposed; [specimen](design-system/components/NewBadge.html)). A book that arrived in a connected source after this device's first complete scan of it, and that has not been opened or marked seen, carries a *New* badge: the FormatBadge's shape and `ui-badge` type, on `accent-soft` with `on-accent-soft` text, untracked so words in any language read as words. It is a deliberate exception to the rule that badges are never colour-coded: it marks something to look at, not a kind of file. It leads a card's meta line, before the format badge, and leads the format in a list row; on a series card it counts the cards the series folds that are New and that match the filters in use (*3 new*), in place of the series badge. New never lapses by itself, and the badge goes only when the book is opened or the reader chooses *Mark all as seen*.

- **The New chip.** While anything in the library is New, the format filter row starts with **New**, carrying a ShellCount of the library's distinct New cards, counted before series fold and before any format or text filter, then a `line` divider 18 px tall, then the formats. It is an on/off toggle (announced as toggled) that combines with the selected format, with the `accent-soft` fill of `sh-btn--selected` while on, and the selected ShellCount on `surface`. With nothing New there is no chip and no divider. On a phone the row stays on one line and scrolls sideways at `touch-target` height, with a fade at its end. On a phone card the status wraps under the badges as a unit when the meta line is too narrow for both.
- **The line above the shelf.** With New on, one `ui-caption` `ink-muted` line above the shelf gives the library's count, the connections and the added times grouped (*62 new · From Dropbox today, at 14:10 and 16:25*), latest connection first. Dropbox and Google Drive are named by their kind, and by the names the reader gave them when two of one kind are connected; a folder by its name. A connection's times on one day are listed when there are three or fewer and given as a range otherwise (*today, between 9:02 and 16:25*); times over several days give the first and last day (*between Dec 18 and today*). With a format or text filter also on it leads with the matching count and names both scopes (*1 matching · 62 new in the library · …*). **Mark all as seen** (ghost, `accent`) ends it and clears every New book on this device, including books a filter hides. When nothing is New any more the chip goes, the filter turns off and All books returns.
- No new foundation tokens: the badge and chip use `accent-soft`, `on-accent-soft` (11:1 in light, 9:1 in dark), ShellCount and the existing filter entries.

### Catalogs

**Catalogs** (RFD 30; proposed; [specimen](design-system/components/Catalogs.html)). The *Catalogs* place is a screen title (`ed-display`) with **Manage** (ghost) and **Add a catalog** (outline, `plus`; on a phone an icon-only `plus` named *Add a catalog*). On a phone the header also leads with an icon-only `search` named *Search*, in every state, because Search leaves the bottom bar when *Catalogs* takes its slot; desktop and tablet keep the sidebar's search field. Then one shelf for each catalog the reader added, in the reader's order, `space-6` apart (`space-5` on a phone).

- **A shelf's heading** is the catalog's name in `ed-section` (20/24 on a phone), over one `ui-caption` `ink-muted` state line: *Yours* and the host for a catalog added by address, the number of books and *Updated today* for an indexed catalog, or *Live* and the host for a live one. An address over plain HTTP, which only the reader's own network may use, adds `lock-open` and *Not encrypted* in `ink`; an HTTPS address on that network does not. The heading ends with **Open** (ghost, `chevron-right`) and an icon-only `ellipsis` menu named *More for {name}*, the same menu as on *Manage catalogs*. It stays on one row on a phone, the actions aligned with the name, and a name that is a host wraps after a dot, never inside a label.
- **The covers** are one row of LibraryBook cards, 118 px wide and 28 px apart (96 px and 16 px on a phone), that scrolls sideways with a 48 px fade at its end: an indexed catalog's newest books, a live catalog's first page. The meta line gives the author, led by a badge when the reader has a copy: **Kept** and **In Dropbox** are FormatBadges, and **New** is RFD 29's NewBadge. A book without a cover gets the generated cover. A cover's author line is opaque, and each specimen ground holds it at 4.5:1 or more where the cover's sheen is brightest.
- **A live shelf fills as covers arrive.** It draws no placeholder covers and no skeletons, and has no end fade while it is shorter than the row; its state line ends with *Loading…* and the section is `aria-busy` until the first page is in.
- **A catalog not on this device** shows its heading alone: *Not on this device* and its download size (*About 9 MB*) on the state line, and **Download** (outline, `download`) in place of **Open**.
- **A catalog added with Add anyway** shows its heading alone with *Not checked yet* and **Check access** (outline), and one `ui-control` `ink-muted` line under it saying the host could not be reached when it was added.
- **Nothing added.** Under the header, *No catalogs yet* in `ed-section` and one `ui-body` `ink-muted` line saying Shōsai downloads nothing until a catalog is added; then the suggested list as one `surface` card lifted by `shadow-raised`, at most 640 px wide: a row for each Shōsai catalog with its name, *From Shōsai*, its books and *About 41 MB* (or *Up to 1 MB* when the manifest lacks a compressed size), and **Add** (outline) named *Add {name}*; then **Add by address** (outline, `link`). Every button is `touch-target` high on tablet and phone.

**ManageCatalogs** (RFD 30; proposed; [specimen](design-system/components/ManageCatalogs.html)). *Manage catalogs*, a catalog's page and *Add a catalog* are pages in one column at most 640 px wide, each opened under a ghost `chevron-left` way back named for where it returns, with its title in `ed-display` (34/40 on desktop, 30/34 on a phone).

- **Manage catalogs** lists the reader's catalogs as rows in one `shadow-raised` `surface` card, `line` between them. A row is a `grip-vertical` handle named *Drag to reorder {name}* (a `touch-target` square on a phone), then the name in `ui-body` weight 600 and two `ui-caption` lines: a tag (*From Shōsai*, *Yours* or *Live*, in the FormatBadge's sunken shape at 11 px) with the host and the number of books, then the size on this device, when it was updated and how it signs in (*Signed in as mira*, *Token*, *Header*, *Key in the address, kept on this device*, *No sign-in*). The text opens the catalog's page. At its end are icon-only `arrow-up` and `arrow-down` buttons named *Move {name} up* and *down*, disabled at the ends of the list, and the `ellipsis` menu: **Rename…** for a catalog added by address, **Sign out…** when a sign-in is stored, and **Remove…** in `danger`. A catalog not on this device reads *Not on this device · About 9 MB to download* with **Download** (outline) before the arrows. On a phone the arrows move into the menu as **Move up** and **Move down**, and **Download** takes its own line under the text. Under the card, **Add a catalog** (outline, `plus`), then a *More from Shōsai* kicker over a card of the Shōsai catalogs not yet added, each with **Add**.
- **A catalog's page** has `ed-section` groups at 20/24, each in a `shadow-raised` `surface` card: **Access**, the last check's result and *Checked today at 09:14* over **Check access** (outline); **Sign-in**, its method and user name as a two-column list (`ink-muted` terms) over **Change…** (outline) and **Sign out…** (ghost), or for a key in the address one `ink-muted` sentence and no buttons; **Details**, the name with **Rename…** (ghost, `accent`), the host, that the address cannot be changed, the kind with its size and update, and what other devices get. Then *Include in Search* beside the application's switch, its 40 × 24 track inside a `touch-target` hit area, with a hint that says what the switch sends: for an indexed catalog, that its books show while Search shows everything and that searching it sends nothing; for a live catalog that offers search, that it receives each query long enough to search, after the reader pauses, while Search shows everything, and still when chosen under *Show* with the switch off. **Remove catalog…** (ghost, `danger`) ends the page. A Shōsai catalog's page has no Sign-in group and no **Rename…**. On a phone the list stacks each term over its value.
- **Add a catalog** has three fields, *Address* and *Name* as labelled text fields (the Name hint is its description; its placeholder *The catalog's own name*), drawn as the application's text fields with `line-strong` borders, and *Sign-in* (*Automatic* with **Change**). Above the buttons, a `surface-sunken` list in `ui-control` says what adding it means: the address in full and the host in weight 600, that Shōsai has not checked it, what its server sees (pages, the download and updates, books fetched, the network address), which queries a live catalog that offers search receives (each one long enough to search, after the reader pauses) and when, that other hosts see the requests made to them, and that opening a copy already in a connection or on the device contacts neither, how 18+ books are hidden and where the address is copied. **Check access** (outline) sits beside **Add catalog**, the surface's one primary. An address with a recognized key shows *Key in the address* and *Kept on this device* in place of **Change**.
- **A check's result** takes the place of that list's foot, above the buttons: a 16 px icon and a weight-600 headline over `ui-body` lines. A catalog Shōsai can read gets `circle-check` in `success` and *Shōsai can read this catalog*, whether it is live or indexed and its books, and its sign-in on a line of its own: *Sign-in accepted, as mira* or *: a token*; *Sign-in not known: …* for a token or header sent once to a public feed; *Sign-in not asked for, so none was sent*; *Sign-in: None* when the reader chose None for a public feed; *Key accepted, judging by Kavita's route* for a key route Shōsai recognizes; or, for any other key in the address, *Read with the address as given*, which says nothing about the key. A server that cannot be reached gets `circle-alert` in `warning` with its headline in `ink`, and **Add anyway** becomes the primary. Every other result stops the add and gets `circle-x` and a `danger` headline and says *Nothing was added*: a refused sign-in, a 403 the server words as too many attempts (in its words), a 400 to a token or a header (with its short reason), a denial under *None*, a denial whose challenge Shōsai cannot answer, a document that is not a catalog, an address the rules refuse before any request (saying Shōsai sent nothing, and naming no destination), a refused redirect (showing where it led, with **Check that address**) and a certificate that does not verify. Each keeps **Check access**, since the server may be fixed, adds **Change** where a sign-in could fix it, never offers **Add anyway**, and disables **Add catalog** until a check succeeds.
- No new foundation tokens and no new shared classes: both specimens compose `sh-screen-title`, `sh-btn`, `sh-book`, `sh-cover`, `sh-badge`, `sh-field` and `sh-kicker` with the existing roles. The text field and the switch are drawn in the specimen only, as the application's Material widgets already paint them. Every control is `touch-target` sized below 1200 px, on tablet and phone, and the phone layout (the header's Search, arrows in the menu, stacked lists) starts below 600 px; and every icon-only button has a tooltip with its accessible name.

## Iconography

[Lucide](https://lucide.dev), as in the Flutter app (`LucideIcons`): 24 px grid, 1.75 px stroke, round caps and joins, drawn in `currentColor`. 16 px in pointer controls, 20 px in touch controls. Every icon-only button has an `aria-label` and a tooltip with the same words.

| Glyph | Meaning |
| --- | --- |
| `library` | The Library place in the sidebar, rail and bottom bar |
| `plus`, `minus` | Add books, make larger; make smaller |
| `x` | Close an open book, panel or peek |
| `list` | Contents |
| `search` | Search books and notes |
| `bookmark` | Bookmarks in the sidebar; bookmark this page (filled in `vermilion` when set) |
| `message-square-text` | Notes: the place in the sidebar, the reader's panel, a note on a highlight |
| `notebook-pen` | Edit a note |
| `file`, `book` | Page note, book note |
| `highlighter` | Highlight, in menus |
| `copy` | Copy text |
| `arrow-right` | Go to a reference |
| `undo-2` | Back to where a jump started |
| `chevron-left`, `chevron-right` | Back to library on phone, previous page; next page (margin chevrons on desktop, shown with the chrome; the ZonesHint glyphs) |
| `columns-2`, `rectangle-vertical` | Two pages, one page |

Add a glyph only from Lucide, at the same stroke, with a row here and its SVG in `docs/design-system/icons/`.

## Logo

The mark is 丸に書 (decided 2026-10-21): the character 書, set in Noto Serif JP Black, inside a plain ring, in the manner of a family crest. It is one colour on any ground: `brand-navy` on light grounds, `brand-cream` on dark, which `brand-mark` selects in the interface. The files live in `assets/logo/`:

| File | What it is |
| --- | --- |
| `shosai-mark.svg` | The mark alone, outlined, in `currentColor` on a 100-unit box: ring radius 45 at a stroke of 5.5, the character 54 units tall. Use this everywhere the mark is drawn, at any size. |
| `shosai-icon.svg`, `assets/shosai-icon.png` | The app icon: the mark in `brand-navy` on a full-bleed `brand-cream` square, at 72% of the side. Platforms mask it themselves (iOS, Android). |
| `shosai-icon-macos.svg` | The macOS icon: the same on a rounded square with the system corner radius and transparent margins. |
| [Website favicon](https://www.readshosai.com/favicon.svg) | The mark on a cream rounded square. |

On iOS and macOS, Dev uses the supplied dark artwork in `assets/shosai-dev-icon.png`
(`AppIconDev`) even in Release mode; production uses the light `AppIcon`.
Android uses the dark artwork from `src/dev/res` in Debug and Profile and the
light icon in Release. Neither choice follows system appearance.
Resize the supplied artwork for the platform catalogs with
`.agents/dev python3 scripts/resize-dev-icons.py`. This does not redraw or
recolor it; macOS adds its existing transparent margins and corner mask.

On Android 8 and later the launcher icon is adaptive
(`android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml`): the mark from
`shosai-mark.svg` as a vector foreground at 0.54 scale on the 108 dp canvas
(ring outer radius 24.3 dp, inside the 33 dp safe zone) over a flat background,
with the same vector as the themed (monochrome) layer. Release takes
`brand-navy` on `brand-cream`; `src/dev/res/values/ic_launcher.xml` inverts the
two colours for Debug and Profile. The square PNGs remain only for Android 7 and
older; without the adaptive icon, Pixel and other launchers shrink them into a
white circle.

In the interface the mark is `sh-mark`: 30 px, the ring a 2 px border in `brand-mark`, the character in Noto Serif JP at weight 900, beside the wordmark *Shōsai* in `ed-wordmark` (`sh-wordmark`) at the head of the sidebar; the rail keeps the mark alone. Keep clear space of at least a quarter of the mark’s width on every side, and do not set the mark smaller than 16 px. Always write the name with its macron: Shōsai. Never recolour, outline, shade or redraw the mark; the ring and the character always move together.

## Motion

Short and functional: 150 ms for hover and toggles, 200 ms ease-out for popovers, peeks and sheets, a page curl about 350 ms or a page slide about 200 ms ease-in-out, or as long as the finger holds it, and instant when Page turn is None or the system asks for reduced motion. Nothing loops or bounces.

## Accessibility

- Text meets 4.5:1 on its ground in both themes; control borders, focus rings and icons meet 3:1.
- Focus is a 2 px `accent` ring offset 2 px, on every interactive element.
- Colour is never the only cue: a noted highlight also gets a dotted underline, and every highlight appears in the notes list with its quote and place.
- Everything works by keyboard: Ctrl+K or ⌘K for search, arrow keys and Space for pages, Alt+← or ⌘[ for Back.

## Changing the system

1. Edit `docs/design-system/tokens.json` and run `make design-system-css`; change `components.css` and the affected previews together.
2. Update this document in the same change, and check both app themes in `make design-system`.
3. A change to fonts is also a typography change: follow [typography.md](typography.md).
4. Copy every token change into `assets/theme/tokens.json` under the same camelCase name and run `make theme-tokens`; the generator's tests compare the two files.
