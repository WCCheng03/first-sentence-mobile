import '../../local_ai/data/mimo_key_store.dart';

/// Device-only preferences that must stay outside database snapshots.
class SentencePracticeDevicePreferences {
  const SentencePracticeDevicePreferences(this._store);

  static const String privacyNoticeSeenKey =
      'sentence_practice.privacy_notice_seen.v1';

  final SecureValueStore _store;

  Future<bool> hasAcknowledgedPrivacyNotice() async {
    return await _store.read(privacyNoticeSeenKey) == 'true';
  }

  Future<void> acknowledgePrivacyNotice() {
    return _store.write(privacyNoticeSeenKey, 'true');
  }
}
