/// Domain model for the LLM-authored scene that drives a structured chat.
///
/// The data contract uses Chinese prose fields, strict validation,
/// and the opening-party/hint invariant.
library;

enum StructuredChatOpeningParty { assistant, user }

class StructuredChatScene {
  const StructuredChatScene({
    required this.situation,
    required this.assistantRole,
    required this.userRole,
    required this.goal,
    required this.openingParty,
    this.userOpeningHint,
  });

  factory StructuredChatScene.fromJson(Map<String, dynamic> json) {
    final openingPartyValue = json['openingParty'];
    if (openingPartyValue is! String) {
      throw const FormatException('scene openingParty is missing');
    }
    final StructuredChatOpeningParty openingParty;
    switch (openingPartyValue) {
      case 'assistant':
        openingParty = StructuredChatOpeningParty.assistant;
      case 'user':
        openingParty = StructuredChatOpeningParty.user;
      default:
        throw const FormatException('scene openingParty is unknown');
    }

    final hint = _normalizedChineseField(
      json['userOpeningHint'],
      'userOpeningHint',
      maxLength: 300,
    );
    switch (openingParty) {
      case StructuredChatOpeningParty.assistant:
        if (hint != null) {
          throw const FormatException(
            'assistant opening scene must not carry a user hint',
          );
        }
      case StructuredChatOpeningParty.user:
        if (hint == null) {
          throw const FormatException(
            'user opening scene requires a user hint',
          );
        }
    }

    return StructuredChatScene(
      situation: _requireChineseField(
        json['situation'],
        'situation',
        maxLength: 500,
      ),
      assistantRole: _requireChineseField(
        json['assistantRole'],
        'assistantRole',
        maxLength: 500,
      ),
      userRole: _requireChineseField(
        json['userRole'],
        'userRole',
        maxLength: 500,
      ),
      goal: _requireChineseField(json['goal'], 'goal', maxLength: 500),
      openingParty: openingParty,
      userOpeningHint: hint,
    );
  }

  final String situation;
  final String assistantRole;
  final String userRole;
  final String goal;
  final StructuredChatOpeningParty openingParty;
  final String? userOpeningHint;

  Map<String, dynamic> toJson() => {
    'situation': situation,
    'assistantRole': assistantRole,
    'userRole': userRole,
    'goal': goal,
    'openingParty': openingParty.name,
    'userOpeningHint': userOpeningHint,
  };

  /// Required Chinese prose field: non-empty after trimming, within the
  /// documented length limit, and containing at least one Han character.
  static String _requireChineseField(
    Object? value,
    String name, {
    required int maxLength,
  }) {
    if (value == null) {
      throw FormatException('scene $name is missing');
    }
    return _normalizedChineseField(value, name, maxLength: maxLength)!;
  }

  /// Chinese prose fields must be non-empty after trimming, stay within the
  /// documented length limit, and contain at least one Han character.
  static String? _normalizedChineseField(
    Object? value,
    String name, {
    required int maxLength,
  }) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw FormatException('scene $name is not a string');
    }
    final normalized = value.trim();
    if (normalized.isEmpty) {
      throw FormatException('scene $name must not be empty');
    }
    if (normalized.length > maxLength) {
      throw FormatException('scene $name exceeds $maxLength characters');
    }
    final hasHanCharacter = normalized.runes.any(
      (rune) =>
          (rune >= 0x4E00 && rune <= 0x9FFF) ||
          (rune >= 0x3400 && rune <= 0x4DBF),
    );
    if (!hasHanCharacter) {
      throw FormatException('scene $name must contain Chinese prose');
    }
    return normalized;
  }
}
