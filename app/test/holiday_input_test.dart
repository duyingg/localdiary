import 'package:app/core/holiday_ics.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

String calendar(String event) =>
    'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\n$event\r\nEND:VEVENT\r\nEND:VCALENDAR';
String holiday({
  String date = '20261112',
  String summary = '节日',
  String extra = '',
}) => 'DTSTART;VALUE=DATE:$date\r\nSUMMARY:$summary\r\n$extra';
void main() {
  test('folding, case-insensitive properties, text escapes and yearly leap days are exact', () {
    final entries = parseHolidayIcs(
      calendar(
        'dtstart;value=date:20240229\r\nsummary:Line\\Nnext\\,a\\;b\\\\n\r\n continued\r\nrrule:freq=yearly',
      ),
    );
    expect(entries.single.title, r'Line next,a;b\ncontinued');
    expect(entries.single.occurrenceIn(2025), isNull);
    expect(entries.single.occurrenceIn(2028), DateTime(2028, 2, 29));
    expect(entries.single.occurrenceIn(2020), isNull);
    expect(() => entries.clear(), throwsUnsupportedError);
  });
  for (final date in ['20260230', '20261301', '00000101', '2026111200']) {
    test(
      'reject invalid date $date without normalization',
      () => expect(
        () => parseHolidayIcs(calendar(holiday(date: date))),
        throwsFormatException,
      ),
    );
  }
  for (final rule in [
    'FREQ=YEARLY;COUNT=2',
    'FREQ=YEARLY;UNTIL=20281231',
    'FREQ=MONTHLY',
    'FREQ=YEARLY;BYDAY=MO',
  ]) {
    test(
      'reject unsupported recurrence $rule instead of changing its meaning',
      () => expect(
        () => parseHolidayIcs(calendar(holiday(extra: 'RRULE:$rule'))),
        throwsFormatException,
      ),
    );
  }
  test('nested alarm summaries cannot replace the event and quoted parameters preserve colons', () {
    final values = parseHolidayIcs(
      calendar(
        'DTSTART;VALUE=DATE:20261112\r\nSUMMARY;X-NAME="a:b":event\r\nBEGIN:VALARM\r\nSUMMARY:alarm\r\nEND:VALARM',
      ),
    );
    expect(values.single.title, 'event');
  });
  test('malformed structure, duplicates, timed and multiday events fail the whole file', () {
    for (final text in [
      calendar(holiday()).replaceFirst('END:VEVENT', 'END:OTHER'),
      calendar(holiday()).replaceFirst('END:VCALENDAR', ''),
      calendar(holiday(extra: 'SUMMARY:duplicate')),
      calendar('DTSTART:20261112T120000Z\nSUMMARY:appointment'),
      calendar(holiday(extra: 'DTEND;VALUE=DATE:20261114')),
      calendar(holiday(extra: 'EXDATE;VALUE=DATE:20271112')),
      calendar(holiday(extra: 'STATUS:CANCELLED')),
      calendar(holiday(summary: r'bad\escape')),
    ]) {
      expect(() => parseHolidayIcs(text), throwsFormatException);
    }
    expect(
      parseHolidayIcs(calendar(holiday(extra: 'DTEND;VALUE=DATE:20261113')))
          .length,
      1,
    );
  });
  test(
    'folded property and event count limits reject rather than truncate',
    () {
      expect(
        () => parseHolidayIcs(calendar(holiday(summary: 'x' * 65536))),
        throwsFormatException,
      );
      final event = 'BEGIN:VEVENT\n${holiday()}\nEND:VEVENT\n';
      expect(
        () => parseHolidayIcs('BEGIN:VCALENDAR\n${event * 10001}END:VCALENDAR'),
        throwsFormatException,
      );
      expect(
        () => parseHolidayIcs('字' * (4 * 1024 * 1024 ~/ 3 + 1)),
        throwsFormatException,
      );
    },
  );
  test(
    'strict persisted holiday objects use the same date and title rules',
    () {
      expect(
        () => ImportedHoliday.fromJson({
          'date': '2026-02-30',
          'title': 'x',
          'yearly': true,
        }),
        throwsA(isA<VaultException>()),
      );
      final h = ImportedHoliday(
        date: DateTime(2026, 11, 12, 12),
        title: ' x ',
        yearly: true,
      );
      expect(ImportedHoliday.fromJson(h.toJson()), h);
    },
  );
  test('duplicate imports avoid writes; an invalid candidate leaves current settings intact', () async {
    final f = await CommitFixture.create();
    addTearDown(f.dispose);
    final entries = parseHolidayIcs(calendar(holiday()));
    expect(await f.vault.importHolidays(entries), 1);
    final before = await f.store.file.readAsBytes(),
        commits = f.io.replacements;
    expect(
      await f.vault.importHolidays(parseHolidayIcs(calendar(holiday()))),
      0,
    );
    expect(f.io.replacements, commits);
    final invalid =
        'BEGIN:VCALENDAR\nBEGIN:VEVENT\n${holiday(summary: 'must not import')}\nEND:VEVENT\nBEGIN:VEVENT\n${holiday(date: '20260230')}\nEND:VEVENT\nEND:VCALENDAR';
    await expectLater(
      Future.sync(() => f.vault.importHolidays(parseHolidayIcs(invalid))),
      throwsFormatException,
    );
    expect(await f.store.file.readAsBytes(), before);
  });
}
