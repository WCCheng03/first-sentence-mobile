import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/learning_models.dart';
import '../../domain/question_grading.dart';

/// The local answer surface for choice and text questions.
///
/// Every submission is graded by the local controller. A wrong answer is kept on
/// screen with the local reference answer until the learner chooses to continue.
class AnswerCard extends StatefulWidget {
  const AnswerCard({
    super.key,
    required this.question,
    required this.enabled,
    required this.wrongAnswer,
    required this.attemptId,
    this.referenceAnswer,
    this.explanation,
    this.selectedOptionIndex,
    this.wrongOptionDefinition,
    required this.onChoice,
    required this.onText,
    required this.onContinue,
    this.random,
  });

  final LearningQuestion question;
  final bool enabled;
  final bool wrongAnswer;

  /// Identity of the latest answer attempt, or null before one is submitted.
  final String? attemptId;
  final String? referenceAnswer;
  final String? explanation;

  /// Canonical index of the submitted choice option, used in wrong-answer
  /// feedback independently of the display order.
  final int? selectedOptionIndex;
  final String? wrongOptionDefinition;
  final ValueChanged<int> onChoice;
  final ValueChanged<String> onText;
  final Future<void> Function() onContinue;

  /// Optional randomness source for deterministic option-order tests.
  final Random? random;

  @override
  State<AnswerCard> createState() => _AnswerCardState();
}

class _AnswerCardState extends State<AnswerCard> {
  final _answer = TextEditingController();
  int? _selectedIndex;
  bool _submitted = false;
  bool _continuing = false;
  late final Random _random;
  late List<int> _optionOrder;
  bool get _isChoice =>
      widget.question.type == LearningQuestionType.choice &&
      widget.question.options.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _random = widget.random ?? Random();
    _optionOrder = _newOptionOrder();
  }

  @override
  void didUpdateWidget(covariant AnswerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final questionChanged =
        oldWidget.question.id != widget.question.id ||
        !listEquals(oldWidget.question.options, widget.question.options);
    if (questionChanged) {
      _optionOrder = _newOptionOrder();
    }
    if (questionChanged ||
        oldWidget.attemptId != widget.attemptId ||
        oldWidget.wrongAnswer != widget.wrongAnswer) {
      _selectedIndex = null;
      _submitted = false;
      _continuing = false;
      _answer.clear();
    }
  }

  List<int> _newOptionOrder() {
    return List<int>.generate(widget.question.options.length, (index) => index)
      ..shuffle(_random);
  }

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  Future<void> _continue() async {
    if (_continuing) return;
    setState(() => _continuing = true);
    try {
      await widget.onContinue();
    } finally {
      if (mounted) {
        setState(() => _continuing = false);
      }
    }
  }

  void _submit() {
    if (!widget.enabled || widget.wrongAnswer || _submitted) {
      return;
    }
    if (_isChoice) {
      final selected = _selectedIndex;
      if (selected == null) {
        _say('请先选择一个答案');
        return;
      }
      setState(() => _submitted = true);
      widget.onChoice(selected);
      return;
    }
    final text = _answer.text.trim();
    if (text.isEmpty) {
      _say('请先写下你的答案');
      return;
    }
    setState(() => _submitted = true);
    widget.onText(text);
  }

  void _say(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _choiceOption(AppTokens tokens, int displayIndex) {
    final canonicalIndex = _optionOrder[displayIndex];
    final optionText = widget.question.options[canonicalIndex];
    final selectedIndex = widget.wrongAnswer
        ? widget.selectedOptionIndex
        : _selectedIndex;
    final isSelected = selectedIndex == canonicalIndex;
    final referenceAnswer = widget.referenceAnswer;
    final isCorrect =
        widget.wrongAnswer &&
        referenceAnswer != null &&
        normalizeTextAnswer(
              optionText,
              caseSensitive: widget.question.caseSensitive,
            ) ==
            normalizeTextAnswer(
              referenceAnswer,
              caseSensitive: widget.question.caseSensitive,
            );
    final isWrongSelected =
        widget.wrongAnswer &&
        !isCorrect &&
        widget.selectedOptionIndex == canonicalIndex;
    final optionWords = widget.question.optionWords;
    final word = canonicalIndex < optionWords.length
        ? optionWords[canonicalIndex].trim()
        : '';
    final definition = widget.wrongOptionDefinition;
    final detail = definition == null ? word : '释义 · $definition';
    final showDetail = isWrongSelected && detail.isNotEmpty;

    final Color backgroundColor;
    final Color borderColor;
    final Color iconColor;
    final IconData icon;
    if (isCorrect) {
      backgroundColor = Color.alphaBlend(
        tokens.green.withValues(alpha: 0.12),
        tokens.paper,
      );
      borderColor = tokens.green;
      icon = Icons.radio_button_checked;
      iconColor = tokens.green;
    } else if (isWrongSelected) {
      backgroundColor = Color.alphaBlend(
        tokens.red.withValues(alpha: 0.12),
        tokens.paper,
      );
      borderColor = tokens.red;
      icon = Icons.radio_button_checked;
      iconColor = tokens.red;
    } else if (isSelected) {
      backgroundColor = tokens.primary.withValues(alpha: 0.12);
      borderColor = tokens.primary;
      icon = Icons.radio_button_checked;
      iconColor = tokens.primary;
    } else {
      backgroundColor = tokens.paper;
      borderColor = tokens.line;
      icon = Icons.radio_button_off;
      iconColor = tokens.inkSoft;
    }

    final label = isCorrect
        ? '$optionText，正确答案'
        : isWrongSelected
        ? '$optionText，你的选择'
              '${showDetail ? (definition == null ? '，对应 $word' : '，释义 $definition') : ''}'
        : optionText;
    final enabled = widget.enabled && !widget.wrongAnswer;
    final onTap = enabled
        ? () => setState(() => _selectedIndex = canonicalIndex)
        : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Semantics(
        button: true,
        selected: isSelected,
        inMutuallyExclusiveGroup: true,
        label: label,
        enabled: enabled,
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          key: Key('choice-option-$displayIndex'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: backgroundColor,
              border: Border.all(color: borderColor),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Row(
              children: [
                Icon(icon, color: iconColor),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        optionText,
                        style: AppType.body.copyWith(color: tokens.ink),
                      ),
                      if (showDetail)
                        Text(
                          detail,
                          key: Key('choice-option-word-$displayIndex'),
                          style: AppType.caption.copyWith(
                            color: tokens.redText,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isChoice)
          Semantics(
            container: true,
            label: '选择答案',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (
                  var displayIndex = 0;
                  displayIndex < _optionOrder.length;
                  displayIndex++
                )
                  _choiceOption(tokens, displayIndex),
              ],
            ),
          )
        else
          TextField(
            key: const Key('text-answer'),
            controller: _answer,
            enabled: widget.enabled && !widget.wrongAnswer,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: '你的答案',
              hintText: '输入后提交',
            ),
            onSubmitted: (_) => _submit(),
          ),
        if (widget.wrongAnswer) ...[
          const SizedBox(height: AppSpacing.sm),
          AppCard(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.cancel_outlined, color: tokens.red),
                    const SizedBox(width: AppSpacing.sm),
                    Text(
                      '回答错误',
                      style: AppType.headline.copyWith(color: tokens.redText),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  '参考答案',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  widget.referenceAnswer ?? '—',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                if (widget.explanation != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    widget.explanation!,
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                FilledButton.tonal(
                  key: const Key('continue-after-answer'),
                  onPressed: _continuing ? null : _continue,
                  child: const Text('继续'),
                ),
              ],
            ),
          ),
        ] else ...[
          const SizedBox(height: AppSpacing.md),
          FilledButton(
            key: const Key('submit-answer'),
            onPressed: widget.enabled ? _submit : null,
            child: Text(_submitted ? '正在判分…' : '提交答案'),
          ),
        ],
      ],
    );
  }
}
