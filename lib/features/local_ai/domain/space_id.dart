class SpaceId {
  const SpaceId._(this.value, this.pathSegment);

  factory SpaceId.guest() => const SpaceId._('guest', 'guest');

  factory SpaceId.forUser(int userId) {
    if (userId <= 0) {
      throw ArgumentError.value(userId, 'userId', 'must be positive');
    }
    return SpaceId._('user:$userId', 'user_$userId');
  }

  factory SpaceId.parse(String value) {
    if (value == 'guest') {
      return SpaceId.guest();
    }
    if (value.startsWith('user:')) {
      final userId = int.tryParse(value.substring(5));
      if (userId != null && userId > 0) {
        return SpaceId.forUser(userId);
      }
    }
    throw ArgumentError.value(value, 'value', 'invalid space id');
  }

  final String value;
  final String pathSegment;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is SpaceId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}
