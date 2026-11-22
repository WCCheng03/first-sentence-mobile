import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Requires a second Android back / edge swipe before closing the app.
///
/// Flutter quits the activity when a pop reaches the only route in the
/// navigator. A [PopScope] on that route turns that pop into a two-step
/// gesture: the first one shows a centered, translucent floating hint reading
/// "再操作一遍退出", and a second one inside [window] calls
/// [SystemNavigator.pop]. There is no dialog and no button to tap — the user
/// just repeats the same swipe to leave.
///
/// Only Android is guarded. iOS has no system back button and must never have
/// its OS exit gesture blocked; desktop and web never deliver an app-closing
/// back event. Pushed routes still get their own [PopScope] first, so existing
/// "unsaved changes" confirmations keep working unchanged.
class ExitConfirmationScope extends StatefulWidget {
  const ExitConfirmationScope({
    required this.child,
    this.enabled,
    this.window = const Duration(seconds: 2),
    this.hintDuration = const Duration(seconds: 1),
    this.clock,
    super.key,
  });

  final Widget child;

  /// Override for tests. Defaults to `true` on Android only.
  final bool? enabled;

  /// How long a second gesture remains valid after the first one. Kept longer
  /// than [hintDuration] so the user has time to react after the hint fades.
  final Duration window;

  /// How long the floating hint stays on screen.
  final Duration hintDuration;

  /// Injectable for tests that need to move past [window] without waiting.
  final DateTime Function()? clock;

  @override
  State<ExitConfirmationScope> createState() => _ExitConfirmationScopeState();
}

class _ExitConfirmationScopeState extends State<ExitConfirmationScope> {
  DateTime? _firstGestureAt;
  Timer? _hintTimer;
  bool _hintVisible = false;

  bool get _enabled =>
      widget.enabled ?? (defaultTargetPlatform == TargetPlatform.android);

  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  void _onPopInvoked(bool didPop, Object? result) {
    if (didPop || !mounted) {
      return;
    }
    final now = _now();
    final first = _firstGestureAt;
    if (first != null && now.difference(first) <= widget.window) {
      _firstGestureAt = null;
      _hideHint();
      unawaited(SystemNavigator.pop());
      return;
    }
    // Expired or never started: this gesture is only a warning.
    _firstGestureAt = now;
    _showHint();
  }

  void _showHint() {
    _hintTimer?.cancel();
    setState(() => _hintVisible = true);
    _hintTimer = Timer(widget.hintDuration, _hideHint);
  }

  void _hideHint() {
    _hintTimer?.cancel();
    _hintTimer = null;
    if (!mounted) {
      return;
    }
    setState(() => _hintVisible = false);
  }

  @override
  void dispose() {
    _hintTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !_enabled,
      onPopInvokedWithResult: _onPopInvoked,
      child: Stack(
        children: [
          widget.child,
          if (_hintVisible)
            // An overlay rather than a route: a dialog route would swallow the
            // second swipe instead of letting it complete the exit.
            Positioned.fill(
              child: IgnorePointer(child: Center(child: const _ExitHint())),
            ),
        ],
      ),
    );
  }
}

/// Centered toast: a rounded card with a translucent background so the page
/// behind it stays visible. [IgnorePointer] above keeps taps and swipes live.
class _ExitHint extends StatelessWidget {
  const _ExitHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('exit-confirmation-hint'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Text(
        '再操作一遍退出',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Colors.white,
          fontSize: 15,
          decoration: TextDecoration.none,
        ),
      ),
    );
  }
}
