import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme.dart';
import '../../../local_learning/application/local_learning_providers.dart';
import '../../../local_learning/domain/learning_models.dart';
import '../../application/local_ai_home_controller.dart';

/// Lets a parent own the single start action while the form owns its draft.
class StructuredChatFormController extends ChangeNotifier {
  _StructuredChatFormState? _state;
  bool _canStart = false;

  bool get canStart => _canStart;

  void submit() => _state?._submitIfReady();

  void _attach(_StructuredChatFormState state) {
    _state = state;
  }

  void _detach(_StructuredChatFormState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }

  void _setCanStart(bool value) {
    if (_canStart == value) {
      return;
    }
    _canStart = value;
    notifyListeners();
  }
}

/// Learning-backed form: language → level → optional topic.
///
/// Options come from the canonical learning library. Selections that become
/// stale while options reload fall back to the first valid value, and the
/// start button stays disabled while the language list is empty or loading.
class StructuredChatForm extends ConsumerStatefulWidget {
  const StructuredChatForm({
    super.key,
    required this.onStart,
    this.controller,
    this.showSubmitButton = true,
  });

  final ValueChanged<StructuredChatDraft> onStart;
  final StructuredChatFormController? controller;
  final bool showSubmitButton;

  @override
  ConsumerState<StructuredChatForm> createState() => _StructuredChatFormState();
}

class _StructuredChatFormState extends ConsumerState<StructuredChatForm> {
  static const _levels = <String>['A1', 'A2', 'B1', 'B2', 'C1'];

  final TextEditingController _topic = TextEditingController();
  String? _languageCode;
  bool _languageTouched = false;
  String _level = 'A1';
  bool _canStart = false;

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
  }

  @override
  void didUpdateWidget(covariant StructuredChatForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _topic.dispose();
    super.dispose();
  }

  T? _resolve<T>(List<T> options, T? selected) {
    if (selected != null && options.contains(selected)) {
      return selected;
    }
    return options.isEmpty ? null : options.first;
  }

  @override
  Widget build(BuildContext context) {
    final languagesAsync = ref.watch(learningStructuredChatLanguagesProvider);
    final languages = languagesAsync.valueOrNull ?? const <LearningLanguage>[];
    final plan = ref.watch(learningCurrentPlanProvider).valueOrNull;
    final codes = [for (final language in languages) language.code];
    final languageCode = _effectiveValue(
      options: codes,
      touched: _languageTouched,
      draft: _languageCode,
      planValue: plan?.languageCode,
    );
    final loading = languagesAsync.isLoading;
    final canStart = languageCode != null && !loading;
    _canStart = canStart;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.controller?._setCanStart(canStart);
      }
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _selector<String>(
          fieldKey: const Key('structured-language'),
          label: '语言',
          value: languageCode,
          hint: languageCode == null ? '加载中…' : null,
          items: [
            for (final language in languages)
              DropdownMenuItem(
                value: language.code,
                child: Text(language.name),
              ),
          ],
          onChanged: languages.isEmpty
              ? null
              : (code) => setState(() {
                  _languageCode = code;
                  _languageTouched = true;
                }),
        ),
        const SizedBox(height: AppSpacing.sm),
        _selector<String>(
          fieldKey: const Key('structured-level'),
          label: '水平',
          value: _resolve(_levels, _level),
          items: [
            for (final level in _levels)
              DropdownMenuItem(value: level, child: Text(level)),
          ],
          onChanged: (value) {
            if (value != null) {
              setState(() => _level = value);
            }
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        TextField(
          key: const Key('structured-topic'),
          controller: _topic,
          decoration: const InputDecoration(
            labelText: '话题（可选）',
            hintText: '例如：在咖啡店点单',
          ),
        ),
        if (widget.showSubmitButton) ...[
          const SizedBox(height: AppSpacing.md),
          FilledButton(
            key: const Key('start-structured-chat'),
            onPressed: canStart ? _submit : null,
            child: const Text('开始结构化对话'),
          ),
        ],
      ],
    );
  }

  void _submitIfReady() {
    if (_canStart) {
      _submit();
    }
  }

  T? _effectiveValue<T>({
    required List<T> options,
    required bool touched,
    required T? draft,
    required T? planValue,
  }) {
    if (!touched && planValue != null && options.contains(planValue)) {
      return planValue;
    }
    return _resolve(options, draft);
  }

  void _submit() {
    final languages =
        ref.read(learningStructuredChatLanguagesProvider).valueOrNull ??
        const <LearningLanguage>[];
    // Resolve the effective selections exactly like build() so the plan
    // default and the auto-selected fallback work without touching the
    // dropdowns.
    final plan = ref.read(learningCurrentPlanProvider).valueOrNull;
    final languageCode = _effectiveValue(
      options: [for (final language in languages) language.code],
      touched: _languageTouched,
      draft: _languageCode,
      planValue: plan?.languageCode,
    );
    LearningLanguage? selected;
    for (final language in languages) {
      if (language.code == languageCode) {
        selected = language;
        break;
      }
    }
    if (selected == null) {
      return;
    }
    widget.onStart(
      StructuredChatDraft(
        languageCode: selected.code,
        languageName: selected.name,
        level: _level,
        topic: _topic.text,
      ),
    );
  }

  Widget _selector<T>({
    required Key fieldKey,
    required String label,
    required T? value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?>? onChanged,
    String? hint,
  }) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label, enabled: onChanged != null),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          key: fieldKey,
          value: value,
          hint: hint == null ? null : Text(hint),
          isDense: true,
          isExpanded: true,
          items: items,
          onChanged: onChanged,
        ),
      ),
    );
  }
}
