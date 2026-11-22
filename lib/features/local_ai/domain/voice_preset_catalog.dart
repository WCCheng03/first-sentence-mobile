const String defaultSystemVoiceId = 'mimo_default';

class SystemVoicePreset {
  const SystemVoicePreset({
    required this.providerVoiceId,
    required this.name,
    required this.language,
    required this.gender,
  });

  final String providerVoiceId;
  final String name;

  /// Internal grouping key for the gender switch in the editor. Never shown as a
  /// language setting in the UI.
  final String language;
  final String gender;
}

const List<SystemVoicePreset> systemVoicePresets = [
  SystemVoicePreset(
    providerVoiceId: 'mimo_default',
    name: 'MiMo 默认',
    language: '中文',
    gender: '中性',
  ),
  SystemVoicePreset(
    providerVoiceId: '冰糖',
    name: '冰糖',
    language: '中文',
    gender: '女声',
  ),
  SystemVoicePreset(
    providerVoiceId: '茉莉',
    name: '茉莉',
    language: '中文',
    gender: '女声',
  ),
  SystemVoicePreset(
    providerVoiceId: '苏打',
    name: '苏打',
    language: '中文',
    gender: '男声',
  ),
  SystemVoicePreset(
    providerVoiceId: '白桦',
    name: '白桦',
    language: '中文',
    gender: '男声',
  ),
  SystemVoicePreset(
    providerVoiceId: 'Mia',
    name: 'Mia',
    language: '英文',
    gender: '女声',
  ),
  SystemVoicePreset(
    providerVoiceId: 'Chloe',
    name: 'Chloe',
    language: '英文',
    gender: '女声',
  ),
  SystemVoicePreset(
    providerVoiceId: 'Milo',
    name: 'Milo',
    language: '英文',
    gender: '男声',
  ),
  SystemVoicePreset(
    providerVoiceId: 'Dean',
    name: 'Dean',
    language: '英文',
    gender: '男声',
  ),
];
