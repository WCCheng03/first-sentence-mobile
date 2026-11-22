import 'package:flutter/material.dart';

import '../theme.dart';

/// Shared filled-button style for destructive confirmations.
ButtonStyle destructiveFilledButtonStyle(BuildContext context) {
  final tokens = context.tokens;
  return FilledButton.styleFrom(
    backgroundColor: tokens.red,
    foregroundColor: tokens.onRed,
  );
}
