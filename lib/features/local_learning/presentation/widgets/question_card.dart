import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../../../core/ui/pills.dart';
import '../../domain/english_meaning_choice.dart';
import '../../domain/learning_models.dart';

/// The prompt side of the local study flow.
///
/// Before confirming, it renders the locally loaded word. During answering it
/// renders only the question so word details cannot give the answer away. There
/// is no request state, request id, or version-retirement branch because this
/// card never represents a server resource.
class QuestionCard extends StatelessWidget {
  const QuestionCard({
    super.key,
    required this.word,
    this.question,
    this.onPlayAudio,
    this.onRegenerateAudio,
    this.audioBusy = false,
    this.audioRegenerating = false,
    this.audioMessage,
  });

  final CanonicalWord word;
  final LearningQuestion? question;

  /// When non-null the card shows a replay button; the screen passes it only
  /// for the word card and dictation questions.
  final VoidCallback? onPlayAudio;

  /// Regenerates the current pronunciation instead of reusing cached audio.
  final VoidCallback? onRegenerateAudio;

  /// True while MiMo is generating or starting the current pronunciation.
  final bool audioBusy;

  /// True when the current request is explicitly replacing cached audio.
  final bool audioRegenerating;

  /// Safe, user-facing pronunciation failure copy.
  final String? audioMessage;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final question = this.question;
    if (question != null) {
      return AppCard(
        key: const Key('study-question-card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Pill(
              label: switch (question) {
                EnglishMeaningChoice() => '看中文选英文',
                _ => switch (question.type) {
                  LearningQuestionType.choice => '选择题',
                  LearningQuestionType.dictation => '默写',
                  LearningQuestionType.fillBlank => '文本题',
                },
              },
              color: tokens.primary,
              dense: true,
            ),
            const SizedBox(height: AppSpacing.lg),
            if (question.type == LearningQuestionType.dictation) ...[
              Text(
                '请默写单词原型',
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.md),
              if (word.partOfSpeech != null)
                Text(
                  word.partOfSpeech!,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              for (final definition in word.definitions)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    definition,
                    style: AppType.body.copyWith(color: tokens.ink),
                  ),
                ),
              if (onPlayAudio != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.md),
                  child: _PronunciationControl(
                    onPlayAudio: onPlayAudio!,
                    onRegenerateAudio: onRegenerateAudio,
                    busy: audioBusy,
                    regenerating: audioRegenerating,
                    message: audioMessage,
                  ),
                ),
            ],
            if (question.type != LearningQuestionType.dictation)
              Text(
                question.stem,
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
          ],
        ),
      );
    }

    return AppCard(
      key: const Key('study-word-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      word.headword,
                      style: AppType.display.copyWith(color: tokens.ink),
                    ),
                    if (word.reading != null || word.partOfSpeech != null) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        [
                          if (word.reading != null) word.reading!,
                          if (word.partOfSpeech != null) word.partOfSpeech!,
                        ].join(' · '),
                        style: AppType.caption.copyWith(color: tokens.inkSoft),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (word.definitions.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            for (final definition in word.definitions)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  definition,
                  style: AppType.body.copyWith(color: tokens.ink),
                ),
              ),
          ],
          if (word.examples.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            for (final example in word.examples.take(2))
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      example.text,
                      style: AppType.body.copyWith(color: tokens.inkSoft),
                    ),
                    if (example.translation != null)
                      Text(
                        example.translation!,
                        style: AppType.caption.copyWith(color: tokens.inkSoft),
                      ),
                  ],
                ),
              ),
          ],
          if (onPlayAudio != null) ...[
            _PronunciationControl(
              onPlayAudio: onPlayAudio!,
              onRegenerateAudio: onRegenerateAudio,
              busy: audioBusy,
              regenerating: audioRegenerating,
              message: audioMessage,
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Text(
            '记住后点击“记住了”，开始默写。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _PronunciationControl extends StatelessWidget {
  const _PronunciationControl({
    required this.onPlayAudio,
    required this.onRegenerateAudio,
    required this.busy,
    required this.regenerating,
    required this.message,
  });

  final VoidCallback onPlayAudio;
  final VoidCallback? onRegenerateAudio;
  final bool busy;
  final bool regenerating;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final generating = busy && !regenerating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            OutlinedButton.icon(
              key: const Key('study-play-audio'),
              onPressed: busy ? null : onPlayAudio,
              icon: generating
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      message == null
                          ? Icons.volume_up_outlined
                          : Icons.replay_outlined,
                      size: 18,
                    ),
              label: Text(
                generating
                    ? '正在生成发音…'
                    : message == null
                    ? '重听发音'
                    : '重试发音',
              ),
            ),
            if (onRegenerateAudio != null)
              TextButton.icon(
                key: const Key('study-regenerate-audio'),
                onPressed: busy ? null : onRegenerateAudio,
                icon: regenerating
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_outlined, size: 18),
                label: Text(regenerating ? '正在重新生成…' : '重新生成发音'),
              ),
          ],
        ),
        if (message != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            message!,
            key: const Key('study-audio-message'),
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
      ],
    );
  }
}
