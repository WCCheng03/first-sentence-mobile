import 'dart:convert';

import '../data/mimo_key_store.dart';

/// Device-only memory of receiver confirmations for ASR uploads.
class AsrRecipientConsentStore {
  const AsrRecipientConsentStore(this._store);

  final SecureValueStore _store;

  static String storageKey(Uri endpoint) {
    final normalized = normalize(endpoint);
    final encoded = base64Url
        .encode(utf8.encode(normalized.toString()))
        .replaceAll('=', '');
    return 'asr_recipient_consent.v1:$encoded';
  }

  static Uri normalize(Uri endpoint) {
    final path = endpoint.path.replaceFirst(RegExp(r'/+$'), '');
    return endpoint.replace(
      scheme: endpoint.scheme.toLowerCase(),
      host: endpoint.host.toLowerCase(),
      path: path,
      query: null,
      fragment: null,
    );
  }

  Future<bool> hasConsent(Uri endpoint) async {
    return await _store.read(storageKey(endpoint)) == 'true';
  }

  Future<void> acknowledge(Uri endpoint) {
    return _store.write(storageKey(endpoint), 'true');
  }
}
