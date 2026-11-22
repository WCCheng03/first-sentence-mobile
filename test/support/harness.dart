import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_settlement_screen.dart';

/// Shared scaffolding for screen tests: a ProviderScope with per-test overrides,
/// so each test states only what it cares about.

Widget wrapApp(
  Widget child, {
  List<Override> overrides = const [],
  bool scaffold = true,
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      theme: buildAppTheme(),
      home: scaffold ? Scaffold(body: child) : child,
    ),
  );
}

/// Pumps [page] on top of a launcher route so `Navigator.pop()` works.
Future<void> pumpPushed(
  WidgetTester tester,
  Widget page, {
  List<Override> overrides = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildAppTheme(),
        home: _Launcher(page: page),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

class _Launcher extends StatelessWidget {
  const _Launcher({required this.page});

  final Widget page;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => page)),
            child: const Text('打开'),
          ),
        ),
      ),
    );
  }
}

/// Gives the test a tall viewport so long pages render fully. `ListView` builds
/// lazily, so a button below the default 800x600 fold is otherwise never
/// created and cannot be tapped.
void useTallSurface(WidgetTester tester, {Size size = const Size(1000, 2600)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

/// A `GoRouter` double for pages that navigate.
///
/// A page that calls `context.pushReplacement('/x')` cannot be tested with a plain
/// `MaterialApp`: there is no router above it. This one registers the destination as a route
/// whose body is the path itself, so a test asserts the navigation by finding the text --
/// which also pins the query string, and a session id is exactly the kind of parameter that
/// gets dropped silently.
///
/// Not a general router: it knows only the two destinations this module navigates to.
GoRouter recordingRouter({String initialLocation = '/session'}) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(
      path: '/session',
      builder: (_, __) => const LearningSessionScreen(),
    ),
    GoRoute(
      path: '/study/settlement',
      builder: (_, __) => const LearningSettlementScreen(),
    ),
    GoRoute(
      path: '/ai/conversation',
      builder: (_, state) =>
          Scaffold(body: Center(child: Text(state.uri.toString()))),
    ),
    GoRoute(
      path: '/home',
      builder: (_, __) => const Scaffold(body: Center(child: Text('/home'))),
    ),
  ],
);

/// Pumps a real `GoRouter` app, for a page whose navigation is a route change.
Future<void> pumpRouted(
  WidgetTester tester,
  GoRouter router, {
  List<Override> overrides = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}
