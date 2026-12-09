import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/ai/cloud_engine_config.dart';
import 'features/home/home_shell.dart';
import 'features/home/presentation/feature_guide_screen.dart';
import 'features/learning_generation/application/learning_generation_task_providers.dart';
import 'features/learning_generation/presentation/generated_pack_confirm_screen.dart';
import 'features/learning_generation/presentation/generated_pack_success_screen.dart';
import 'features/learning_generation/presentation/learning_generation_task_progress_screen.dart';
import 'features/learning_generation/presentation/learning_material_source_screen.dart';
import 'features/local_ai/presentation/conversation_role_editor_screen.dart';
import 'features/local_ai/presentation/conversation_role_library_screen.dart';
import 'features/local_ai/presentation/fish_voice_library_screen.dart';
import 'features/local_ai/presentation/widgets/conversation_role_template_sheet.dart';
import 'features/local_ai/presentation/cloud_voice_provider_settings_screen.dart';
import 'features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'features/local_ai/presentation/local_ai_home_screen.dart';
import 'features/local_ai/presentation/local_chat_screen.dart';
import 'features/local_ai/presentation/new_conversation_screen.dart';
import 'features/local_ai/presentation/voice_library_screen.dart';
import 'features/local_ai/presentation/voice_profile_editor_screen.dart';
import 'features/local_learning/presentation/config_transfer_export_screen.dart';
import 'features/local_learning/presentation/config_transfer_import_screen.dart';
import 'features/local_learning/presentation/learning_language_management_screen.dart';
import 'features/local_learning/presentation/learning_activity_screen.dart';
import 'features/local_learning/presentation/learning_data_screen.dart';
import 'features/local_learning/presentation/resource_material_import_screen.dart';
import 'features/local_learning/presentation/learning_plan_screen.dart';
import 'features/local_learning/presentation/learning_reminder_settings_screen.dart';
import 'features/local_learning/presentation/learning_session_screen.dart';
import 'features/local_learning/presentation/learning_settlement_screen.dart';
import 'features/local_learning/presentation/learning_stats_screen.dart';
import 'features/local_learning/presentation/learning_word_detail_screen.dart';
import 'features/local_learning/application/learning_reminder_providers.dart';
import 'features/sentence_practice/presentation/sentence_practice_history_screen.dart';
import 'features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'features/sentence_practice/presentation/sentence_practice_setup_screen.dart';
import 'features/sentence_practice/presentation/sentence_practice_summary_screen.dart';

/// Login-free app routes.
///
/// The tab shell is the initial destination. Every learning route reads only
/// local data; the local AI routes use the fixed guest space. Server learning
/// and legacy AI routes are intentionally not mounted.
final routerProvider = Provider<GoRouter>((ref) {
  final useBackgroundGeneration = ref.watch(
    learningGenerationBackgroundEnabledProvider,
  );
  final reminderInitialRoute = ref.watch(learningReminderInitialRouteProvider);
  final router = GoRouter(
    observers: [conversationRoleEditorRouteObserver],
    initialLocation: initialAppLocation(
      defaultRouteName:
          WidgetsBinding.instance.platformDispatcher.defaultRouteName,
      backgroundGenerationEnabled: useBackgroundGeneration,
      reminderRoute: reminderInitialRoute,
    ),
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, state) => HomeShell(
          initialTab: homeTabIndex(state.uri.queryParameters['tab']),
        ),
      ),
      GoRoute(
        path: '/features',
        builder: (_, __) => const FeatureGuideScreen(),
      ),
      GoRoute(path: '/plan', builder: (_, __) => const LearningPlanScreen()),
      GoRoute(
        path: '/learning/reminder',
        builder: (_, __) => const LearningReminderSettingsScreen(),
      ),
      GoRoute(
        path: SentencePracticeSetupScreen.route,
        builder: (_, __) => const SentencePracticeSetupScreen(),
      ),
      GoRoute(
        path: SentencePracticeScreen.route,
        redirect: (_, state) => _queryValue(state, 'sessionId') == null
            ? SentencePracticeSetupScreen.route
            : null,
        builder: (_, state) =>
            SentencePracticeScreen(sessionId: _queryValue(state, 'sessionId')!),
      ),
      GoRoute(
        path: SentencePracticeSummaryScreen.route,
        redirect: (_, state) => _queryValue(state, 'sessionId') == null
            ? SentencePracticeHistoryScreen.route
            : null,
        builder: (_, state) => SentencePracticeSummaryScreen(
          sessionId: _queryValue(state, 'sessionId')!,
        ),
      ),
      GoRoute(
        path: SentencePracticeHistoryScreen.route,
        builder: (_, __) => const SentencePracticeHistoryScreen(),
      ),
      GoRoute(
        path: '/session',
        builder: (_, __) => const LearningSessionScreen(),
      ),
      GoRoute(
        path: '/study/settlement',
        builder: (_, __) => const LearningSettlementScreen(),
      ),
      GoRoute(path: '/stats', builder: (_, __) => const LearningStatsScreen()),
      GoRoute(
        path: LearningActivityScreen.route,
        builder: (_, state) => LearningActivityScreen(
          initialDate: DateTime.tryParse(
            state.uri.queryParameters['date'] ?? '',
          ),
        ),
      ),
      GoRoute(
        path: '/word',
        redirect: (context, state) =>
            _queryValue(state, 'planId') != null &&
                _queryValue(state, 'wordId') != null
            ? null
            : '/home',
        builder: (_, state) => LearningWordDetailScreen(
          planId: _queryValue(state, 'planId')!,
          wordId: _queryValue(state, 'wordId')!,
        ),
      ),
      GoRoute(
        path: '/learning/data',
        redirect: (_, state) {
          final action = state.uri.queryParameters['action'];
          return action == 'import'
              ? '/learning/data/materials/import'
              : action == 'restore'
              ? '/learning/transfer/import'
              : null;
        },
        builder: (_, __) => const LearningDataScreen(),
      ),
      GoRoute(
        path: '/learning/transfer/export',
        builder: (_, __) => const ConfigTransferExportScreen(),
      ),
      GoRoute(
        path: '/learning/data/materials/import',
        builder: (_, __) => const ResourceMaterialImportScreen(),
      ),
      GoRoute(
        path: '/learning/transfer/import',
        builder: (_, __) => const ConfigTransferImportScreen(),
      ),
      GoRoute(
        path: '/learning/data/languages',
        builder: (_, __) => const LearningLanguageManagementScreen(),
      ),
      // Legacy v13 deep link; the domain drill-in is gone.
      GoRoute(
        path: '/learning/data/language-domains',
        redirect: (_, __) => '/learning/data/languages',
      ),
      GoRoute(
        path: '/learning/generate',
        builder: (_, __) => const LearningMaterialSourceScreen(),
      ),
      GoRoute(
        path: '/learning/generate/progress',
        // The single task controller owns this flow on every platform; no
        // platform branch may select a different progress screen.
        builder: (_, __) => const LearningGenerationTaskProgressScreen(),
      ),
      GoRoute(
        path: '/learning/generate/confirm',
        builder: (_, __) => const GeneratedPackConfirmScreen(),
      ),
      GoRoute(
        path: '/learning/generate/success',
        builder: (_, __) => const GeneratedPackSuccessScreen(),
      ),
      GoRoute(path: '/local-ai', builder: (_, __) => const LocalAiHomeScreen()),
      GoRoute(
        path: '/local-ai/new',
        builder: (_, __) => const NewConversationScreen(),
      ),
      GoRoute(
        path: '/local-ai/conversation',
        redirect: (context, state) {
          final raw = state.uri.queryParameters['sessionId'];
          return _hasSessionId(raw) ? null : '/local-ai';
        },
        builder: (_, state) =>
            LocalChatScreen(sessionId: state.uri.queryParameters['sessionId']!),
      ),
      GoRoute(
        path: '/local-ai/conversation-roles',
        builder: (_, state) => ConversationRoleLibraryScreen(
          returnSelection:
              state.uri.queryParameters['returnSelection'] == 'true',
        ),
      ),
      GoRoute(
        path: FishVoiceLibraryScreen.route,
        builder: (_, state) => FishVoiceLibraryScreen(
          returnSelection:
              state.uri.queryParameters['returnSelection'] == 'true',
        ),
      ),
      GoRoute(
        path: conversationRoleEditorRoute,
        builder: (_, state) {
          return ConversationRoleEditorScreen(
            roleId: _queryValue(state, 'roleId'),
            templateId: _queryValue(state, 'templateId'),
            styleId: _queryValue(state, 'styleId'),
            name: _queryValue(state, 'name'),
            tagline: _queryValue(state, 'tagline'),
            brief: _queryValue(state, 'brief'),
            customIdentity: _queryValue(state, 'customIdentity'),
            customStyle: _queryValue(state, 'customStyle'),
            styleFieldsJson: _queryValue(state, 'styleFields'),
            startInAudition: _queryValue(state, 'tab') == 'audition',
            returnRoleId: _queryValue(state, 'returnRoleId') == 'true',
          );
        },
      ),
      GoRoute(
        path: '/local-ai/voice',
        redirect: (_, __) => VoiceLibraryScreen.route,
      ),
      GoRoute(
        path: VoiceLibraryScreen.route,
        builder: (_, __) => const VoiceLibraryScreen(),
      ),
      GoRoute(
        path: VoiceProfileEditorScreen.route,
        builder: (_, state) => VoiceProfileEditorScreen(
          profileId: _queryValue(state, 'profileId'),
        ),
      ),
      GoRoute(
        path: '/local-ai/settings/voice',
        builder: (_, state) {
          final modality = _queryValue(state, 'modality') == 'tts'
              ? AiModality.tts
              : AiModality.asr;
          return CloudVoiceProviderSettingsScreen(modality: modality);
        },
      ),
      GoRoute(
        path: LlmProviderSettingsScreen.route,
        redirect: (_, state) {
          final tab = _queryValue(state, 'tab')?.toLowerCase();
          if (tab == 'voice') {
            return '${CloudVoiceProviderSettingsScreen.route}?modality=tts';
          }
          return null;
        },
        builder: (_, state) => LlmProviderSettingsScreen(
          initialTab: LlmSettingsTab.fromQuery(_queryValue(state, 'tab')),
        ),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

String? _queryValue(GoRouterState state, String key) {
  final value = state.uri.queryParameters[key]?.trim();
  return value == null || value.isEmpty ? null : value;
}

bool _hasSessionId(String? value) {
  final id = value?.trim() ?? '';
  return RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(id);
}

/// Maps a foreground-notification cold start to the task progress route.
///
/// Unknown platform routes always fall back to the normal home destination.
String learningGenerationInitialLocation({
  required String defaultRouteName,
  required bool backgroundEnabled,
}) {
  if (!backgroundEnabled) {
    return '/home';
  }
  final path = Uri.tryParse(defaultRouteName)?.path;
  if (path == '/learning/generate/progress' ||
      path == '/learning/generate/confirm') {
    return path!;
  }
  return '/home';
}

/// Chooses the first route from a reminder notification before app launch
/// routes. Unsupported reminder payloads fall back to the normal home.
String initialAppLocation({
  required String defaultRouteName,
  required bool backgroundGenerationEnabled,
  String? reminderRoute,
}) {
  if (reminderRoute != null) {
    return normalizeReminderRoute(reminderRoute);
  }
  return learningGenerationInitialLocation(
    defaultRouteName: defaultRouteName,
    backgroundEnabled: backgroundGenerationEnabled,
  );
}

/// Maps reminder payloads to a top-level home tab.
///
/// Older scheduled notifications used `/session` and `/local-ai`; those keep
/// working by opening the corresponding tab instead of a standalone flow.
String normalizeReminderRoute(String route) {
  final uri = Uri.tryParse(route);
  return switch (uri?.path) {
    '/home' when uri?.queryParameters['tab'] == 'ai' => '/home?tab=ai',
    '/home' || '/session' => '/home?tab=learning',
    '/local-ai' => '/home?tab=ai',
    _ => '/home',
  };
}

int homeTabIndex(String? tab) {
  return switch (tab) {
    'ai' => 1,
    'more' => 2,
    _ => 0,
  };
}
