import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/domain/enums.dart';

void main() {
  test('parses known wire values', () {
    expect(Rating.fromWire('Good'), Rating.good);
    expect(Rating.fromWire('Again'), Rating.again);
    expect(CardState.fromWire('REVIEW'), CardState.review);
    expect(TaskDayStatus.fromWire('CLOSED'), TaskDayStatus.closed);
  });

  test('falls back to unknown for unrecognized values', () {
    expect(Rating.fromWire('Perfect'), Rating.unknown);
    expect(CardState.fromWire(''), CardState.unknown);
    expect(TaskDayStatus.fromWire('ARCHIVED'), TaskDayStatus.unknown);
  });
}
