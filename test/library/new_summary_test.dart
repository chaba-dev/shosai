import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shosai_core/shosai_core.dart' show NewArrivals;
import 'package:shosai_flutter/core/library_connection.dart';
import 'package:shosai_flutter/l10n/app_localizations.dart';
import 'package:shosai_flutter/library/view.dart' show newSummaryText;

/// The words of the line above the New shelf (RFD 29), in the device's time
/// zone, whatever zone the test runs in.
void main() {
  final now = DateTime(2026, 12, 21, 18);
  final dropbox = LibraryConnection('db', 'Work', 'dropbox', {});
  final drive = LibraryConnection('gd', 'Mine', 'google-drive', {});
  final folder = LibraryConnection('f', 'Comics', 'folder', {});

  NewArrivals arrived(
    String location,
    List<DateTime> times, {
    DateTime? first,
    bool complete = true,
  }) => NewArrivals(
    location,
    [for (final t in times) t.toUtc()],
    first: (first ?? times.last).toUtc(),
    complete: complete,
  );

  Future<String> say(
    List<NewArrivals> arrivals, {
    List<LibraryConnection>? sources,
    int? matching,
    String locale = 'en',
  }) async => newSummaryText(
    lookupAppLocalizations(Locale(locale)),
    await GlobalMaterialLocalizations.delegate.load(Locale(locale)),
    count: 62,
    line: (
      matching: matching,
      arrivals: arrivals,
      sources: sources ?? [dropbox, drive, folder],
    ),
    now: now,
    use24Hour: true,
  );

  test('one day lists up to three times, in order', () async {
    final today = [
      DateTime(2026, 12, 21, 16, 25),
      DateTime(2026, 12, 21, 14, 10),
    ];
    expect(
      await say([arrived('db', today)]),
      '62 new · From Dropbox today, at 14:10 and 16:25',
    );
    expect(
      await say([arrived('db', today)], matching: 1),
      '1 matching · 62 new in the library · From Dropbox today, at 14:10 and '
      '16:25',
    );
    expect(
      await say([
        arrived('db', [
          DateTime(2026, 12, 20, 16, 25),
          DateTime(2026, 12, 20, 14, 10),
          DateTime(2026, 12, 20, 9, 2),
        ]),
      ]),
      '62 new · From Dropbox yesterday, at 09:02, 14:10 and 16:25',
    );
    expect(
      await say([
        arrived('db', [DateTime(2026, 12, 18, 9)]),
      ]),
      '62 new · From Dropbox on Dec 18, at 09:00',
    );
    expect(
      await say([arrived('db', today)], locale: 'ja'),
      '新着62冊 · 今日 14:10と16:25にDropboxから',
    );
  });

  test(
    'more times on one day, or times the page left out, are a range',
    () async {
      expect(
        await say([
          arrived('db', [
            DateTime(2026, 12, 21, 16, 25),
            DateTime(2026, 12, 21, 14, 10),
            DateTime(2026, 12, 21, 11),
            DateTime(2026, 12, 21, 9, 2),
          ]),
        ]),
        '62 new · From Dropbox today, between 09:02 and 16:25',
      );
      // Two listed of more: the range starts at the earliest, not the
      // earliest listed.
      expect(
        await say([
          arrived(
            'db',
            [DateTime(2026, 12, 21, 16, 25), DateTime(2026, 12, 21, 14, 10)],
            first: DateTime(2026, 12, 21, 8, 1),
            complete: false,
          ),
        ]),
        '62 new · From Dropbox today, between 08:01 and 16:25',
      );
    },
  );

  test('several days are the first and last day', () async {
    expect(
      await say([
        arrived(
          'db',
          [DateTime(2026, 12, 21, 1), DateTime(2026, 12, 20, 23)],
          first: DateTime(2025, 12, 30, 7),
          complete: false,
        ),
      ]),
      '62 new · From Dropbox between Dec 30, 2025 and today',
    );
    expect(
      await say([
        arrived('db', [DateTime(2026, 12, 20, 23), DateTime(2026, 12, 18, 7)]),
      ]),
      '62 new · From Dropbox between Dec 18 and yesterday',
    );
  });

  test('connections are named by kind, or by the reader\'s names when two '
      'share one, latest first', () async {
    final arrivals = [
      arrived('gd', [DateTime(2026, 12, 21, 17)]),
      arrived('db', [DateTime(2026, 12, 21, 16)]),
      arrived('f', [DateTime(2026, 12, 21, 15)]),
      // A connection removed since is left out.
      arrived('gone', [DateTime(2026, 12, 21, 14)]),
    ];
    expect(
      await say(arrivals),
      '62 new · From Google Drive today, at 17:00 · From Dropbox today, at '
      '16:00 · From Comics today, at 15:00',
    );
    expect(
      await say(
        arrivals,
        sources: [
          dropbox,
          LibraryConnection('db2', 'Home', 'dropbox', {}),
          drive,
          folder,
        ],
      ),
      '62 new · From Google Drive today, at 17:00 · From Work today, at '
      '16:00 · From Comics today, at 15:00',
    );
    // A source that gave no added time is named alone.
    expect(
      await say([
        arrived('db', [DateTime(2026, 12, 21, 16)]),
        const NewArrivals('gd', [], first: null, complete: true),
      ]),
      '62 new · From Dropbox today, at 16:00 · From Google Drive',
    );
    expect(
      await say([
        const NewArrivals('gd', [], first: null, complete: true),
      ], locale: 'ja'),
      '新着62冊 · Google Driveから',
    );
  });
}
