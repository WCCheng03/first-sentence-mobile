import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';

/// Shared page intro for config import/export screens.
class TransferPageIntro extends StatelessWidget {
  const TransferPageIntro({
    super.key,
    required this.title,
    required this.description,
  });

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppType.title.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.xs),
        Text(description, style: AppType.body.copyWith(color: tokens.inkSoft)),
      ],
    );
  }
}

/// Shared full/custom selector used by both transfer formats.
class TransferScopeSelector extends StatelessWidget {
  const TransferScopeSelector({
    super.key,
    required this.keyValue,
    required this.partial,
    required this.onChanged,
    this.fullLabel = '全量',
    this.partialLabel = '部分',
  });

  final String keyValue;
  final bool partial;
  final ValueChanged<bool>? onChanged;
  final String fullLabel;
  final String partialLabel;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: Key(keyValue),
      child: Row(
        children: [
          Expanded(
            child: SegmentedButton<bool>(
              segments: [
                ButtonSegment(value: false, label: Text(fullLabel)),
                ButtonSegment(value: true, label: Text(partialLabel)),
              ],
              selected: {partial},
              onSelectionChanged: onChanged == null
                  ? null
                  : (selection) => onChanged!(selection.first),
            ),
          ),
        ],
      ),
    );
  }
}

/// Dense category row with optional inline details.
class TransferCategoryRow extends StatelessWidget {
  const TransferCategoryRow({
    super.key,
    required this.title,
    this.description,
    required this.value,
    required this.onChanged,
    this.controlKey,
    this.details,
    this.expanded = false,
    this.expandKey,
    this.onExpansionChanged,
  });

  final String title;
  final String? description;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Key? controlKey;
  final Widget? details;
  final bool expanded;
  final Key? expandKey;
  final VoidCallback? onExpansionChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final expandable = details != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          visualDensity: VisualDensity.compact,
          minVerticalPadding: AppSpacing.sm,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          leading: Checkbox(
            key: controlKey,
            value: value,
            onChanged: onChanged == null
                ? null
                : (next) => onChanged!(next ?? false),
          ),
          title: Text(
            title,
            style: AppType.body.copyWith(
              color: onChanged == null ? tokens.inkSoft : tokens.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: description == null
              ? null
              : Text(
                  description!,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
          trailing: expandable
              ? IconButton(
                  key: expandKey,
                  tooltip: expanded ? '收起$title设置' : '展开$title设置',
                  onPressed: onExpansionChanged,
                  icon: Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                  ),
                )
              : null,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: expanded && expandable
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xl,
                    0,
                    AppSpacing.md,
                    AppSpacing.md,
                  ),
                  child: details,
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// Shared preview presentation for picked JSON and SQLite files.
class TransferPreviewCard extends StatelessWidget {
  const TransferPreviewCard({
    super.key,
    required this.title,
    required this.fileName,
    required this.metaLines,
    required this.sections,
  });

  final String title;
  final String fileName;
  final List<String> metaLines;
  final List<String> sections;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                fileName,
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.xs),
              for (final line in metaLines)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Text(
                    line,
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                ),
              if (sections.isNotEmpty) const SizedBox(height: AppSpacing.sm),
              Text(
                '包含：${sections.join('、')}',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Shared selectable category card used by JSON export and import.
class TransferSelectionCard extends StatelessWidget {
  const TransferSelectionCard({
    super.key,
    this.keyValue,
    required this.title,
    required this.description,
    required this.enabled,
    required this.onChanged,
    this.child,
  });

  final String? keyValue;
  final String title;
  final String description;
  final bool enabled;
  final ValueChanged<bool>? onChanged;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CheckboxListTile(
            key: keyValue == null ? null : Key(keyValue!),
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            controlAffinity: ListTileControlAffinity.leading,
            value: enabled,
            onChanged: onChanged == null
                ? null
                : (value) => onChanged!(value ?? false),
            title: Text(
              title,
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            subtitle: Text(
              description,
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          ),
          if (enabled && child != null)
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.xl),
              child: child,
            ),
        ],
      ),
    );
  }
}

/// Shared status presentation for transfer errors and successes.
class TransferStatusCard extends StatelessWidget {
  const TransferStatusCard({
    super.key,
    required this.message,
    required this.success,
  });

  final String message;
  final bool success;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = success ? tokens.green : tokens.red;
    return AppCard(
      spineColor: color,
      child: Row(
        children: [
          Icon(
            success ? Icons.check_circle_outline : Icons.error_outline,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.body.copyWith(
                color: success ? tokens.greenText : tokens.redText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared full-width action button for both transfer formats.
class TransferActionButton extends StatelessWidget {
  const TransferActionButton({
    super.key,
    required this.keyValue,
    required this.label,
    required this.busyLabel,
    required this.icon,
    required this.onPressed,
    required this.busy,
  });

  final String keyValue;
  final String label;
  final String busyLabel;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: Key(keyValue),
        onPressed: onPressed,
        icon: busy
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(icon),
        label: Text(busy ? busyLabel : label),
      ),
    );
  }
}

/// Obscured text field used for transfer encryption passwords.
class TransferPasswordField extends StatefulWidget {
  const TransferPasswordField({
    super.key,
    required this.keyValue,
    required this.label,
    required this.controller,
    this.errorText,
    this.helperText,
  });

  final String keyValue;
  final String label;
  final TextEditingController controller;
  final String? errorText;
  final String? helperText;

  @override
  State<TransferPasswordField> createState() => _TransferPasswordFieldState();
}

class _TransferPasswordFieldState extends State<TransferPasswordField> {
  bool _obscured = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: Key(widget.keyValue),
      controller: widget.controller,
      obscureText: _obscured,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.helperText,
        errorText: widget.errorText,
        suffixIcon: IconButton(
          key: Key('${widget.keyValue}-visibility'),
          tooltip: _obscured ? '显示口令' : '隐藏口令',
          icon: Icon(
            _obscured
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
          onPressed: () => setState(() => _obscured = !_obscured),
        ),
      ),
    );
  }
}

/// Visible blocking progress message for long-running key derivation.
class TransferProgressCard extends StatelessWidget {
  const TransferProgressCard({
    super.key,
    required this.keyValue,
    required this.message,
  });

  final String keyValue;
  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return KeyedSubtree(
      key: Key(keyValue),
      child: AppCard(
        child: Row(
          children: [
            SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: tokens.primary,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
