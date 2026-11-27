import 'learning_models.dart';

/// Language installed when the learning catalog starts empty.
const LearningLanguage defaultLearningLanguage = LearningLanguage(
  code: 'en',
  name: '英语',
  nativeName: 'English',
);

/// Preset languages offered by the "add language" dialog.
///
/// Users never type a language code by hand: the code arrives with the
/// preset entry and is immutable afterwards. The list only seeds the
/// catalog; users can add any of these even when no words exist yet.
const List<LearningLanguage> kPresetLanguages = <LearningLanguage>[
  defaultLearningLanguage,
  LearningLanguage(code: 'ja', name: '日语', nativeName: '日本語'),
  LearningLanguage(code: 'ko', name: '韩语', nativeName: '한국어'),
  LearningLanguage(code: 'fr', name: '法语', nativeName: 'Français'),
  LearningLanguage(code: 'de', name: '德语', nativeName: 'Deutsch'),
  LearningLanguage(code: 'es', name: '西班牙语', nativeName: 'Español'),
  LearningLanguage(code: 'zh', name: '中文', nativeName: '中文'),
];

/// Display name of a preset language code, or null when unknown.
String? presetLanguageName(String code) {
  for (final language in kPresetLanguages) {
    if (language.code == code) {
      return language.name;
    }
  }
  return null;
}
