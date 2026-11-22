import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/domain/learning_models.dart';
import '../question_editor_screen.dart';

/// Result of the word editor sheet.
sealed class WordEditorResult {
  const WordEditorResult();
}

/// The user saved the edited word.
class WordEditorSaved extends WordEditorResult {
  const WordEditorSaved(this.word);

  final LearningWord word;
}

/// The user deleted the whole word.
class WordEditorDeleted extends WordEditorResult {
  const WordEditorDeleted();
}

/// The user confirmed a model re-review of this word.
class WordEditorReReviewRequested extends WordEditorResult {
  const WordEditorReReviewRequested(this.word);

  final LearningWord word;
}

/// The user closed the sheet without changing anything.
class WordEditorCancelled extends WordEditorResult {
  const WordEditorCancelled();
}

/// Bottom-sheet editor for one generated word.
///
/// Purely local: the sheet returns a result and the confirm screen applies it
/// to the draft through the controller. Question rows open the full-screen
/// [QuestionEditorScreen].
class WordEditorSheet extends StatefulWidget {
  const WordEditorSheet({
    super.key,
    required this.word,
    required this.sourceExcerpt,
  });

  final LearningWord word;

  /// Source chunk text this word was generated from; may be empty when the
  /// excerpt is unavailable.
  final String sourceExcerpt;

  /// Shows the editor and resolves with a [WordEditorResult].
  static Future<WordEditorResult> show(
    BuildContext context, {
    required LearningWord word,
    required String sourceExcerpt,
  }) {
    return showModalBottomSheet<WordEditorResult>(
      context: context,
      isScrollControlled: true,
      // Edits must never be lost to an accidental swipe or outside tap.
      isDismissible: false,
      enableDrag: false,
      builder: (_) => WordEditorSheet(word: word, sourceExcerpt: sourceExcerpt),
    ).then((result) => result ?? const WordEditorCancelled());
  }

  @override
  State<WordEditorSheet> createState() => _WordEditorSheetState();
}

class _WordEditorSheetState extends State<WordEditorSheet> {
  late final TextEditingController _headword;
  late final TextEditingController _senseKey;
  late final TextEditingController _reading;
  late final TextEditingController _partOfSpeech;
  late final List<TextEditingController> _definitions;
  late final List<_ExampleControllers> _examples;
  late final List<_FormControllers> _forms;
  late final List<LearningQuestion> _questions;
  bool _dirty = false;

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  /// Every text field - including ones created later - must report edits,
  /// or cancel could silently drop them.
  void _listenForEdits(TextEditingController controller) {
    controller.addListener(_markDirty);
  }

  @override
  void initState() {
    super.initState();
    final word = widget.word;
    _headword = TextEditingController(text: word.headword);
    _senseKey = TextEditingController(text: word.senseKey);
    _reading = TextEditingController(text: word.reading ?? '');
    _partOfSpeech = TextEditingController(text: word.partOfSpeech ?? '');
    _definitions = [
      for (final definition in word.definitions)
        TextEditingController(text: definition),
    ];
    _examples = [
      for (final example in word.examples)
        _ExampleControllers(
          text: example.text,
          translation: example.translation ?? '',
        ),
    ];
    _forms = [for (final form in word.forms) _FormControllers(form: form)];
    _questions = List.of(word.questions);
    for (final controller in [
      _headword,
      _senseKey,
      _reading,
      _partOfSpeech,
      ..._definitions,
      for (final example in _examples) ...[example.text, example.translation],
      for (final form in _forms) ...[form.key, form.text, form.label],
    ]) {
      _listenForEdits(controller);
    }
  }

  @override
  void dispose() {
    _headword.dispose();
    _senseKey.dispose();
    _reading.dispose();
    _partOfSpeech.dispose();
    for (final controller in _definitions) {
      controller.dispose();
    }
    for (final example in _examples) {
      example.dispose();
    }
    for (final form in _forms) {
      form.dispose();
    }
    super.dispose();
  }

  String? _trimmed(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  LearningWord get _currentWord {
    return LearningWord(
      id: widget.word.id,
      headword: _headword.text.trim(),
      reading: _trimmed(_reading),
      partOfSpeech: _trimmed(_partOfSpeech),
      definitions: [
        for (final controller in _definitions)
          if (controller.text.trim().isNotEmpty) controller.text.trim(),
      ],
      examples: [
        for (final example in _examples)
          if (example.text.text.trim().isNotEmpty)
            LearningExample(
              text: example.text.text.trim(),
              translation: _trimmed(example.translation),
            ),
      ],
      senseKey: _senseKey.text.trim(),
      forms: [
        for (final form in _forms)
          LearningForm(
            key: form.key.text.trim().isEmpty
                ? form.form.key
                : form.key.text.trim(),
            text: form.text.text.trim().isEmpty
                ? form.form.text
                : form.text.text.trim(),
            label: _trimmed(form.label),
          ),
      ],
      questions: List.of(_questions),
    );
  }

  void _save() {
    for (final form in _forms) {
      final oldKey = form.form.key;
      final newKey = form.key.text.trim().isEmpty
          ? oldKey
          : form.key.text.trim();
      if (newKey == oldKey) {
        continue;
      }
      for (var index = 0; index < _questions.length; index++) {
        if (_questions[index].formKey == oldKey) {
          _questions[index] = _withFormKey(_questions[index], newKey);
        }
      }
    }
    Navigator.of(context).pop(WordEditorSaved(_currentWord));
  }

  Future<void> _cancel() async {
    if (_dirty) {
      final discard = await _confirmDiscardEdits(context);
      if (!discard) {
        return;
      }
    }
    if (mounted) {
      Navigator.of(context).pop(const WordEditorCancelled());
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
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('放弃修改'),
          ),
        ],
      ),
    ).then((value) => value ?? false);
  }

  static LearningQuestion _withFormKey(
    LearningQuestion question,
    String formKey,
  ) {
    return LearningQuestion(
      id: question.id,
      wordId: question.wordId,
      type: question.type,
      stem: question.stem,
      options: question.options,
      answers: question.answers,
      explanation: question.explanation,
      caseSensitive: question.caseSensitive,
      formKey: formKey,
    );
  }

  Future<void> _deleteForm(_FormControllers form) async {
    if (form.form.key == 'base' || _forms.length <= 1) {
      return;
    }
    final key = form.form.key;
    final boundQuestions = _questions
        .where((question) => question.formKey == key)
        .length;
    if (boundQuestions > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('删除词形'),
          content: const Text('删除词形会同时删除关联题目'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('删除'),
            ),
          ],
        ),
      );
      if (confirmed != true) {
        return;
      }
    }
    setState(() {
      _forms.remove(form);
      form.dispose();
      _questions.removeWhere((question) => question.formKey == key);
      _dirty = true;
    });
  }

  void _deleteWord() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除词条'),
        content: const Text('删除词条会同时删除该词条的全部题目。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              Navigator.of(context).pop(const WordEditorDeleted());
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  Future<void> _reReview() async {
    // The re-review result replaces the word from the persisted draft, so
    // unsaved edits need the same dirty guard as closing the sheet.
    if (_dirty && !mounted) {
      return;
    }
    if (_dirty && !await _confirmDiscardEdits(context)) {
      return;
    }
    if (!mounted) {
      return;
    }
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重新校对此词条'),
        content: const Text('将再次调用模型校对该词条，可能产生费用。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              Navigator.of(context)
                  .pop(WordEditorReReviewRequested(_currentWord));
            },
            child: const Text('重新校对'),
          ),
        ],
      ),
    );
  }

  Future<void> _editQuestion(int index) async {
    final result = await QuestionEditorScreen.show(
      context,
      word: _currentWord,
      question: _questions[index],
    );
    switch (result) {
      case QuestionEditorSaved(:final question):
        setState(() {
          _questions[index] = question;
          _dirty = true;
        });
      case QuestionEditorDeleted():
        setState(() {
          _questions.removeAt(index);
          _dirty = true;
        });
      case QuestionEditorCancelled():
        break;
    }
  }

  Future<void> _addQuestion() async {
    final result = await QuestionEditorScreen.show(context, word: _currentWord);
    switch (result) {
      case QuestionEditorSaved(:final question):
        setState(() {
          _questions.add(question);
          _dirty = true;
        });
      case QuestionEditorDeleted():
      case QuestionEditorCancelled():
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final excerpt = widget.sourceExcerpt.trim();
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          return;
        }
        final navigator = Navigator.of(context);
        if (await _confirmDiscardEdits(context)) {
          navigator.pop(const WordEditorCancelled());
        }
      },
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.92,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '编辑词条',
                        style: AppType.headline.copyWith(color: tokens.ink),
                      ),
                    ),
                    IconButton(
                      key: const Key('re-review-word'),
                      tooltip: '重新校对此词条',
                      icon: const Icon(Icons.refresh),
                      onPressed: _reReview,
                    ),
                    IconButton(
                      key: const Key('delete-word'),
                      tooltip: '删除词条',
                      icon: Icon(Icons.delete_outline, color: tokens.red),
                      onPressed: _deleteWord,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    TextFormField(
                      key: const Key('word-headword-field'),
                      controller: _headword,
                      decoration: const InputDecoration(labelText: '单词'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextFormField(
                      key: const Key('word-sense-key-field'),
                      controller: _senseKey,
                      decoration: const InputDecoration(labelText: '义项标识'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextFormField(
                      key: const Key('word-reading-field'),
                      controller: _reading,
                      decoration: const InputDecoration(labelText: '读音'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextFormField(
                      key: const Key('word-part-of-speech-field'),
                      controller: _partOfSpeech,
                      decoration: const InputDecoration(labelText: '词性'),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _sectionLabel('释义'),
                    for (var index = 0; index < _definitions.length; index++)
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              key: Key('word-definition-field-$index'),
                              controller: _definitions[index],
                              decoration: const InputDecoration(
                                labelText: '释义',
                              ),
                            ),
                          ),
                          IconButton(
                            key: Key('delete-definition-$index'),
                            tooltip: '删除释义',
                            icon: const Icon(Icons.close),
                            onPressed: _definitions.length <= 1
                                ? null
                                : () => setState(() {
                                    _definitions.removeAt(index).dispose();
                                    _dirty = true;
                                  }),
                          ),
                        ],
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('add-definition'),
                        onPressed: () => setState(() {
                          final controller = TextEditingController();
                          _listenForEdits(controller);
                          _definitions.add(controller);
                          _dirty = true;
                        }),
                        icon: const Icon(Icons.add),
                        label: const Text('添加释义'),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _sectionLabel('例句'),
                    for (var index = 0; index < _examples.length; index++) ...[
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              children: [
                                TextFormField(
                                  key: Key('word-example-field-$index'),
                                  controller: _examples[index].text,
                                  decoration: const InputDecoration(
                                    labelText: '例句',
                                  ),
                                ),
                                TextFormField(
                                  key: Key(
                                    'word-example-translation-field-$index',
                                  ),
                                  controller: _examples[index].translation,
                                  decoration: const InputDecoration(
                                    labelText: '例句翻译',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            key: Key('delete-example-$index'),
                            tooltip: '删除例句',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _examples.removeAt(index).dispose();
                              _dirty = true;
                            }),
                          ),
                        ],
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('add-example'),
                        onPressed: () => setState(() {
                          final example = _ExampleControllers();
                          _listenForEdits(example.text);
                          _listenForEdits(example.translation);
                          _examples.add(example);
                          _dirty = true;
                        }),
                        icon: const Icon(Icons.add),
                        label: const Text('添加例句'),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _sectionLabel('词形'),
                    for (final form in _forms)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: TextFormField(
                                    key: Key('word-form-key-${form.form.key}'),
                                    controller: form.key,
                                    decoration: const InputDecoration(
                                      labelText: '词形 key',
                                    ),
                                  ),
                                ),
                                IconButton(
                                  key: Key('delete-form-${form.form.key}'),
                                  tooltip: '删除词形',
                                  icon: Icon(Icons.close, color: tokens.red),
                                  onPressed:
                                      form.form.key == 'base' ||
                                          _forms.length <= 1
                                      ? null
                                      : () => _deleteForm(form),
                                ),
                              ],
                            ),
                            TextFormField(
                              key: Key('word-form-text-${form.form.key}'),
                              controller: form.text,
                              decoration: const InputDecoration(
                                labelText: '词形文本',
                              ),
                            ),
                            TextFormField(
                              key: Key('word-form-label-${form.form.key}'),
                              controller: form.label,
                              decoration: const InputDecoration(
                                labelText: '词形标签（可选）',
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: AppSpacing.lg),
                    _sectionLabel('题目（${_questions.length}）'),
                    for (var index = 0; index < _questions.length; index++)
                      ListTile(
                        key: Key('word-question-$index'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          _questions[index].stem,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.body.copyWith(color: tokens.ink),
                        ),
                        subtitle: Text(
                          _questions[index].formKey == null
                              ? '一般题目'
                              : '词形 ${_questions[index].formKey}',
                          style: AppType.caption.copyWith(
                            color: tokens.inkSoft,
                          ),
                        ),
                        onTap: () => _editQuestion(index),
                        trailing: IconButton(
                          key: Key('delete-question-$index'),
                          tooltip: '删除题目',
                          icon: Icon(Icons.close, color: tokens.red),
                          onPressed: () => setState(() {
                            _questions.removeAt(index);
                            _dirty = true;
                          }),
                        ),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('add-question'),
                        onPressed: _addQuestion,
                        icon: const Icon(Icons.add),
                        label: const Text('添加题目'),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _sectionLabel('原文分段'),
                    const SizedBox(height: AppSpacing.xs),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color: tokens.paperMuted,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(color: tokens.line),
                      ),
                      child: Text(
                        excerpt.isEmpty ? '原文不可用' : excerpt,
                        style: AppType.body.copyWith(color: tokens.ink),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: tokens.paper,
                  border: Border(top: BorderSide(color: tokens.line)),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _cancel,
                            child: const Text('取消'),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: FilledButton(
                            onPressed: _save,
                            child: const Text('保存'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        style: AppType.label.copyWith(color: context.tokens.inkSoft),
      ),
    );
  }
}

class _ExampleControllers {
  _ExampleControllers({String text = '', String translation = ''})
    : text = TextEditingController(text: text),
      translation = TextEditingController(text: translation);

  final TextEditingController text;
  final TextEditingController translation;

  void dispose() {
    text.dispose();
    translation.dispose();
  }
}

class _FormControllers {
  _FormControllers({required this.form})
    : key = TextEditingController(text: form.key),
      text = TextEditingController(text: form.text),
      label = TextEditingController(text: form.label ?? '');

  final LearningForm form;
  final TextEditingController key;
  final TextEditingController text;
  final TextEditingController label;

  void dispose() {
    key.dispose();
    text.dispose();
    label.dispose();
  }
}
