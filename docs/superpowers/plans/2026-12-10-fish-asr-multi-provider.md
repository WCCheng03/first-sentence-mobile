# Fish Audio ASR 多厂商切换 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a user-selectable Fish Audio ASR provider with two Pro models while preserving the existing MiMo, consent, retry, secure-storage, and snapshot flows.

**Architecture:** Register `fish_asr` as a second built-in ASR adapter, store the selected Fish model in the existing generic voice-provider profile, and route it through the existing `AsrEngine`. Extend the voice controller only for same-audio retry and non-sensitive diagnostics; keep chat and sentence-practice result delivery unchanged.

**Tech Stack:** Flutter, Dart, Riverpod, Drift/SQLite, Dio multipart uploads, Flutter widget tests.

**Spec:** `docs/superpowers/specs/2026-12-10-fish-asr-multi-provider-design.md`

## Global Constraints

- Fish endpoint is exactly `https://api.fish.audio/v1/asr`.
- Fish models are exactly `transcribe-2-pro` and `transcribe-1-pro`; never expose or send `transcribe-1`.
- No Beta label appears in settings cards or upload-consent UI.
- No automatic fallback between MiMo/Fish or between Fish models.
- No automatic ASR retry. Only user-triggered retry of the same in-memory recording, provider, and model.
- No `keyterms`.
- Fish request timeout is exactly 3 minutes and remains cancellable.
- New spaces default to MiMo; users may deactivate all ASR.
- Saving Fish settings always activates the Fish ASR provider.
- Fish ASR and Fish TTS credentials remain in separate secure-storage slots.
- Config snapshots include Fish ASR config and encrypted key.
- `AppDatabase.schemaVersion` becomes 28; v23-v27 snapshots remain importable by v28.
- Chat text ASR results auto-send; sentence-practice ASR results fill the editable answer field.
- Do not add per-message ASR provider/model columns or bubble labels.
- Diagnostics may include provider/model/timing/failure type only. Never record audio, transcript, key, request id, or raw provider message.
- Preserve unrelated dirty-worktree changes. Stage only the exact files in each task.
- Before staging a touched file, inspect `git diff --ignore-space-at-eol -- <file>` so line-ending-only noise is not mistaken for task work.
- `docs/superpowers/` is git-ignored; force-add new plan/spec files when committing them.

## Review Focus

- A v27 app must reject a v28 snapshot before restoring any AI config.
- A missing or misspelled Fish model must never be sent as an accidental fallback to `transcribe-1`.
- Retry after a provider/model switch must still use the original locked session and retained audio.
- Fish TTS keys must copy to Fish ASR only after an explicit checkbox action and only within the same space.
- Speaker/event formatting and retained retry audio must not leak into user-visible text or durable storage.

## File Structure

| File | Responsibility |
| - | - |
| `lib/core/db/app_database.dart` | Raise the snapshot compatibility ceiling to schema 28 without changing tables. |
| `lib/features/local_ai/domain/fish_asr_model.dart` | Exact allowlist for the two Fish Pro models. |
| `lib/core/ai/cloud_engine_config.dart` | Fish ASR adapter type, endpoint, built-in config, and provider identifier. |
| `lib/core/ai/cloud_config_repository.dart` | Ensure Fish ASR exists, preserve its selected model, and allow it as active. |
| `lib/features/local_ai/data/fish_asr_client.dart` | Multipart request, model-specific fields, response cleanup, and Fish error mapping. |
| `lib/core/ai/cloud_engine_registry.dart` | Adapt `FishAsrClient` to `CloudAsrAdapter` and the shared ASR engine. |
| `lib/core/ai/cloud_credential_store.dart` | Controlled Fish TTS to Fish ASR credential copy. |
| `lib/features/local_ai/application/cloud_voice_settings_controller.dart` | Model persistence, copy option state, activation, and credential rules. |
| `lib/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart` | Fish card, model selector, and explicit key copy/overwrite UI. |
| `lib/features/local_ai/application/voice_input_controller.dart` | Same-audio retry, cancel-during-upload, and ASR trace hooks. |
| `lib/features/local_ai/application/local_ai_providers.dart` | Wire performance tracing into voice input. |
| `lib/core/diagnostics/performance_tracker.dart` | Allow only safe ASR diagnostic labels and status. |
| `lib/features/local_ai/presentation/local_chat_screen.dart` | Retry and cancel actions in the chat voice status bar. |
| `lib/features/sentence_practice/presentation/widgets/sentence_practice_composer.dart` | Retry/cancel controls for sentence-practice ASR. |
| `docs/DEVELOPMENT.md` | Reflect selectable MiMo/Fish ASR and Fish model behavior. |

---

### Task 1: Raise Schema Compatibility Ceiling

**Files:**
- Modify: `lib/core/db/app_database.dart:152`
- Modify: `test/core/db/app_database_migration_test.dart`
- Modify: `test/core/db/database_snapshot_import_test.dart`
- Modify schema-version expectations in:
  - `test/core/db/sentence_practice_schema_test.dart`
  - `test/core/db/local_learning_schema_test.dart`
  - `test/core/db/local_ai_schema_test.dart`
  - `test/core/db/learning_reminder_schema_test.dart`
  - `test/features/local_learning/domain/daily_learning_progress_test.dart`

**Interfaces:**
- Produces: `AppDatabase.schemaVersion == 28`.
- Produces: snapshot inspection rejects `sourceVersion > currentSchemaVersion`.

- [ ] **Step 1: Write the failing schema-boundary tests**

In `database_snapshot_import_test.dart`, add:

```dart
test('schema 27 app rejects a v28 snapshot before import', () async {
  final bytes = await exportBytesFrom(db);
  await expectLater(
    service.inspectSnapshot(bytes, currentSchemaVersion: 27),
    throwsA(
      isA<SnapshotFormatException>().having(
        (error) => error.code,
        'code',
        SnapshotFormatException.newerSchemaCode,
      ),
    ),
  );
});

test('schema 27 snapshot imports into current schema 28', () async {
  final base = await exportBytesFrom(db);
  final bytes = await _mutateSnapshot(base, (snapshot) {
    snapshot.execute('PRAGMA user_version = 27');
  });
  final preview = await service.inspectSnapshot(
    bytes,
    currentSchemaVersion: db.schemaVersion,
  );
  expect(preview.schemaVersion, 27);
});
```

In `app_database_migration_test.dart`, add a focused test that writes one
`sync_state` row to a current-schema memory database, sets
`PRAGMA user_version = 27`, closes and reopens it, then expects schema 28 and
the row to remain.

- [ ] **Step 2: Run the schema tests to verify failure**

Run:

```powershell
flutter test test/core/db/app_database_migration_test.dart test/core/db/database_snapshot_import_test.dart
```

Expected: FAIL because the current schema is still 27 and the new boundary
test cannot distinguish v27 from v28.

- [ ] **Step 3: Raise the schema version**

Change `AppDatabase.schemaVersion` to `28`. Add this comment beside the bump:

```dart
// v28 is a compatibility ceiling for fish_asr snapshots; no table changes.
```

Replace every exact `schemaVersion, 27` and `PRAGMA user_version = 27`
fixture expectation with `28` only where the test means “current schema”.
Do not alter historical fixture setup values that intentionally create
v23-v27 inputs.

- [ ] **Step 4: Run schema and snapshot tests**

Run:

```powershell
flutter test test/core/db
```

Expected: PASS, including the existing v23-v26 migration tests.

- [ ] **Step 5: Commit**

```powershell
git add lib/core/db/app_database.dart test/core/db/app_database_migration_test.dart test/core/db/database_snapshot_import_test.dart test/core/db/sentence_practice_schema_test.dart test/core/db/local_learning_schema_test.dart test/core/db/local_ai_schema_test.dart test/core/db/learning_reminder_schema_test.dart test/features/local_learning/domain/daily_learning_progress_test.dart
git commit -m "feat: raise schema ceiling for fish asr"
```

---

### Task 2: Add Fish Model and Built-In Provider Configuration

**Files:**
- Create: `lib/features/local_ai/domain/fish_asr_model.dart`
- Create: `test/features/local_ai/domain/fish_asr_model_test.dart`
- Modify: `lib/core/ai/cloud_engine_config.dart`
- Modify: `lib/core/ai/cloud_config_repository.dart`
- Modify: `test/core/ai/cloud_config_repository_test.dart`

**Interfaces:**
- Produces:

```dart
enum FishAsrModel {
  transcribe2Pro('transcribe-2-pro'),
  transcribe1Pro('transcribe-1-pro');

  final String wire;
  static FishAsrModel? tryParse(String? value);
}
```

- Produces: `CloudAdapterType.fishAsr`
- Produces:

```dart
CloudBuiltInConfigs.fishAsr(
  SpaceId space, {
  FishAsrModel model = FishAsrModel.transcribe2Pro,
})
```

- Produces: `CloudBuiltInConfigs.fishAsrId` and
  `CloudBuiltInConfigs.fishAsrEndpoint`.

- [ ] **Step 1: Write failing model tests**

```dart
test('parses only the two Pro models', () {
  expect(FishAsrModel.tryParse('transcribe-2-pro'),
      FishAsrModel.transcribe2Pro);
  expect(FishAsrModel.tryParse('transcribe-1-pro'),
      FishAsrModel.transcribe1Pro);
  expect(FishAsrModel.tryParse('transcribe-1'), isNull);
  expect(FishAsrModel.tryParse('Transcribe-2-Pro'), isNull);
});
```

- [ ] **Step 2: Run the model test to verify failure**

Run:

```powershell
flutter test test/features/local_ai/domain/fish_asr_model_test.dart
```

Expected: FAIL because `FishAsrModel` does not exist.

- [ ] **Step 3: Implement the model and cloud config**

Create the enum with exact lowercase wire values. Add `fishAsr` to
`CloudAdapterType`, add the `/v1/asr` endpoint, built-in ID, constructor,
selectable-ASR list, and `voiceProviderId` mapping.

- [ ] **Step 4: Run model and config smoke tests**

Run:

```powershell
flutter test test/features/local_ai/domain/fish_asr_model_test.dart test/core/ai/cloud_engine_registry_test.dart
```

Expected: PASS; existing MiMo and TTS cases still pass.

- [ ] **Step 5: Write failing repository tests**

Add tests asserting:

```dart
expect(
  configs.map((config) => config.adapterType),
  [CloudAdapterType.mimoAsr, CloudAdapterType.fishAsr],
);
expect(active.id, CloudBuiltInConfigs.mimoAsrId);
```

Also save Fish ASR with `transcribe-1-pro`, activate it, call
`ensureBuiltIns` twice, and assert both the active ID and model are unchanged.

- [ ] **Step 6: Run repository tests to verify failure**

Run:

```powershell
flutter test test/core/ai/cloud_config_repository_test.dart
```

Expected: FAIL because Fish ASR is not ensured or preserved.

- [ ] **Step 7: Implement built-in ensure and activation rules**

In `ensureBuiltIns`, create Fish ASR with the default model only when absent.
In canonical repair, preserve `existing.modelName` for an existing Fish ASR
profile. Permit only MiMo and Fish ASR as active IDs.

- [ ] **Step 8: Run repository tests**

Run:

```powershell
flutter test test/core/ai/cloud_config_repository_test.dart
```

Expected: PASS.

- [ ] **Step 9: Commit**

```powershell
git add lib/features/local_ai/domain/fish_asr_model.dart test/features/local_ai/domain/fish_asr_model_test.dart lib/core/ai/cloud_engine_config.dart lib/core/ai/cloud_config_repository.dart test/core/ai/cloud_config_repository_test.dart
git commit -m "feat: add fish asr provider model"
```

---

### Task 3: Implement Fish ASR Client

**Files:**
- Create: `lib/features/local_ai/data/fish_asr_client.dart`
- Create: `test/features/local_ai/data/fish_asr_client_test.dart`

**Interfaces:**
- Consumes: `FishAsrModel`, `CloudEndpoint`, `CloudAuthConfig`,
  `CloudEngineException`.
- Produces:

```dart
class FishAsrClient {
  FishAsrClient(
    Dio dio, {
    required CloudEndpoint endpoint,
    required CloudAuthConfig auth,
  });

  Future<String> transcribe({
    required String? apiKey,
    required Uint8List audio,
    required String mimeType,
    required FishAsrModel model,
    String? language,
    CancelToken? cancelToken,
  });
}

String normalizeFishTranscript(String raw);
```

- [ ] **Step 1: Write request-shape tests**

Use `RecordingAdapter`, `testDio`, and `jsonBody`. Assert:

```dart
expect(request.uri.toString(), 'https://api.fish.audio/v1/asr');
expect(request.headers['Authorization'], 'Bearer fish-key');
expect(request.headers['model'], 'transcribe-2-pro');
expect(request.receiveTimeout, const Duration(minutes: 3));
```

Read `request.data as FormData` and assert fields:

```text
ignore_timestamps=true
diarize=false
tag_audio_events=false
verbatim=false
text_format=written
```

Assert the sole `audio` file is `recording.wav`, the MIME is `audio/wav`, and
there is no `model` or `keyterms` body field.

- [ ] **Step 2: Write model, cleanup, and error tests**

Add tests for:

- `transcribe-1-pro` omits `verbatim`, `text_format`, and `keyterms`.
- Known language is sent; `auto`/empty is omitted.
- `normalizeFishTranscript` removes `<|speaker:0|>` and `[高兴]`, normalizes
  whitespace, and returns empty for only markers.
- 401, 402, 413, 429, 500, `audio_too_short`, `invalid_audio`, and malformed
  JSON map to the exact `CloudFailureKind` and safe message from the spec.
- Empty audio fails before network.
- Cancellation maps to `CloudFailureKind.cancelled`.

- [ ] **Step 3: Run the client tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/data/fish_asr_client_test.dart
```

Expected: FAIL because `FishAsrClient` does not exist.

- [ ] **Step 4: Implement the client**

Use Dio `FormData`, let Dio set the multipart boundary, add auth plus the exact
model header, and use `Options(validateStatus: (_) => true, receiveTimeout:
Duration(minutes: 3))`. Parse only safe status/code branches. Do not surface
provider `message` or `request_id`.

- [ ] **Step 5: Run client tests**

Run:

```powershell
flutter test test/features/local_ai/data/fish_asr_client_test.dart
```

Expected: PASS.

- [ ] **Step 6: Commit**

```powershell
git add lib/features/local_ai/data/fish_asr_client.dart test/features/local_ai/data/fish_asr_client_test.dart
git commit -m "feat: add fish speech transcription client"
```

---

### Task 4: Register Fish ASR in Cloud Engine Registry

**Files:**
- Modify: `lib/core/ai/cloud_engine_registry.dart`
- Modify: `test/core/ai/cloud_engine_registry_test.dart`

**Interfaces:**
- Consumes: `FishAsrClient`, `FishAsrModel`.
- Produces: `CloudEngineRegistry.asr(...).transcribe(...)` supports
  `CloudAdapterType.fishAsr`.

- [ ] **Step 1: Write a failing registry test**

Save `CloudBuiltInConfigs.fishAsr(..., model:
FishAsrModel.transcribe1Pro)`, store `fish-asr-key`, use a
`RecordingAdapter` returning `jsonBody({'text': 'hello'})`, and assert:

```dart
expect(text, 'hello');
expect(adapter.lastOptions.headers['Authorization'], 'Bearer fish-asr-key');
expect(adapter.lastOptions.headers['model'], 'transcribe-1-pro');
```

Add a second test with `modelName: 'transcribe-1'` and assert configuration
failure with zero requests.

- [ ] **Step 2: Run registry tests to verify failure**

Run:

```powershell
flutter test test/core/ai/cloud_engine_registry_test.dart
```

Expected: FAIL because no Fish ASR adapter is registered.

- [ ] **Step 3: Implement `_FishAsrAdapter`**

Resolve the key through `context.readKey()`, parse the model with
`FishAsrModel.tryParse`, throw `context.configurationError` for unknown values,
and call `FishAsrClient` with the snapshot endpoint/auth.

- [ ] **Step 4: Run registry tests**

Run:

```powershell
flutter test test/core/ai/cloud_engine_registry_test.dart
```

Expected: PASS.

- [ ] **Step 5: Commit**

```powershell
git add lib/core/ai/cloud_engine_registry.dart test/core/ai/cloud_engine_registry_test.dart
git commit -m "feat: route fish asr through engine registry"
```

---

### Task 5: Add Credential Copy and Settings Controller Support

**Files:**
- Modify: `lib/core/ai/cloud_credential_store.dart`
- Create: `test/core/ai/cloud_credential_copy_test.dart`
- Modify: `lib/features/local_ai/application/cloud_voice_settings_controller.dart`
- Modify: `test/features/local_ai/application/cloud_voice_settings_controller_test.dart`

**Interfaces:**
- Produces:

```dart
Future<void> CloudCredentialStore.copyFishTtsCredentialToAsr({
  required CloudProviderConfig source,
  required CloudProviderConfig target,
});
```

- Produces in `CloudVoiceSettingsState`:
  `final bool canCopyFishTtsCredential;`
- Extends:

```dart
CloudVoiceSettingsController.saveAndActivate(
  CloudProviderConfig config, {
  String? apiKey,
  bool copyFishTtsKey = false,
})
```

- [ ] **Step 1: Write failing credential-copy tests**

Assert the method:

- rejects a source/target from different spaces;
- rejects non-Fish-TTS source or non-Fish-ASR target;
- writes the source value into the target slot;
- overwrites an existing target slot only when called;
- throws without changing the target when the source key is missing.

- [ ] **Step 2: Run the copy tests to verify failure**

Run:

```powershell
flutter test test/core/ai/cloud_credential_copy_test.dart
```

Expected: FAIL because the method does not exist.

- [ ] **Step 3: Implement the controlled copy**

Validate both configs, read the source through
`readFor(CloudEngineSnapshot.fromConfig(source))`, and write only to the target
slot. Do not expose the key in return values, exceptions, or state.

- [ ] **Step 4: Write failing controller tests**

Add tests for:

```text
state.canCopyFishTtsCredential is true for any saved Fish TTS key
Fish ASR without its own key and without copy flag is rejected
copy flag saves the key and activates Fish ASR
copy flag overwrites an existing Fish ASR key
typed Fish ASR key wins and source key is not read
later Fish TTS key changes leave Fish ASR unchanged
an active Fish ASR config without a key stays active after load
```

- [ ] **Step 5: Run controller tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/application/cloud_voice_settings_controller_test.dart
```

Expected: FAIL because the state/parameter behavior is missing.

- [ ] **Step 6: Implement controller support**

Populate `canCopyFishTtsCredential` during load/refresh. In
`saveAndActivate`, precedence is: typed key, existing matching Fish ASR key,
explicit Fish TTS copy. Only ASR save activates. On copy failure, return
`null` with the missing-credential or save-failed notice.

- [ ] **Step 7: Run copy and controller tests**

Run:

```powershell
flutter test test/core/ai/cloud_credential_copy_test.dart test/features/local_ai/application/cloud_voice_settings_controller_test.dart
```

Expected: PASS.

- [ ] **Step 8: Commit**

```powershell
git add lib/core/ai/cloud_credential_store.dart test/core/ai/cloud_credential_copy_test.dart lib/features/local_ai/application/cloud_voice_settings_controller.dart test/features/local_ai/application/cloud_voice_settings_controller_test.dart
git commit -m "feat: support fish asr credential setup"
```

---

### Task 6: Build Fish ASR Settings UI

**Files:**
- Modify: `lib/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart`
- Modify: `test/features/local_ai/presentation/cloud_voice_provider_settings_screen_test.dart`

**Interfaces:**
- Consumes: `FishAsrModel`, `canCopyFishTtsCredential`,
  `saveAndActivate(copyFishTtsKey:)`.
- Produces widget keys:
  `voice-provider-fish_asr`, `cloud-voice-fish-model`,
  `cloud-voice-copy-fish-tts-key`.

- [ ] **Step 1: Write failing ASR settings tests**

Assert:

```dart
expect(find.byKey(const Key('voice-provider-fish_asr')), findsOneWidget);
expect(find.textContaining('Beta', findRichText: true), findsNothing);
expect(find.text('测试连接'), findsNothing);
```

Open the Fish editor and assert two model options, default
`transcribe-2-pro`, and the `transcribe-1-pro` limitation notice.

- [ ] **Step 2: Write failing save/copy widget tests**

Select `transcribe-1-pro`, enter a key, save, and assert the stored config
model is `transcribe-1-pro` and Fish is active. With a seed Fish TTS key,
assert the copy checkbox appears. With an existing Fish ASR key, assert the
label says overwrite rather than copy.

- [ ] **Step 3: Run widget tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/presentation/cloud_voice_provider_settings_screen_test.dart
```

Expected: FAIL because Fish ASR is absent from the UI.

- [ ] **Step 4: Implement the provider card and editor**

Add Fish to `_providerLabel`; set the Fish model dropdown from
`FishAsrModel.values`; write the selected wire value into
`config.copyWith(modelName: ...)`; pass `copyFishTtsKey` on save. Keep the MiMo
editor free of model controls. Do not add Beta or connection-test copy.

- [ ] **Step 5: Run widget tests**

Run:

```powershell
flutter test test/features/local_ai/presentation/cloud_voice_provider_settings_screen_test.dart
```

Expected: PASS.

- [ ] **Step 6: Commit**

```powershell
git add lib/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart test/features/local_ai/presentation/cloud_voice_provider_settings_screen_test.dart
git commit -m "feat: add fish asr settings model selector"
```

---

### Task 7: Add Same-Recording Retry and Upload Cancel

**Files:**
- Modify: `lib/features/local_ai/application/voice_input_controller.dart`
- Modify: `test/features/local_ai/application/voice_input_controller_test.dart`
- Modify: `lib/features/local_ai/presentation/local_chat_screen.dart`
- Modify: `lib/features/sentence_practice/presentation/widgets/sentence_practice_composer.dart`
- Modify: `lib/features/sentence_practice/presentation/sentence_practice_screen.dart`
- Modify: `test/features/local_ai/presentation/local_chat_screen_test.dart`
- Modify: `test/features/sentence_practice/presentation/sentence_practice_screen_test.dart`

**Interfaces:**
- Changes:

```dart
enum VoiceInputFailureAction {
  retryUpload,
  recordAgain,
  openSettings,
}
```

- Produces: `Future<void> VoiceInputController.retryUpload()`.
- Retains the existing `finishRecording`, `confirmRecipient`,
  `declineRecipient`, and `cancelRecording` signatures.

- [ ] **Step 1: Write failing controller retry tests**

Use a fake engine that first throws a network `CloudEngineException`, then
succeeds. Grant recipient consent in advance. Assert:

```dart
expect(controller.state.failureAction, VoiceInputFailureAction.retryUpload);
resolver.current = differentSession;
await controller.retryUpload();
expect(originalSession.fakeEngine.networkCalls, 2);
expect(differentSession.fakeEngine.networkCalls, 0);
expect(controller.state.result?.transcript, 'Hello from voice');
```

Add tests proving:

- retry reuses the same audio bytes and language;
- Fish consent shows the configured `/v1/asr` address;
- two Fish models sharing one endpoint share one recipient authorization;
- new recording discards retained retry audio;
- 401/402/invalid audio use `openSettings` or `recordAgain`, not
  `retryUpload`;
- cancel during `transcribing` calls the CancelToken and emits no result;
- answer changes in `resolver.current` are ignored by an active retry.

- [ ] **Step 2: Run controller tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/application/voice_input_controller_test.dart
```

Expected: FAIL because `retryUpload` and the new actions do not exist.

- [ ] **Step 3: Implement retained-capture retry**

Keep a separate retained voice/session/delivery state on transient
`rateLimited`, `server`, and `network` failures. `retryUpload` is valid only
when that state exists; it reuses the same `VoiceAsrSession` and emits through
the existing result listener. Clear retained state on success, cancel, new
capture, discard, or disposal.

- [ ] **Step 4: Run controller tests**

Run:

```powershell
flutter test test/features/local_ai/application/voice_input_controller_test.dart
```

Expected: PASS.

- [ ] **Step 5: Write failing UI tests**

In chat and sentence practice, drive a `retryUpload` state and assert a
`重试上传` button calls the retry callback. While `transcribing`, assert a
`取消` action is visible and invokes `cancelRecording`.

- [ ] **Step 6: Run UI tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/presentation/local_chat_screen_test.dart test/features/sentence_practice/presentation/sentence_practice_screen_test.dart
```

Expected: FAIL because the actions are not rendered.

- [ ] **Step 7: Add retry/cancel UI wiring**

Pass `retryUpload` from each screen. Add a retry button only for
`retryUpload`; add cancel during both recording and transcribing.

- [ ] **Step 8: Run controller and UI tests**

Run:

```powershell
flutter test test/features/local_ai/application/voice_input_controller_test.dart test/features/local_ai/presentation/local_chat_screen_test.dart test/features/sentence_practice/presentation/sentence_practice_screen_test.dart
```

Expected: PASS.

- [ ] **Step 9: Commit**

```powershell
git add lib/features/local_ai/application/voice_input_controller.dart test/features/local_ai/application/voice_input_controller_test.dart lib/features/local_ai/presentation/local_chat_screen.dart lib/features/sentence_practice/presentation/widgets/sentence_practice_composer.dart lib/features/sentence_practice/presentation/sentence_practice_screen.dart test/features/local_ai/presentation/local_chat_screen_test.dart test/features/sentence_practice/presentation/sentence_practice_screen_test.dart
git commit -m "feat: retry asr uploads with the same recording"
```

---

### Task 8: Add Sanitized ASR Diagnostics

**Files:**
- Modify: `lib/core/diagnostics/performance_tracker.dart`
- Modify: `test/core/diagnostics/performance_tracker_test.dart`
- Modify: `lib/features/local_ai/application/voice_input_controller.dart`
- Modify: `lib/features/local_ai/application/local_ai_providers.dart`
- Modify: `test/features/local_ai/application/voice_input_controller_test.dart`

**Interfaces:**
- Adds safe trace context keys:
  `asrProvider`, `asrModel`, `failureKind`, `httpStatus`.
- Adds optional constructor dependency:
  `PerformanceTraceStarter? onTrace`.
- Produces trace name `asrTranscribe`.

- [ ] **Step 1: Write failing PerformanceTracker sanitization tests**

Assert that safe values survive:

```dart
context: {
  'asrProvider': 'fish_asr',
  'asrModel': 'transcribe-2-pro',
  'failureKind': 'network',
  'httpStatus': 503,
}
```

Assert that `transcript`, `audio`, `apiKey`, `requestId`, and `providerMessage`
keys are dropped even when supplied.

- [ ] **Step 2: Run tracker tests to verify failure**

Run:

```powershell
flutter test test/core/diagnostics/performance_tracker_test.dart
```

Expected: FAIL because the new keys are not allow-listed.

- [ ] **Step 3: Implement safe diagnostic keys**

Add the four keys to `_contextKeys`; add the three string keys to
`_labelKeys`. Keep `_safeLabel` validation and the existing bounded trace
storage.

- [ ] **Step 4: Write failing controller trace tests**

Inject a fake `PerformanceTraceStarter`, run one successful Fish-like
transcription and one failure, and assert context contains provider, model,
failure kind, and status but no transcript/audio/key/request id.

- [ ] **Step 5: Run controller tests to verify failure**

Run:

```powershell
flutter test test/features/local_ai/application/voice_input_controller_test.dart
```

Expected: FAIL because voice input does not emit traces.

- [ ] **Step 6: Instrument upload attempts**

Start `asrTranscribe` immediately before each engine call. Finish with
`failureKind: 'none'` on success. Finish with `error.kind.name` and
`httpStatus` on provider failure. Cancel the trace on user cancellation.
Wire `onTrace` from `voiceInputControllerProvider` to
`performanceTrackerProvider`.

- [ ] **Step 7: Run diagnostics and controller tests**

Run:

```powershell
flutter test test/core/diagnostics/performance_tracker_test.dart test/features/local_ai/application/voice_input_controller_test.dart
```

Expected: PASS.

- [ ] **Step 8: Commit**

```powershell
git add lib/core/diagnostics/performance_tracker.dart test/core/diagnostics/performance_tracker_test.dart lib/features/local_ai/application/voice_input_controller.dart lib/features/local_ai/application/local_ai_providers.dart test/features/local_ai/application/voice_input_controller_test.dart
git commit -m "feat: trace asr provider and model safely"
```

---

### Task 9: Verify Snapshot Transfer and Document the Shipped Behavior

**Files:**
- Modify: `test/features/local_learning/application/db_snapshot_api_key_round_trip_test.dart`
- Modify: `docs/DEVELOPMENT.md`
- Force-add: `docs/superpowers/specs/2026-12-10-fish-asr-multi-provider-design.md`
- Force-add: `docs/superpowers/plans/2026-12-10-fish-asr-multi-provider.md`

**Interfaces:**
- Consumes all prior tasks.
- Produces tested round-trip behavior for Fish ASR config, selected model,
  active state, and encrypted key.

- [ ] **Step 1: Write a failing Fish ASR snapshot round-trip test**

In `db_snapshot_api_key_round_trip_test.dart`, export a Fish ASR config with
`transcribe-1-pro` and `fish-asr-secret`, import it into a fresh target, restore
encrypted keys, and assert:

```dart
final result = await DatabaseSnapshotService(
  database: target.db,
  gateway: _CapturingSnapshotGateway(),
).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
final restored = await target.repository.find(sourceRef);
expect(restored!.modelName, 'transcribe-1-pro');
expect(result!.importedRefMap.keys, contains(sourceRef));
expect(
  (await target.repository.active(SpaceId.guest(), AiModality.asr))!.id,
  sourceRef.id,
);
expect(
  await target.credentials.readFor(
    CloudEngineSnapshot.fromConfig(restored),
  ),
  'fish-asr-secret',
);
```

Add a second case that skips key restoration and asserts the active Fish ASR
selection remains while the key is absent. Extend the legacy Fish TTS test to
assert the old plaintext Fish TTS key does not populate Fish ASR.

- [ ] **Step 2: Run snapshot-transfer tests**

Run:

```powershell
flutter test test/features/local_learning/application/db_snapshot_api_key_round_trip_test.dart test/core/db/database_snapshot_import_test.dart
```

Expected: PASS after prior tasks. If it fails, fix only the generic
ASR/TTS credential path in `llm_provider_key_store.dart`; do not add a second
plaintext legacy key field.

- [ ] **Step 3: Update development documentation**

Replace “MiMo ASR only” statements in `docs/DEVELOPMENT.md` with:

- product ASR adapters: MiMo and Fish;
- Fish models: both Pro models, neither labeled Beta;
- no fallback and no keyterms;
- same-recording retry to the locked provider/model;
- Fish ASR key is separate from Fish TTS and enters encrypted cloud credentials;
- schema 28 safely rejects new snapshots in v27.

- [ ] **Step 4: Format and run focused regression**

Run:

```powershell
dart format lib/core/db/app_database.dart lib/core/ai/cloud_engine_config.dart lib/core/ai/cloud_config_repository.dart lib/core/ai/cloud_engine_registry.dart lib/core/ai/cloud_credential_store.dart lib/core/diagnostics/performance_tracker.dart lib/features/local_ai/domain/fish_asr_model.dart lib/features/local_ai/data/fish_asr_client.dart lib/features/local_ai/application/cloud_voice_settings_controller.dart lib/features/local_ai/application/voice_input_controller.dart lib/features/local_ai/application/local_ai_providers.dart lib/features/local_ai/presentation/cloud_voice_provider_settings_screen.dart lib/features/local_ai/presentation/local_chat_screen.dart lib/features/sentence_practice/presentation/widgets/sentence_practice_composer.dart lib/features/sentence_practice/presentation/sentence_practice_screen.dart
flutter test test/core/db test/core/ai test/core/diagnostics test/features/local_ai test/features/sentence_practice test/features/local_learning/application/db_snapshot_api_key_round_trip_test.dart
```

Expected: PASS.

- [ ] **Step 5: Run full verification**

Run:

```powershell
flutter analyze
flutter test
```

Expected: both commands PASS with no analyzer errors or failing tests.

- [ ] **Step 6: Commit**

```powershell
git add test/features/local_learning/application/db_snapshot_api_key_round_trip_test.dart docs/DEVELOPMENT.md
git add -f docs/superpowers/specs/2026-12-10-fish-asr-multi-provider-design.md docs/superpowers/plans/2026-12-10-fish-asr-multi-provider.md
git commit -m "docs: document and verify fish asr rollout"
```

## Self-Review

- **Spec coverage:** Schema 28, provider/model registration, Fish client,
  credential copy, settings UI, same-audio retry, cancellation, diagnostics,
  snapshot transfer, documentation, and regression tests each have an owning
  task.
- **Type consistency:** `FishAsrModel`, `fishAsr`, `fishAsrId`,
  `copyFishTtsCredentialToAsr`, `copyFishTtsKey`,
  `canCopyFishTtsCredential`, `retryUpload`, and `asrTranscribe` are defined
  before use.
- **Review Focus coverage:** Snapshot rejection is Task 1/9; model fallback is
  Task 3/4; locked retry is Task 7; credential copy is Task 5; text cleanup and
  retained-audio disposal are Task 3/7.
- **Proportion:** The plan uses signatures and assertions rather than full
  implementation bodies; each task ends with one independently reviewable
  behavior and commit.
