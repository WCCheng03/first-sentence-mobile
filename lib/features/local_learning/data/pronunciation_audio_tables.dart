import 'package:drift/drift.dart';

/// Index of generated pronunciation files stored outside SQLite.
///
/// This is a rebuildable, device-local cache. It intentionally has no foreign
/// keys to learning content so restoring or replacing that content cannot
/// cascade-delete reusable audio.
@DataClassName('PronunciationAudioRow')
@TableIndex(
  name: 'pronunciation_audio_relative_path',
  columns: {#relativePath},
  unique: true,
)
@TableIndex(name: 'pronunciation_audio_last_used', columns: {#lastUsedAt})
class PronunciationAudio extends Table {
  TextColumn get cacheKey => text()();
  TextColumn get spokenText => text().named('text')();
  TextColumn get languageCode => text().nullable()();
  TextColumn get voiceId => text()();
  TextColumn get voiceFingerprint => text()();
  TextColumn get relativePath => text()();
  TextColumn get mimeType => text().withDefault(const Constant('audio/mpeg'))();
  IntColumn get byteSize => integer()();
  TextColumn get sha256 => text()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get lastUsedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {cacheKey};
}
