import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ui/format.dart';

void main() {
  group('formatDue', () {
    final now = DateTime.utc(2026, 9, 11, 12);

    test('null is unplanned', () {
      expect(formatDue(null, now: now), '未安排');
    });

    test('past instants are overdue', () {
      expect(formatDue(DateTime.utc(2026, 9, 10, 12), now: now), '已到期');
    });

    test('same day and next day have dedicated labels', () {
      expect(formatDue(DateTime.utc(2026, 9, 11, 20), now: now), '今天到期');
      expect(formatDue(DateTime.utc(2026, 9, 12, 12), now: now), '明天到期');
    });

    test('near future uses day count, far future uses a date', () {
      expect(formatDue(DateTime.utc(2026, 9, 14, 12), now: now), '3 天后');
      expect(
        formatDue(DateTime.utc(2026, 11, 1, 12), now: now),
        formatDate(DateTime.utc(2026, 11, 1, 12)),
      );
    });
  });

  test('formatStability trims to one decimal and drops .0', () {
    expect(formatStability(0), '0 天');
    expect(formatStability(3.2), '3.2 天');
    expect(formatStability(4.0), '4 天');
    expect(formatStability(21.5), '22 天');
  });

  test('formatDate and formatDateTime are zero padded', () {
    final value = DateTime(2026, 1, 5, 9, 7);
    expect(formatDate(value), '2026-01-05');
    expect(formatDateTime(value), '2026-01-05 09:07');
  });

  test('formatIsoDate passes through or falls back', () {
    expect(formatIsoDate('2026-09-11'), '2026-09-11');
    expect(formatIsoDate(null), '—');
  });
}
