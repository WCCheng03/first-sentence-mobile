# Follow-up Fix Wave Report

Base: `8284dc61a25d3cbfa3e0c0cbcf6f76dd11ccd2c2`
Branch: `codex/ai-learning-generation-resilience`
Commit subject: `fix: repair residual generation resilience findings`

## Summary

All authorized residual findings A-K were fixed. Each behavioral finding has a
regression test that was observed failing before the production change and
passing after it. The wave preserves additive snapshot compatibility: the only
new persisted field is `GenerationFailure.callCategory`, with a null default
for legacy snapshots. `LearningContentFile` schema 4, the database schema, and
the task snapshot version are unchanged. No dependencies were added.

## Findings Addressed

### CRITICAL A - skipped first extraction anchors English

`_skipExtractionChunk` no longer synthesizes an English `LearningLanguage`.
When no language is fixed it stores a neutral empty language and records the
chunk as a skipped extraction. Language anchoring now skips those chunks and
accepts a real completed extraction anchor, including a legacy reviewed draft
with words. A later successful extraction can establish the anchor only when
chunk 0 was skipped; chunk 0's previous own-call behavior is unchanged.

Regression: `skipped first extraction does not anchor later chunks to English`
runs the real scheduler with chunk 0's extraction ladder exhausted, French
extractions in chunks 1 and 2, and verifies that no `en` language is passed to
later generation and that the skipped checkpoint holds no English language.

### IMPORTANT B - stale questions after core identity change

Manual re-review now leaves the original word completely unchanged when
question regeneration fails after the core's headword, sense, or forms changed.
It no longer combines a corrected identity with old questions.

Regression: `failed questions after core identity change leaves the original
word unchanged` drives `WordReReviewService` with a changed core and three
failed question-correction attempts; the returned word keeps the original
headword and senseKey and reports `correctionFormatFailure`.

### IMPORTANT C - live structured-mode cache sync

`_refreshSnapshotFromStore` now copies persisted `structuredOutputModes` into
the foreground cache on every valid live refresh, not only bootstrap. The cache
is exposed as an optional `StructuredLlmClient.completeStructured` parameter.
`DefaultLlmClient`, `PinnedStructuredLlmClient`, and all fakes implement it, and
the generator passes the task cache through the interface for every client.

Regressions: `component calls pass the task cache through StructuredLlmClient`
proves interface-level delivery to a generic client. `live runner completion
hydrates the foreground mode cache before re-review` drives the real controller
phase/finalization path after a background snapshot is persisted and verifies
the stored mode is already cached.

### IMPORTANT D - review-correction one-cycle budget

`recoverWordComponent` now honors `allowFreshRetry: false` after a failed
targeted repair as well as after an initial format failure. A review correction
therefore performs exactly one correction call and never follows a failed
repair with a fresh retry.

Regression: the new `word_component_recovery_test.dart` test
`allowFreshRetry false stops after failed targeted repair` observes exactly one
repair attempt and no fresh retry.

### IMPORTANT E - review-correction network budget

Diagnostic category and network-budget component are now separate. Review
correction calls still count as `wordReviewCorrection`, while `_StageFailure`
carries an explicit network category (`wordCoreRepair` or the appropriate
question category). That category is persisted on `GenerationFailure`, and
pre-send retries charge the core or questions component counter instead of the
generic review component.

Regressions: `core correction pre-send retry charges the core component` and
`question correction pre-send retry charges the questions component` run the
real scheduler through retry scheduling and assert both the component counter
and the unchanged review-correction diagnostic count.

### IMPORTANT F - malformed retry/failure metadata

`nextAutoRetryAt` decoding is now type-checked through a shared helper at
progress, chunk-checkpoint, and word-checkpoint levels. Word `failure` uses the
same tolerant failure decoder as chunk failures. A malformed field is dropped
without making the snapshot unreadable.

Regression: `malformed retry metadata drops only the invalid fields` combines a
bad failure object, an invalid timestamp string, and a non-string timestamp in
one snapshot, then verifies the completed word survives and the component retry
count is preserved.

### IMPORTANT G - reviewUnavailable overcount

A valid second `fixable` review no longer sets the `reviewUnavailable` word flag
or its diagnostic path. Only missing or format-invalid review responses do.

Regression: `valid second fixable review is not counted as unavailable`
verifies a corrected completed word with two valid review calls stays available.

### IMPORTANT H - chunk-only skip visibility and action

`GeneratedPackSummary` now accepts `skippedChunkCount`, shows a safe
`已跳过 N 段` line, and shows the gap banner when only chunks were skipped. The
existing backfill action now works for word-only, chunk-only, and mixed gaps.
The exact word copy `已跳过 N 个词` is unchanged.

Regressions: summary tests cover chunk-only text/actions, mixed counts, and
sub-320px stacking. The confirmation-screen test
`chunk-only gaps expose the summary and backfill action` proves the real action
opens the cost confirmation.

### IMPORTANT I - retry UI truth

`GenerationChunkCheckpoint.pendingNetworkAutoRetriesUsed` now resolves the
failed word's persisted failure call category to the matching component counter
and falls back to legacy counters when no category is present. Both the retry
token and the controller phase event consume this getter.

Regression: `retry token reads the component retry budget` shows `自动重试
1/1` from `componentNetworkAutoRetriesUsed[core]` while the legacy counter stays
zero.

### MINOR J - generated prompt documentation

The prompt-doc generator source now numbers the flow continuously, references
step 6 for manual re-review, names `extractWordsOnce()` on the scheduler path,
and distinguishes extraction segment skips from word-component skips. The
provider ladder and partial question-salvage descriptions remain accurate.
`docs/ai-learning-material-prompts.md` was regenerated from the source.

### MINOR K - deferred UI hardening

Skipped headwords use one line with ellipsis. The skipped-sheet reason finder
in the confirmation test is now scoped and exact. The resilient E2E fake asserts
that extraction, core, question, and review schemas were actually requested.

## Verification

- Focused regression suite across recovery, re-review, generator, controller,
  scheduler, models, UI, background flow, and structured-client tests: all
  passed (351 tests in the combined reporter output).
- `flutter analyze`: no issues.
- `flutter test`: 2418 passed, 1 skipped.
- Known Drift multiple-database debug warnings remain in the full suite and are
  the accepted baseline. No SQLite timeout occurred in this wave.
- The prompt document was regenerated with
  `dart run tool/generate_learning_material_prompts.dart`.

## Concerns

- The review-correction network category is persisted additively. Old snapshots
  have no `callCategory`, so the UI and scheduler keep their legacy counters
  until the affected component reruns.
- A skipped extraction now carries an empty language when no user language was
  selected. It has no words and is excluded from the generated pack's learnable
  content; the next real extraction establishes the task language.
- Concurrent later chunks can each see no anchor until the first successful
  extraction completes. The scheduler's deterministic anchor point is after the
  first chunk or the first real later extraction; no English fallback exists.
- No live provider was used. The tests cover local producer paths and fakes,
  not real provider billing behavior.

## Follow-up Re-review Fix - Issue H

Base for this append: `fe26a57afdffa20fade6b82310cd006b1ae76062`

### Root Cause

Explicit backfill called `resetSkippedUnits`, but `_resetSkippedCheckpoint`
cleared only the reviewed draft. A skipped chunk retained the synthetic empty
`WordExtraction`, so `_ensureExtraction` returned immediately and the retry
never reached a generator call. The confirmation dialog also formatted only
`skippedWords`, producing a misleading zero-word count for chunk-only gaps.

### Repair

- `_resetSkippedCheckpoint` now clears `extraction` and chunk word states only
  for chunks listed in `skippedChunks`. Word-only and completed chunks keep
  their extraction and completed states, and cumulative counters are unchanged.
- The backfill confirmation builds a localized target summary from nonzero
  word and chunk counts: word-only stays `N 个词`, chunk-only says `N 段`, and
  mixed gaps say `N 个词和 N 段`. No zero-word count is shown for chunk-only
  gaps. Existing summary keys and the backfill action key are unchanged.
- The real controller/model reset, confirmation widget, and end-to-end
  generation flow are covered by regressions.

### Regressions

- `resetting a chunk-only gap clears the synthetic extraction` distinguishes
  completed, word-only, and chunk-only checkpoints at the model level.
- `retrySkippedWords clears synthetic chunk-only extraction` drives the real
  task controller entry point and preserves the completed chunk.
- `chunk-only gaps expose the summary and backfill action` verifies the dialog
  reports `1 段` and does not report `0 个词`; word-only copy remains explicit.
- `chunk-only backfill reruns extraction and generates a word` starts from a
  ready task with a chunk-only gap, taps the real backfill path through the
  controller and in-process runner, and proves the extraction schema is called
  again, the stored synthetic extraction is replaced by `word1`, and the new
  ready draft contains both `word0` and `word1`.

### Verification

- Focused reset/confirmation/flow/scheduler suite: all passed (231 tests).
- `flutter analyze`: no issues.
- `flutter test`: 2421 passed, 1 skipped; zero failures. Known Drift debug
  warnings are the accepted baseline. No SQLite timeout occurred.

### Remaining Concern

- Chunk-only backfill now performs a fresh extraction call and can incur a
  model cost, which the confirmation dialog states explicitly.
