/// Injectable source of local study dates and review instants.
///
/// FSRS scheduling always works on explicit UTC instants, while study days are
/// grouped by the device-local calendar date. Both come from this clock so
/// scheduling, replay, backups and tests stay deterministic and never depend on
/// the moment a method happens to be called.
abstract class LearningClock {
  const LearningClock();

  /// Offset from UTC used by offset-based clocks to map an instant onto a local
  /// calendar date.
  Duration get localOffset;

  /// The current instant, as UTC.
  DateTime nowUtc();

  /// `yyyy-MM-dd` study date that contains [instant].
  String localDate(DateTime instant) {
    final local = instant.toUtc().add(localOffset);
    return _isoDate(local.year, local.month, local.day);
  }

  /// UTC instant at which the local day [localDate] starts.
  ///
  /// [localDate] must be a valid `yyyy-MM-dd` study date.
  DateTime startOfLocalDay(String localDate) {
    final parts = _parseLocalDate(localDate);
    return DateTime.utc(
      parts.year,
      parts.month,
      parts.day,
    ).subtract(localOffset);
  }

  /// UTC instant of a wall-clock minute on a device-local study date.
  ///
  /// Fixed-offset clocks can add elapsed minutes. Time-zone-aware clocks must
  /// override this so DST transition days preserve the requested wall time.
  DateTime localMinuteUtc(String localDate, int minuteOfDay) {
    return startOfLocalDay(localDate).add(Duration(minutes: minuteOfDay));
  }
}

final RegExp _localDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

String _isoDate(int year, int month, int day) {
  final buffer = StringBuffer()
    ..write(year.toString().padLeft(4, '0'))
    ..write('-')
    ..write(month.toString().padLeft(2, '0'))
    ..write('-')
    ..write(day.toString().padLeft(2, '0'));
  return buffer.toString();
}

({int year, int month, int day}) _parseLocalDate(String localDate) {
  final match = _localDatePattern.firstMatch(localDate);
  if (match == null) {
    throw ArgumentError.value(
      localDate,
      'localDate',
      'Expected a yyyy-MM-dd study date',
    );
  }
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final probe = DateTime.utc(year, month, day);
  if (probe.year != year || probe.month != month || probe.day != day) {
    throw ArgumentError.value(
      localDate,
      'localDate',
      'Not a real calendar date',
    );
  }
  return (year: year, month: month, day: day);
}

/// Clock backed by the device clock and the device time zone.
///
/// Calendar mapping deliberately delegates to [DateTime.toLocal] instead of
/// applying the current offset to the instant. This keeps historic and future
/// dates correct in zones that observe daylight saving time.
class SystemLearningClock extends LearningClock {
  const SystemLearningClock();

  @override
  Duration get localOffset => DateTime.now().timeZoneOffset;

  @override
  DateTime nowUtc() => DateTime.now().toUtc();

  @override
  String localDate(DateTime instant) {
    final local = instant.toLocal();
    return _isoDate(local.year, local.month, local.day);
  }

  @override
  DateTime startOfLocalDay(String localDate) {
    final parts = _parseLocalDate(localDate);
    return DateTime(parts.year, parts.month, parts.day).toUtc();
  }

  @override
  DateTime localMinuteUtc(String localDate, int minuteOfDay) {
    final parts = _parseLocalDate(localDate);
    return DateTime(
      parts.year,
      parts.month,
      parts.day,
      minuteOfDay ~/ 60,
      minuteOfDay % 60,
    ).toUtc();
  }
}

/// Clock pinned to a fixed instant.
///
/// Used by tests and by deterministic replay, where the study date must not
/// move with the wall clock. [localOffset] defaults to UTC so a fixture instant
/// maps to the same calendar date on every machine.
class FixedLearningClock extends LearningClock {
  FixedLearningClock(DateTime nowUtc, {this.localOffset = Duration.zero})
    : _now = nowUtc.toUtc();

  final DateTime _now;

  @override
  final Duration localOffset;

  @override
  DateTime nowUtc() => _now;
}
