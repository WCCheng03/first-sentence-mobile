/// String-valued enums mirroring the mobile-service contract.
///
/// The backend serializes enums as their exact names (`"Good"`, `"REVIEW"`,
/// ...). Every enum carries an [unknown] fallback so a value added server-side
/// later cannot crash parsing; callers must handle it.
///
/// `PlanMode` used to live here. It is gone with the course layer: a plan now
/// always targets a domain, so a mode field could only ever echo a constant.
library;

/// The grades the server accepts.
///
/// `Easy` is gone: the study card offers two ratings on a new word
/// (Again/Good) and three on a review card (Again/Hard/Good), so the fourth
/// grade can never be produced. Historical records may still carry `"Easy"` —
/// [fromWire] falls back to [Rating.unknown] for those, which renders as
/// "未知" rather than crashing.
enum Rating {
  again('Again'),
  hard('Hard'),
  good('Good'),
  unknown('');

  const Rating(this.wire);

  final String wire;

  static Rating fromWire(String? value) => values.firstWhere(
    (candidate) => candidate != unknown && candidate.wire == value,
    orElse: () => unknown,
  );
}

enum CardState {
  newCard('NEW'),
  learning('LEARNING'),
  review('REVIEW'),
  relearning('RELEARNING'),
  unknown('');

  const CardState(this.wire);

  final String wire;

  static CardState fromWire(String? value) => values.firstWhere(
    (candidate) => candidate != unknown && candidate.wire == value,
    orElse: () => unknown,
  );
}

enum TaskDayStatus {
  pending('PENDING'),
  done('DONE'),
  closed('CLOSED'),
  unknown('');

  const TaskDayStatus(this.wire);

  final String wire;

  static TaskDayStatus fromWire(String? value) => values.firstWhere(
    (candidate) => candidate != unknown && candidate.wire == value,
    orElse: () => unknown,
  );
}
