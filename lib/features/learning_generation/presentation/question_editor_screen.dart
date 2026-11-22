import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../../core/theme.dart';
import '../../../core/ui/destructive_action.dart';
import '../../local_learning/domain/learning_models.dart';

/// Result of the full-screen question editor.
sealed class QuestionEditorResult {
  const QuestionEditorResult();
}

/// The user saved the edited (or newly created) question.
class QuestionEditorSaved extends QuestionEditorResult {
  const QuestionEditorSaved(this.question);

  final LearningQuestion question;
}

/// The user deleted an existing question.
class QuestionEditorDeleted extends QuestionEditorResult {
  const QuestionEditorDeleted();
}

/// The user left the editor without changing anything.
class QuestionEditorCancelled extends QuestionEditorResult {
  const QuestionEditorCancelled();
}

/// Full-screen editor for one question of [word].
///
/// When [question] is null a new question is created with a generated UUID;
/// the caller decides whether to keep it.
class QuestionEditorScreen extends StatefulWidget {
  const QuestionEditorScreen({
    super.key,
    required this.word,
    required this.question,
  });

  final LearningWord word;
  final LearningQuestion? question;

  /// Pushes the editor and resolves with the editor result.
  static Future<QuestionEditorResult> show(
    BuildContext context, {
    required LearningWord word,
    LearningQuestion? question,
  }) {
    return Navigator.of(context, rootNavigator: true)
        .push<QuestionEditorResult>(
          MaterialPageRoute(
            builder: (_) =>
                QuestionEditorScreen(word: word, question: question),
          ),
        )
        .then((result) => result ?? const QuestionEditorCancelled());
  }

  @override
  State<QuestionEditorScreen> createState() => _QuestionEditorScreenState();
}

class _QuestionEditorScreenState extends State<QuestionEditorScreen> {
  static const _typeLabels = <LearningQuestionType, String>{
    LearningQuestionType.choice: '选择题',
    LearningQuestionType.fillBlank: '填空题',
    LearningQuestionType.dictation: '听写',
  };

  late LearningQuestionType _type;
  late final TextEditingController _stem;
  late final TextEditingController _explanation;
  late final List<TextEditingController> _options;
  late final List<bool> _optionIsAnswer;
  late final TextEditingController _answers;
  bool _caseSensitive = false;
  String? _formKey;
  bool _dirty = false;

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  bool get _isChoice => _type == LearningQuestionType.choice;
  bool get _isNew => widget.question == null;

  @override
  void initState() {
    super.initState();
    final question = widget.question;
    _type = question?.type ?? LearningQuestionType.choice;
    _stem = TextEditingController(text: question?.stem ?? '');
    _explanation = TextEditingController(text: question?.explanation ?? '');
    final options =
        question?.options ??
        (_type == LearningQuestionType.choice
            ? const ['', '']
            : const <String>[]);
    _options = [
      for (final option in options) TextEditingController(text: option),
    ];
    final answers = question?.answers ?? const <String>[];
    _optionIsAnswer = [for (final option in options) answers.contains(option)];
    _answers = TextEditingController(text: answers.join('|'));
    _caseSensitive = question?.caseSensitive ?? false;
    _formKey = question?.formKey;
    for (final controller in [_stem, _explanation, ..._options, _answers]) {
      controller.addListener(_markDirty);
    }
  }

  @override
  void dispose() {
    _stem.dispose();
    _explanation.dispose();
    for (final controller in _options) {
      controller.dispose();
    }
    _answers.dispose();
    super.dispose();
  }

  void _changeType(LearningQuestionType? type) {
    if (type == null || type == _type) {
      return;
    }
    setState(() {
      _type = type;
      _dirty = true;
      if (_isChoice && _options.isEmpty) {
        _options.addAll([TextEditingController(), TextEditingController()]);
        _optionIsAnswer.addAll([false, false]);
      }
      if (!_isChoice) {
        _optionIsAnswer
          ..clear()
          ..addAll(_options.map((_) => false));
      }
    });
  }

  void _syncAnswerForEditedOption(int index, String text) {
    if (!_optionIsAnswer[index]) {
      return;
    }
    for (var other = 0; other < _optionIsAnswer.length; other++) {
      _optionIsAnswer[other] = other == index && text.trim().isNotEmpty;
    }
  }

  void _save() {
    final stem = _stem.text.trim();
    final explanation = _explanation.text.trim();
    final answers = _isChoice
        ? [
            for (var index = 0; index < _options.length; index++)
              if (_optionIsAnswer[index]) _options[index].text.trim(),
          ]
        : [
            for (final answer in _answers.text.split('|'))
              if (answer.trim().isNotEmpty) answer.trim(),
          ];
    final options = _isChoice
        ? [
            for (final controller in _options)
              if (controller.text.trim().isNotEmpty) controller.text.trim(),
          ]
        : const <String>[];
    Navigator.of(context, rootNavigator: true).pop(
      QuestionEditorSaved(
        LearningQuestion(
          id: widget.question?.id ?? const Uuid().v4(),
          wordId: widget.word.id,
          type: _type,
          stem: stem,
          answers: answers,
          options: options,
          explanation: explanation.isEmpty ? null : explanation,
          caseSensitive: _isChoice ? false : _caseSensitive,
          formKey: _formKey,
        ),
      ),
    );
  }

  void _delete() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除题目'),
        content: const Text('删除后该题不再出现在学习计划中。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () {
              Navigator.of(dialogContext).pop();
              Navigator.of(
                context,
                rootNavigator: true,
              ).pop(const QuestionEditorDeleted());
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  Future<void> _cancel() async {
    if (_dirty) {
      final discard = await _confirmDiscardEdits(context);
      if (!discard) {
        return;
      }
    }
    if (mounted) {
      Navigator.of(
        context,
        rootNavigator: true,
      ).pop(const QuestionEditorCancelled());
    }
  }

  /// Asks before losing unsaved edits; true means the user chose to discard.
  static Future<bool> _confirmDiscardEdits(BuildContext context) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('放弃未保存的修改？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('放弃修改'),
          ),
        ],
      ),
    ).then((value) => value ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        final navigator = Navigator.of(context, rootNavigator: true);
        if (await _confirmDiscardEdits(context)) {
          navigator.pop(const QuestionEditorCancelled());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_isNew ? '新增题目' : '编辑题目'),
          actions: [
            TextButton(onPressed: _cancel, child: const Text('取消')),
            TextButton(onPressed: _save, child: const Text('保存题目')),
          ],
        ),
        body: ListView(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg + MediaQuery.viewPaddingOf(context).bottom,
          ),
          children: [
            DropdownButtonFormField<LearningQuestionType>(
              key: const Key('question-type-field'),
              initialValue: _type,
              decoration: const InputDecoration(labelText: '题目类型'),
              items: [
                for (final entry in _typeLabels.entries)
                  DropdownMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              onChanged: _changeType,
            ),
            const SizedBox(height: AppSpacing.md),
            TextFormField(
              key: const Key('question-stem-field'),
              controller: _stem,
              decoration: const InputDecoration(labelText: '题干'),
              maxLines: 2,
            ),
            if (_isChoice) ...[
              const SizedBox(height: AppSpacing.md),
              Text('选项', style: AppType.label.copyWith(color: tokens.inkSoft)),
              for (var index = 0; index < _options.length; index++)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Checkbox(
                      key: Key('question-option-checkbox-$index'),
                      value: _optionIsAnswer[index],
                      onChanged: (checked) => setState(() {
                        // A choice question has exactly one answer.
                        for (
                          var other = 0;
                          other < _optionIsAnswer.length;
                          other++
                        ) {
                          _optionIsAnswer[other] =
                              other == index && (checked ?? false);
                        }
                        _dirty = true;
                      }),
                    ),
                    Expanded(
                      child: TextFormField(
                        key: Key('question-option-field-$index'),
                        controller: _options[index],
                        decoration: InputDecoration(
                          labelText: '选项 ${index + 1}',
                        ),
                        onChanged: (text) =>
                            _syncAnswerForEditedOption(index, text),
                      ),
                    ),
                    IconButton(
                      key: Key('delete-option-$index'),
                      tooltip: '删除选项',
                      icon: const Icon(Icons.close),
                      onPressed: _options.length <= 2
                          ? null
                          : () => setState(() {
                              _options.removeAt(index).dispose();
                              _optionIsAnswer.removeAt(index);
                              _dirty = true;
                            }),
                    ),
                  ],
                ),
              TextButton.icon(
                key: const Key('add-option'),
                onPressed: _options.length >= 8
                    ? null
                    : () => setState(() {
                        _options.add(TextEditingController());
                        _optionIsAnswer.add(false);
                        _dirty = true;
                      }),
                icon: const Icon(Icons.add),
                label: const Text('添加选项'),
              ),
            ] else ...[
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('question-answers-field'),
                controller: _answers,
                decoration: const InputDecoration(labelText: '答案（多个用 | 分隔）'),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            TextFormField(
              key: const Key('question-explanation-field'),
              controller: _explanation,
              decoration: const InputDecoration(labelText: '解析'),
              maxLines: 2,
            ),
            SwitchListTile(
              key: const Key('question-case-sensitive-switch'),
              title: const Text('区分大小写'),
              value: _caseSensitive,
              onChanged: _isChoice
                  ? null
                  : (value) => setState(() {
                      _caseSensitive = value;
                      _dirty = true;
                    }),
            ),
            DropdownButtonFormField<String?>(
              key: const Key('question-form-key-field'),
              initialValue: _formKey,
              decoration: const InputDecoration(labelText: '关联词形'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('一般题目'),
                ),
                for (final form in widget.word.forms)
                  DropdownMenuItem<String?>(
                    value: form.key,
                    child: Text('${form.key} · ${form.text}'),
                  ),
              ],
              onChanged: (value) => setState(() {
                _formKey = value;
                _dirty = true;
              }),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (!_isNew)
              OutlinedButton(
                key: const Key('delete-question'),
                onPressed: _delete,
                style: OutlinedButton.styleFrom(
                  foregroundColor: tokens.redText,
                ),
                child: const Text('删除题目'),
              ),
          ],
        ),
      ),
    );
  }
}
