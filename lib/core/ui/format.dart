/// Display formatting for dates, due intervals and memory numbers.
///
/// The backend speaks UTC (`studyDate` is a UTC `LocalDate`, `dueAt` is an
/// `OffsetDateTime`); everything here is display-only and never feeds a write
/// or a computation the server owns.
library;

/// Relative due label for a card: "已到期" / "今天到期" / "明天到期" /
/// "3 天后" / a concrete date once it is far enough out.
String formatDue(DateTime? dueAt, {DateTime? now}) {
  if (dueAt == null) return '未安排';
  final current = now ?? DateTime.now();
  final diff = dueAt.difference(current);
  if (diff.isNegative) return '已到期';
  final days = diff.inDays;
  if (days == 0) return '今天到期';
  if (days == 1) return '明天到期';
  if (days <= 30) return '$days 天后';
  return formatDate(dueAt);
}

/// "yyyy-MM-dd" from an instant (local time).
String formatDate(DateTime value) {
  final local = value.toLocal();
  return '${local.year.toString().padLeft(4, '0')}-'
      '${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}';
}

/// "yyyy-MM-dd HH:mm" from an instant (local time).
String formatDateTime(DateTime value) {
  final local = value.toLocal();
  return '${formatDate(local)} '
      '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';
}

/// A UTC `LocalDate` string (`yyyy-MM-dd`) as-is, or "—" when absent.
String formatIsoDate(String? value) => value ?? '—';

/// Stability in days, trimmed to at most one decimal.
String formatStability(double stability) {
  if (stability <= 0) return '0 天';
  if (stability < 10) {
    final trimmed = stability.toStringAsFixed(1);
    return '${trimmed.endsWith('.0') ? trimmed.substring(0, trimmed.length - 2) : trimmed} 天';
  }
  return '${stability.round()} 天';
}
