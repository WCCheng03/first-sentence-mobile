/// MiMo service coordinates shared by the voice clients and the legacy key
/// migration.
///
/// The text model layer no longer hardcodes a vendor: a migrated profile stores
/// its own base URL and model id. These constants stay the single source for
/// the voice-only HTTP client and for the migration that copies the retired
/// MiMo key into a provider profile, so the two can never drift apart.
const String mimoServiceBaseUrl = 'https://api.xiaomimimo.com/v1';

/// Model id of the legacy MiMo text endpoint, reused by the migrated profile.
const String mimoLegacyModel = 'mimo-v2.6-flash';
