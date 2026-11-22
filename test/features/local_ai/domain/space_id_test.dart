import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

void main() {
  test('guest and user spaces have stable values and safe path segments', () {
    expect(SpaceId.guest().value, 'guest');
    expect(SpaceId.guest().pathSegment, 'guest');
    expect(SpaceId.forUser(42).value, 'user:42');
    expect(SpaceId.forUser(42).pathSegment, 'user_42');
    expect(SpaceId.forUser(42), SpaceId.forUser(42));
  });

  test('user spaces do not collide with guest', () {
    expect(SpaceId.forUser(1), isNot(SpaceId.guest()));
  });
}
