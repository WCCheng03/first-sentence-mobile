/// MiMo service coordinates shared by the voice clients, the legacy key
/// migration and the auto-created text profile card.
const String mimoServiceBaseUrl = 'https://api.xiaomimimo.com/v1';

/// Model id of the legacy MiMo text endpoint, reused by the migrated profile.
const String mimoLegacyModel = 'mimo-v2.6-flash';

/// Default model prefilled for the auto-created MiMo text profile.
const String mimoDefaultTextModel = mimoLegacyModel;

/// Pay-as-you-go text models offered by the MiMo OpenAI-compatible API.
const List<String> mimoTextModels = <String>[
  mimoDefaultTextModel,
  'mimo-v2.6-pro',
  'mimo-v2.6-pro-ultraspeed',
];
