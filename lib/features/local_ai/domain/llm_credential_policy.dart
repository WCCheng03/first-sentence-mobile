/// Placeholder replaced only at request-build time.
const String llmApiKeyPlaceholder = '{{apiKey}}';

/// Whether a header or query name normally carries a credential.
bool llmNameLooksCredentialBearing(String name) {
  final normalized = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  return normalized == 'auth' ||
      normalized.contains('authorization') ||
      normalized.contains('apikey') ||
      normalized.contains('token') ||
      normalized.contains('secret') ||
      normalized.contains('password') ||
      normalized.contains('passphrase') ||
      normalized.contains('credential');
}

/// Conservative detection for obvious credential values pasted into fields
/// that are stored in the database and exported with snapshots.
bool llmValueLooksCredential(String value) {
  final trimmed = value.trim();
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('bearer ') && lower.length > 15) {
    return true;
  }
  return RegExp(
    r'^(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{20,}|'
    r'xox[baprs]-[A-Za-z0-9-]{10,}|AKIA[0-9A-Z]{16}|'
    r'AIza[0-9A-Za-z_-]{20,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\.)',
  ).hasMatch(trimmed);
}

bool llmTemplateUsesApiKey(String? template) {
  return template?.contains(llmApiKeyPlaceholder) ?? false;
}
