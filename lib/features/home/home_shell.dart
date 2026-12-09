import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../core/ui/exit_confirmation.dart';
import '../learning_generation/application/learning_generation_task_providers.dart';
import '../learning_generation/presentation/widgets/learning_generation_task_banner.dart';
import '../local_ai/presentation/local_ai_home_screen.dart';
import '../local_learning/presentation/learning_home_screen.dart';
import 'presentation/profile_screen.dart';

/// Bottom-tab / rail shell: 学习 / AI 对话 / 更多.
///
/// There used to be a fourth tab for practice. It is gone: practice is now part
/// of the study run — each word is practised straight after it is taught, and
/// the day's task is not complete until every question for it is answered
/// correctly — so a separate tab could only ever have been a second, competing
/// view of the same work.
///
/// Each tab owns its own scroll view and header, so there is no shared AppBar;
/// pushed local learning flows (study, plan, stats, word) carry their own.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({this.initialTab = 0, super.key});

  final int initialTab;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  late int _index;

  final List<Widget?> _pages = [const LearningHomeScreen(), null, null];

  static int _normalizeTab(int value) {
    if (value < 0) {
      return 0;
    }
    if (value >= 3) {
      return 2;
    }
    return value;
  }

  Widget _pageFor(int index) {
    return _pages[index] ??= switch (index) {
      0 => const LearningHomeScreen(),
      1 => const LocalAiHomeScreen(),
      _ => const ProfileScreen(),
    };
  }

  void _selectTab(int index) {
    if (index == _index) {
      return;
    }
    setState(() {
      _pageFor(index);
      _index = index;
    });
  }

  @override
  void initState() {
    super.initState();
    _index = _normalizeTab(widget.initialTab);
    _pageFor(_index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(learningGenerationBackgroundEnabledProvider)) {
        unawaited(
          ref
              .read(learningGenerationTaskControllerProvider.notifier)
              .bootstrap(),
        );
      }
    });
  }

  @override
  void didUpdateWidget(HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      _index = _normalizeTab(widget.initialTab);
      _pageFor(_index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scaffold = Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final expanded = constraints.maxWidth >= 840;
          final content = SafeArea(
            bottom: expanded,
            child: Column(
              children: [
                const LearningGenerationTaskBanner(),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: IndexedStack(
                        sizing: StackFit.expand,
                        index: _index,
                        children: [
                          for (var index = 0; index < _pages.length; index++)
                            _pages[index] ?? const SizedBox.shrink(),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
          if (!expanded) {
            return content;
          }
          return Row(
            children: [
              ColoredBox(
                color: tokens.paper,
                child: SafeArea(
                  right: false,
                  child: NavigationRail(
                    selectedIndex: _index,
                    onDestinationSelected: _selectTab,
                    labelType: NavigationRailLabelType.all,
                    destinations: const [
                      NavigationRailDestination(
                        icon: Icon(Icons.school_outlined),
                        selectedIcon: Icon(Icons.school),
                        label: Text('学习'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.forum_outlined),
                        selectedIcon: Icon(Icons.forum),
                        label: Text('AI 对话'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.more_horiz_outlined),
                        selectedIcon: Icon(Icons.more_horiz),
                        label: Text('更多'),
                      ),
                    ],
                  ),
                ),
              ),
              VerticalDivider(width: 1, color: tokens.line),
              Expanded(child: content),
            ],
          );
        },
      ),
      bottomNavigationBar: MediaQuery.sizeOf(context).width >= 840
          ? null
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: tokens.line)),
              ),
              child: NavigationBar(
                selectedIndex: _index,
                onDestinationSelected: _selectTab,
                destinations: const [
                  NavigationDestination(
                    icon: Icon(Icons.school_outlined),
                    selectedIcon: Icon(Icons.school),
                    label: '学习',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.forum_outlined),
                    selectedIcon: Icon(Icons.forum),
                    label: 'AI 对话',
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.more_horiz_outlined),
                    selectedIcon: Icon(Icons.more_horiz),
                    label: '更多',
                  ),
                ],
              ),
            ),
    );
    return ExitConfirmationScope(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
          statusBarBrightness: dark ? Brightness.dark : Brightness.light,
          systemNavigationBarIconBrightness: dark
              ? Brightness.light
              : Brightness.dark,
        ),
        child: scaffold,
      ),
    );
  }
}
