import '../domain/space_id.dart';

/// Error codes surfaced by [FishVoiceException] when a Fish voice operation
/// cannot be completed with user-facing validation rules.
enum FishVoiceErrorCode {
  invalidName,
  invalidReferenceId,
  duplicateName,
  duplicateReferenceId,
  notFound,
}

class FishVoiceException implements Exception {
  const FishVoiceException(this.code, this.message);

  final FishVoiceErrorCode code;
  final String message;

  @override
  String toString() => 'FishVoiceException($code): $message';
}

/// A persisted Fish Audio reference voice. The [referenceId] is immutable
/// after creation; only [name] can be changed through the repository.
class FishVoice {
  const FishVoice({
    required this.id,
    required this.spaceId,
    required this.name,
    required this.referenceId,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final SpaceId spaceId;
  final String name;
  final String referenceId;
  final DateTime createdAt;
  final DateTime updatedAt;

  FishVoice copyWith({String? name, DateTime? updatedAt}) => FishVoice(
    id: id,
    spaceId: spaceId,
    name: name ?? this.name,
    referenceId: referenceId,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FishVoice &&
          other.id == id &&
          other.spaceId == spaceId &&
          other.name == name &&
          other.referenceId == referenceId &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(id, spaceId, name, referenceId);

  @override
  String toString() =>
      'FishVoice(id: $id, spaceId: $spaceId, name: $name, '
      'referenceId: $referenceId)';
}
