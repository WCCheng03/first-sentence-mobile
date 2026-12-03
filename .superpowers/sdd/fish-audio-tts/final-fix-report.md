# Fish Audio TTS Final Fix Report

Date: 2026-12-03

Branch: `codex/fish-audio-tts`

Starting head: `93d86223d676454e9546b144902b5261f92a348b`

Status: Complete. All six non-deferred final-review findings are fixed. The
deferred list was not changed.

## Finding Mapping

### 1. Chat and manual replay surface safe TTS failures

Implementation:

- `lib/features/local_ai/presentation/local_chat_screen.dart:453` derives the
  failed TTS segment from the existing per-message `audioByMessage` state.
- `lib/features/local_ai/presentation/local_chat_screen.dart:601` selects the
  existing failed audio row without introducing a parallel error system.
- Configuration, authorization, and model/endpoint failures offer
  `去语音设置` using the Voice deep link.
- Rate-limit, server, network, invalid-response, and other retryable failures
  offer `重试音频`, which uses `replayMessage` and therefore the same synthesis
  path as manual replay.
- `lib/features/local_ai/presentation/widgets/local_message_bubble.dart:61`
  renders the safe persisted failure message inside the assistant bubble with
  the appropriate settings or retry action.

Test evidence:

- `test/features/local_ai/presentation/local_chat_screen_test.dart:640`
  verifies an unauthorized Fish failure shows safe copy and settings guidance,
  then remains visible after a failed manual replay.
- `test/features/local_ai/presentation/local_chat_screen_test.dart:682`
  verifies a network Fish failure offers `重试音频`, then surfaces the same
  failure and retry action after manual replay.
- `test/features/local_ai/application/local_chat_controller_test.dart:743`
  verifies the controller exposes the persisted failed audio row in state and
  returns it to ready state after retry.

### 2. Fish setup recovery opens the Voice tab

Implementation:

- `lib/features/local_ai/presentation/llm_provider_settings_screen.dart:21`
  defines the typed Text/Voice initial-tab contract and Voice route.
- `lib/features/local_ai/presentation/llm_provider_settings_screen.dart:496`
  applies the selected initial tab to `DefaultTabController`.
- `lib/app_router.dart:177` parses `?tab=voice`; missing or unknown values keep
  the Text tab default.
- `lib/features/local_ai/presentation/new_conversation_screen.dart:235` sends
  Fish setup recovery to the Voice route.

Test evidence:

- `test/features/local_ai/presentation/new_conversation_screen_test.dart:541`
  verifies the Fish recovery action emits
  `/local-ai/settings?tab=voice`.
- `test/app_router_test.dart:462` verifies that route opens the Voice controls.
- Existing settings tests continue to verify no-query construction starts on
  the Text tab.

### 3. Fish invalid requests name the selected model

Implementation:

- `lib/features/local_ai/data/fish_tts_client.dart:274` includes both the model
  label and wire ID, for example `S2.1 Pro (s2.1-pro)`, in safe 400/422 copy.
- The model is threaded through HTTP and Dio bad-response mapping.

Test evidence:

- `test/features/local_ai/data/fish_tts_client_test.dart:131` covers 400 and
  422, asserts the model label and wire ID are present, and asserts provider
  response body content is absent.

### 4. Fish settings snapshot and key copy is accurate

Implementation:

- `lib/features/local_ai/presentation/llm_provider_settings_screen.dart:738`
  now states that model and `reference_id` are copied into new Fish
  conversations, while replacing or clearing the API key immediately affects
  all Fish conversations.

Test evidence:

- `test/features/local_ai/presentation/llm_provider_settings_screen_test.dart:332`
  asserts the corrected copy and rejects the old blanket "future
  conversations" statement.

### 5. Drama 3 is labeled paid and legacy

Implementation:

- `lib/features/local_ai/presentation/llm_provider_settings_screen.dart:35`
  labels the model `Drama 3 · 旧版付费`.

Test evidence:

- `test/features/local_ai/presentation/llm_provider_settings_screen_test.dart:362`
  asserts the exact menu label.

### 6. Empty-audio fallback is provider-neutral

Implementation:

- `lib/features/local_ai/application/audio_pipeline.dart:484` now uses
  `TTS 服务返回了空音频`.

Test evidence:

- `test/features/local_ai/application/audio_pipeline_test.dart:386` exercises
  both MiMo and Fish contexts, asserts the same safe copy, and asserts the copy
  does not contain `MiMo`.

## TDD RED/GREEN

| Behavior group | RED evidence | GREEN evidence |
| --- | --- | --- |
| Chat/manual replay failure | `flutter test test\features\local_ai\presentation\local_chat_screen_test.dart --plain-name "Fish audio failure surfaces safe settings guidance through replay"` failed with zero `chat-audio-error-*` widgets. The transient variant failed the same way. | The same two focused widget tests passed after wiring failed audio state into the bubble. |
| Fish setup deep link | `flutter test test\features\local_ai\presentation\new_conversation_screen_test.dart --plain-name "Fish setup recovery deep-links to voice settings"` failed: expected `voice`, actual `null`. `flutter test test\app_router_test.dart --plain-name "voice settings deep link opens the Voice tab"` failed with no `voice-api-key`. | Both focused tests passed after adding the typed initial tab and Voice route. |
| Selected-model invalid request | `flutter test test\features\local_ai\data\fish_tts_client_test.dart --plain-name "invalid requests name the selected model without provider body"` failed because the safe message did not contain `S2.1 Pro`. | The focused test passed with both label and wire ID present and no provider body. |
| Settings snapshot/key copy | `flutter test test\features\local_ai\presentation\llm_provider_settings_screen_test.dart --plain-name "fish settings show key reference and model fields"` failed because the corrected copy was absent. | The focused test passed with the corrected model/reference versus key behavior. |
| Drama 3 label | `flutter test test\features\local_ai\presentation\llm_provider_settings_screen_test.dart --plain-name "fish model menu offers six models and no s1"` failed because `Drama 3 · 旧版付费` was absent. | The focused test passed with the paid+legacy label. |
| Provider-neutral empty audio | `flutter test test\features\local_ai\application\audio_pipeline_test.dart --plain-name "empty audio uses provider-neutral failure copy"` failed: expected `TTS 服务返回了空音频`, actual `MiMo 返回了空音频`. | The focused test passed for both MiMo and Fish contexts. |

## Verification

Focused suite:

```powershell
flutter test test\app_router_test.dart test\features\local_ai\application\audio_pipeline_test.dart test\features\local_ai\application\local_chat_controller_test.dart test\features\local_ai\data\fish_tts_client_test.dart test\features\local_ai\presentation\local_chat_screen_test.dart test\features\local_ai\presentation\llm_provider_settings_screen_test.dart test\features\local_ai\presentation\new_conversation_screen_test.dart
```

Result: `185` tests passed.

Analyzer:

```powershell
& 'D:\Apps_wwc\code\flutter\bin\flutter.bat' analyze
```

Result: `No issues found! (ran in 4.1s)`.

The extensionless `flutter` launcher initially failed inside `shared.sh` with
`$'\r': command not found`; invoking `flutter.bat` directly avoided the
environment wrapper issue.

Full suite:

```powershell
& 'D:\Apps_wwc\code\flutter\bin\flutter.bat' test
```

Result: `2586` tests passed, `1` skipped. No environment OOM occurred.

## Files

- `lib/app_router.dart`
- `lib/features/local_ai/application/audio_pipeline.dart`
- `lib/features/local_ai/data/fish_tts_client.dart`
- `lib/features/local_ai/presentation/llm_provider_settings_screen.dart`
- `lib/features/local_ai/presentation/local_chat_screen.dart`
- `lib/features/local_ai/presentation/new_conversation_screen.dart`
- `lib/features/local_ai/presentation/widgets/local_message_bubble.dart`
- `test/app_router_test.dart`
- `test/features/local_ai/application/audio_pipeline_test.dart`
- `test/features/local_ai/application/local_chat_controller_test.dart`
- `test/features/local_ai/data/fish_tts_client_test.dart`
- `test/features/local_ai/presentation/llm_provider_settings_screen_test.dart`
- `test/features/local_ai/presentation/local_chat_screen_test.dart`
- `test/features/local_ai/presentation/new_conversation_screen_test.dart`

## Security

- No key or raw provider response was added to chat state or UI.
- Fish invalid-request coverage explicitly rejects provider-body and secret
  content.
- Existing MiMo behavior and provider routing were not changed beyond the
  provider-neutral empty-audio copy.

## Concerns

- No live Fish credential was available, so real MP3 playback, all six models,
  and live 401/402/429/5xx behavior still require the manual smoke test noted by
  the final review.
- The full suite emits existing Drift duplicate-database warnings from tests
  that instantiate multiple in-memory database objects. They did not indicate
  test failures.

## Commits

- `c85f43adc55f830993bdee8732936c3c53aa936d` -
  `fix: complete fish tts review fixes`

This report is committed in a separate documentation-only follow-up commit so
the report can record the verified code commit.
