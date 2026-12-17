import 'package:naboo/services/seasonal/seasonal_icon_rules.dart';
import 'package:flutter_test/flutter_test.dart';

/// وقت بتوقيت بغداد (+03:00).
DateTime bg(String s) => DateTime.parse('$s+03:00');

SeasonalConfig cfg({
  bool kill = false,
  bool newYear = true,
  bool ramadan = false,
  String? eidUntil,
}) =>
    SeasonalConfig.fromJson({
      'kill': kill,
      'new_year': {'enabled': newYear},
      'ramadan': {'on': ramadan},
      'eid_fitr': {'until': eidUntil},
    });

void main() {
  group('isNewYearPeriod (Baghdad)', () {
    test('edges at Baghdad midnight', () {
      expect(isNewYearPeriod(bg('2027-12-24T23:59:59')), isFalse);
      expect(isNewYearPeriod(bg('2027-12-25T00:00:00')), isTrue);
      expect(isNewYearPeriod(bg('2027-12-31T23:59:59')), isTrue);
      expect(isNewYearPeriod(bg('2028-01-01T00:00:00')), isTrue);
      expect(isNewYearPeriod(bg('2028-01-05T23:59:59')), isTrue);
      expect(isNewYearPeriod(bg('2028-01-06T00:00:00')), isFalse);
    });
    test('uses Baghdad, not the device zone or UTC', () {
      // 22:00 UTC يوم 24/12 = 01:00 بغداد يوم 25/12
      expect(isNewYearPeriod(DateTime.utc(2027, 12, 24, 22)), isTrue);
      // 21:30 UTC يوم 5/1 = 00:30 بغداد يوم 6/1
      expect(isNewYearPeriod(DateTime.utc(2028, 1, 5, 21, 30)), isFalse);
    });
  });

  group('activeOccasion order', () {
    final nyDay = bg('2027-12-28T12:00:00');
    test('kill wins over everything', () {
      expect(activeOccasion(cfg(kill: true, ramadan: true), nyDay),
          SeasonalOccasion.original);
    });
    test('ramadan over eid and new year', () {
      expect(
        activeOccasion(
            cfg(ramadan: true, eidUntil: '2028-01-01T00:00:00+03:00'), nyDay),
        SeasonalOccasion.ramadan,
      );
    });
    test('eid until the second, then new year', () {
      final c = cfg(eidUntil: '2027-12-29T00:00:00+03:00');
      expect(activeOccasion(c, nyDay), SeasonalOccasion.eidFitr);
      expect(activeOccasion(c, bg('2027-12-28T23:59:59')),
          SeasonalOccasion.eidFitr);
      expect(activeOccasion(c, bg('2027-12-29T00:00:00')),
          SeasonalOccasion.newYear);
    });
    test('eid ends back to original outside new year', () {
      final c = cfg(eidUntil: '2027-03-14T00:00:00+03:00');
      expect(activeOccasion(c, bg('2027-03-13T23:59:59')),
          SeasonalOccasion.eidFitr);
      expect(activeOccasion(c, bg('2027-03-14T00:00:00')),
          SeasonalOccasion.original);
    });
    test('new year disabled → original', () {
      expect(activeOccasion(cfg(newYear: false), nyDay),
          SeasonalOccasion.original);
    });
    test('ordinary day → original', () {
      expect(activeOccasion(cfg(), bg('2027-06-01T12:00:00')),
          SeasonalOccasion.original);
    });
  });

  group('SeasonalConfig.fromJson', () {
    test('missing or broken → safe fallback', () {
      for (final raw in <Object?>[null, 5, 'x', [], {'ramadan': 'on'}]) {
        final c = SeasonalConfig.fromJson(raw);
        expect(c.kill, isFalse);
        expect(c.ramadanOn, isFalse);
        expect(c.eidUntil, isNull);
        expect(c.newYearEnabled, isTrue);
        expect(activeOccasion(c, bg('2027-06-01T12:00:00')),
            SeasonalOccasion.original);
      }
    });
    test('bad date → no eid', () {
      expect(
          SeasonalConfig.fromJson({
            'eid_fitr': {'until': 'soon'}
          }).eidUntil,
          isNull);
    });
    test('reads what the admin writes (ISO in UTC)', () {
      final c = SeasonalConfig.fromJson({
        'eid_fitr': {'until': '2027-03-13T21:00:00.000Z'},
      });
      expect(c.eidUntil, bg('2027-03-14T00:00:00').toUtc());
    });
    test('greetings: owner text, else ready text; trimmed and capped', () {
      final c = SeasonalConfig.fromJson({
        'greetings': {
          'ramadan': {'title': '  رمضان مبارك ', 'body': 'x' * 500},
          'eid_fitr': {'title': '', 'body': ''},
        },
      });
      expect(c.greetingFor(SeasonalOccasion.ramadan).title, 'رمضان مبارك');
      expect(c.greetingFor(SeasonalOccasion.ramadan).body.length, 300);
      expect(c.greetingFor(SeasonalOccasion.eidFitr).title,
          defaultSeasonalGreetings[SeasonalOccasion.eidFitr]!.title);
      expect(c.greetingFor(SeasonalOccasion.newYear).title, 'سنة جديدة سعيدة');
    });
  });

  group('nextSeasonalBoundary', () {
    test('ordinary day → next 25/12 midnight Baghdad', () {
      expect(nextSeasonalBoundary(cfg(), bg('2027-06-01T12:00:00')),
          bg('2027-12-25T00:00:00').toUtc());
    });
    test('inside new year → 6/1 midnight Baghdad', () {
      expect(nextSeasonalBoundary(cfg(), bg('2027-12-28T12:00:00')),
          bg('2028-01-06T00:00:00').toUtc());
      expect(nextSeasonalBoundary(cfg(), bg('2028-01-03T12:00:00')),
          bg('2028-01-06T00:00:00').toUtc());
    });
    test('eid end comes first when sooner', () {
      final c = cfg(eidUntil: '2027-03-14T00:00:00+03:00');
      expect(nextSeasonalBoundary(c, bg('2027-03-10T12:00:00')),
          bg('2027-03-14T00:00:00').toUtc());
    });
    test('past eid end is ignored', () {
      final c = cfg(eidUntil: '2027-03-14T00:00:00+03:00');
      expect(nextSeasonalBoundary(c, bg('2027-03-20T12:00:00')),
          bg('2027-12-25T00:00:00').toUtc());
    });
    test('always in the future, even exactly at a boundary', () {
      final now = bg('2027-12-25T00:00:00');
      expect(nextSeasonalBoundary(cfg(), now).isAfter(now.toUtc()), isTrue);
    });
  });
}
