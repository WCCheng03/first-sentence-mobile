import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/ai/cloud_engine_config.dart';
import '../../../../core/theme.dart';
import '../../application/llm_settings_controller.dart';
import '../../application/local_ai_providers.dart';
import '../../data/mimo_service_config.dart';
import '../../domain/llm_credential_policy.dart';
import '../../domain/llm_provider_models.dart';
import '../../domain/space_id.dart';

/// Anthropic Messages preset version. Users can override it in advanced
/// settings; the OpenAI preset has no such header at all.
const String defaultAnthropicVersion = '2026-10-21';

/// Vendor presets from the global constraints. The model id is deliberately
/// absent: a preset must never ship a model name that can go stale, so the
/// user always types it.
class _ProtocolPreset {
  const _ProtocolPreset({
    required this.baseUrl,
    required this.endpointPath,
    required this.authHeaderName,
    required this.authValueTemplate,
    this.anthropicVersion,
  });

  final String baseUrl;
  final String endpointPath;
  final String authHeaderName;
  final String authValueTemplate;
  final String? anthropicVersion;
}

const _ProtocolPreset _openAiPreset = _ProtocolPreset(
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'chat/completions',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
);

const _ProtocolPreset _anthropicPreset = _ProtocolPreset(
  baseUrl: 'https://api.anthropic.com/v1',
  endpointPath: 'messages',
  authHeaderName: 'x-api-key',
  authValueTemplate: '{{apiKey}}',
  anthropicVersion: defaultAnthropicVersion,
);

const _ProtocolPreset _openAiResponsesPreset = _ProtocolPreset(
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'responses',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
);

/// Bounds the form reports before a save is attempted. The repository enforces
/// the same numbers, so a rejected save stays an exception and not the norm.
const int _maxNameLength = 40;
const int _maxExtraParameters = 30;
const int _minMaxOutputTokens = 1;
const int _maxMaxOutputTokens = 1000000;
const String _apiKeyPlaceholder = llmApiKeyPlaceholder;
const String _storedApiKeyMask = '••••••••••••';

/// Header names that must be configured through the dedicated auth fields, so
/// a user-supplied extra header cannot shadow the profile's own credential.
const Set<String> _reservedAuthHeaderNames = {
  'authorization',
  'x-api-key',
  'api-key',
};

final RegExp _headerNamePattern = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// One status line for the settings UI.
class LlmStatusLine {
  const LlmStatusLine({required this.message, required this.isError});

  final String message;
  final bool isError;
}

/// Resolves the single status line the settings UI renders for [state].
///
/// The controller notice wins: it is set by every operation that finished and
/// cleared by a failed connection test, so it always describes the most recent
/// action. A connection result is only read while no notice is pending, which
/// is exactly the failed-test case. The provider supplied `safeMessage` is
/// deliberately not echoed: only the failure kind is mapped to fixed UI copy,
/// which keeps a key or a provider body out of the screen.
LlmStatusLine? llmStatusLine(LlmSettingsState state) {
  final notice = state.notice;
  if (notice == null) {
    return null;
  }
  return LlmStatusLine(message: notice, isError: !_isSuccessCopy(notice));
}

/// Notices that mean "this worked".
///
/// The controller owns the copy and lives in another file, so the UI styles an
/// exact match as success and nothing else. A reworded or brand new failure
/// notice ("语音 Key 为空", "已达配置上限", …) therefore falls back to error
/// styling instead of being painted green by a substring guess.
const Set<String> _successNotices = {
  '配置已保存',
  '配置已保存并启用',
  '草稿已保存',
  '已切换当前配置',
  '配置已删除',
  '配置已归档，历史会话仍可读取',
  'API Key 已清除',
};

bool _isSuccessCopy(String message) => _successNotices.contains(message);

/// Banner shared by the settings page and the editor sheet.
class LlmStatusBanner extends StatelessWidget {
  const LlmStatusBanner({
    super.key,
    required this.message,
    required this.isError,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = isError ? tokens.red : tokens.green;
    final textColor = isError ? tokens.redText : tokens.greenText;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isError ? Icons.error_outline : Icons.check_circle_outline,
            size: 18,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.caption.copyWith(color: textColor),
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline warning for a Base URL that speaks cleartext HTTP. Cleartext is
/// allowed on every build (the Android network security config permits it for
/// self-hosted gateways); the warning stays because HTTP is unencrypted.
class CleartextHttpWarning extends StatelessWidget {
  const CleartextHttpWarning({super.key});

  static const String message = 'HTTP 为明文传输，API Key 可能被截获';

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_outlined, size: 18, color: tokens.amber),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
        ],
      ),
    );
  }
}

/// True when [baseUrl] asks for cleartext HTTP.
///
/// `Uri.parse` lowercases the scheme, so `HTTP://` is just as cleartext as
/// `http://` and has to warn too. Only an explicit http scheme counts: an
/// https URL, a missing scheme or a malformed value is left to the field
/// validator, which already rejects anything that is not http or https.
bool usesCleartextHttp(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (!trimmed.toLowerCase().startsWith('http://')) {
    return false;
  }
  return trimmed.length > 'http://'.length;
}

/// True when [baseUrl] points at the built-in MiMo OpenAI-compatible endpoint.
bool isMimoTextBaseUrl(String baseUrl) {
  final normalized = baseUrl
      .trim()
      .replaceFirst(RegExp(r'/+$'), '')
      .toLowerCase();
  return normalized ==
      CloudBuiltInConfigs.mimoEndpoint.baseUrl.trim().toLowerCase();
}

/// Editor for one text model profile.
///
/// An existing API key starts as a fixed mask. The stored value is loaded only
/// when the user explicitly reveals it; keeping the mask preserves the key and
/// replacing it stores a new one.
class LlmProfileEditorSheet extends ConsumerStatefulWidget {
  const LlmProfileEditorSheet({super.key, required this.space, this.profile});

  final SpaceId space;

  /// Null opens the sheet in "add" mode.
  final LlmProfile? profile;

  static Future<void> show(
    BuildContext context, {
    required SpaceId space,
    LlmProfile? profile,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => LlmProfileEditorSheet(space: space, profile: profile),
    );
  }

  @override
  ConsumerState<LlmProfileEditorSheet> createState() =>
      _LlmProfileEditorSheetState();
}

class _LlmProfileEditorSheetState extends ConsumerState<LlmProfileEditorSheet> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _baseUrl = TextEditingController();
  final TextEditingController _modelId = TextEditingController();
  final TextEditingController _apiKey = TextEditingController();
  final TextEditingController _endpointPath = TextEditingController();
  final TextEditingController _authHeaderName = TextEditingController();
  final TextEditingController _authValueTemplate = TextEditingController();
  final TextEditingController _anthropicVersion = TextEditingController();
  final TextEditingController _maxOutputTokens = TextEditingController();
  final TextEditingController _extraHeaders = TextEditingController();
  final TextEditingController _extraQuery = TextEditingController();

  final ExpansibleController _advancedController = ExpansibleController();

  late LlmProtocol _protocol;
  bool _obscureKey = true;
  bool _advancedExpanded = false;
  bool _loadingStoredKey = false;
  bool _usingStoredKey = false;
  bool _revealedStoredKey = false;
  bool _revealingStoredKey = false;
  bool _fetchingModels = false;

  String? _nameError;
  String? _baseUrlError;
  String? _modelIdError;
  String? _apiKeyError;
  String? _modelFetchError;
  String? _endpointPathError;
  String? _authHeaderError;
  String? _anthropicVersionError;
  String? _maxOutputTokensError;
  String? _extraHeadersError;
  String? _extraQueryError;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _protocol = profile?.protocol ?? LlmProtocol.openAiChatCompletions;
    final preset = _presetFor(_protocol);
    _name.text = profile?.displayName ?? '';
    _baseUrl.text = profile?.baseUrl ?? preset.baseUrl;
    _modelId.text = profile?.modelId ?? '';
    _endpointPath.text = profile?.endpointPath ?? preset.endpointPath;
    _authHeaderName.text = profile?.authHeaderName ?? preset.authHeaderName;
    _authValueTemplate.text =
        profile?.authValueTemplate ?? preset.authValueTemplate;
    _anthropicVersion.text =
        profile?.anthropicVersion ??
        (_protocol == LlmProtocol.anthropicMessages
            ? defaultAnthropicVersion
            : '');
    _maxOutputTokens.text = (profile?.maxOutputTokens ?? defaultMaxOutputTokens)
        .toString();
    _extraHeaders.text = _joinLines(profile?.extraHeaders);
    _extraQuery.text = _joinLines(profile?.extraQuery);
    if (profile != null) {
      _loadingStoredKey = true;
      _loadStoredKeyState();
    }
  }

  Future<void> _loadStoredKeyState() async {
    final profile = widget.profile;
    if (profile == null) {
      return;
    }
    try {
      final hasKey = await ref
          .read(llmProviderKeyStoreProvider)
          .hasKey(widget.space, profile.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _usingStoredKey = hasKey;
        _loadingStoredKey = false;
        if (hasKey && _apiKey.text.isEmpty) {
          _apiKey.text = _storedApiKeyMask;
        }
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingStoredKey = false;
        _apiKeyError = '无法读取已保存的 API Key';
      });
    }
  }

  bool get _apiKeyIsStoredMask => _usingStoredKey;

  String? get _apiKeyForRequest => _usingStoredKey ? null : _apiKey.text.trim();

  Future<void> _toggleApiKeyVisibility() async {
    if (_revealingStoredKey) {
      return;
    }
    if (_usingStoredKey && _revealedStoredKey) {
      setState(() {
        _obscureKey = true;
        _revealedStoredKey = false;
        _apiKey.text = _storedApiKeyMask;
        _apiKey.selection = TextSelection.collapsed(
          offset: _apiKey.text.length,
        );
      });
      return;
    }
    if (_usingStoredKey) {
      final profile = widget.profile;
      if (profile == null) {
        return;
      }
      setState(() => _revealingStoredKey = true);
      try {
        final storedKey = await ref
            .read(llmProviderKeyStoreProvider)
            .read(widget.space, profile.id);
        if (!mounted) {
          return;
        }
        if (storedKey == null || storedKey.trim().isEmpty) {
          setState(() {
            _revealingStoredKey = false;
            _apiKeyError = '无法读取已保存的 API Key';
          });
          return;
        }
        setState(() {
          _revealingStoredKey = false;
          _obscureKey = false;
          _revealedStoredKey = true;
          _apiKey.text = storedKey.trim();
          _apiKey.selection = TextSelection.collapsed(
            offset: _apiKey.text.length,
          );
        });
      } catch (_) {
        if (mounted) {
          setState(() {
            _revealingStoredKey = false;
            _apiKeyError = '无法读取已保存的 API Key';
          });
        }
      }
      return;
    }
    setState(() => _obscureKey = !_obscureKey);
  }

  void _onApiKeyChanged(String value) {
    if (!_usingStoredKey) {
      return;
    }
    if (value == _storedApiKeyMask) {
      return;
    }
    setState(() {
      _usingStoredKey = false;
      _revealedStoredKey = false;
      _apiKeyError = null;
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _modelId.dispose();
    _apiKey.dispose();
    _endpointPath.dispose();
    _authHeaderName.dispose();
    _authValueTemplate.dispose();
    _anthropicVersion.dispose();
    _maxOutputTokens.dispose();
    _extraHeaders.dispose();
    _extraQuery.dispose();
    super.dispose();
  }

  _ProtocolPreset _presetFor(LlmProtocol protocol) {
    return switch (protocol) {
      LlmProtocol.anthropicMessages => _anthropicPreset,
      LlmProtocol.openAiResponses => _openAiResponsesPreset,
      LlmProtocol.openAiChatCompletions => _openAiPreset,
    };
  }

  String _joinLines(Map<String, String>? entries) {
    if (entries == null || entries.isEmpty) {
      return '';
    }
    return entries.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('\n');
  }

  /// Applies the preset of a newly selected protocol.
  ///
  /// Only fields that are still empty or still hold the previous preset follow
  /// the switch, so a hand typed base URL survives it. The model id is never
  /// touched: presets must not fill in a model name.
  void _onProtocolChanged(LlmProtocol? protocol) {
    if (protocol == null || protocol == _protocol) {
      return;
    }
    final previous = _presetFor(_protocol);
    final next = _presetFor(protocol);
    setState(() {
      _protocol = protocol;
      _followPreset(_baseUrl, previous.baseUrl, next.baseUrl);
      _followPreset(_endpointPath, previous.endpointPath, next.endpointPath);
      _followPreset(
        _authHeaderName,
        previous.authHeaderName,
        next.authHeaderName,
      );
      _followPreset(
        _authValueTemplate,
        previous.authValueTemplate,
        next.authValueTemplate,
      );
      if (protocol == LlmProtocol.anthropicMessages) {
        if (_anthropicVersion.text.trim().isEmpty) {
          _anthropicVersion.text = defaultAnthropicVersion;
        }
      } else {
        // OpenAI compatible requests carry no anthropic-version header.
        _anthropicVersion.clear();
      }
    });
  }

  void _followPreset(
    TextEditingController controller,
    String previous,
    String next,
  ) {
    final text = controller.text.trim();
    if (text.isEmpty || text == previous) {
      controller.text = next;
    }
  }

  Future<void> _save({required bool activate}) async {
    FocusScope.of(context).unfocus();
    final input = _buildInput(ready: activate);
    if (input == null) {
      return;
    }
    await ref
        .read(llmSettingsControllerProvider(widget.space).notifier)
        .saveProfile(
          profileId: widget.profile?.id,
          input: input,
          newApiKey: _usingStoredKey ? null : _apiKey.text,
          makeActive: activate,
        );
    if (!mounted) {
      return;
    }
    final state = ref.read(llmSettingsControllerProvider(widget.space));
    final savedNotice = state.notice == '配置已保存并启用' || state.notice == '草稿已保存';
    if (savedNotice && _persistedProfile(state) != null) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _fetchModels() async {
    if (_fetchingModels) {
      return;
    }
    FocusScope.of(context).unfocus();
    final input = _buildInput(forModelFetch: true);
    if (input == null) {
      return;
    }
    setState(() {
      _fetchingModels = true;
      _modelFetchError = null;
    });
    try {
      final models = await ref
          .read(llmModelCatalogServiceProvider)
          .fetchModels(
            space: widget.space,
            input: input,
            apiKey: _apiKeyForRequest,
            profileId: widget.profile?.id,
          );
      if (!mounted) {
        return;
      }
      if (models.isEmpty) {
        setState(() {
          _fetchingModels = false;
          _modelFetchError = '服务端未返回可用模型';
        });
        return;
      }
      setState(() => _fetchingModels = false);
      final selected = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) =>
            _ModelPickerSheet(models: models, selected: _modelId.text.trim()),
      );
      if (!mounted || selected == null) {
        return;
      }
      setState(() {
        _modelId.text = selected;
        _modelIdError = null;
        _modelFetchError = null;
      });
    } on LlmException catch (error) {
      if (mounted) {
        setState(() => _modelFetchError = error.safeMessage);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _modelFetchError = '获取模型列表失败，请稍后重试');
      }
    } finally {
      if (mounted) {
        setState(() => _fetchingModels = false);
      }
    }
  }

  LlmProfile? _persistedProfile(LlmSettingsState state) {
    final name = _nameKey(_name.text);
    final modelId = _modelId.text.trim();
    for (final profile in state.profiles) {
      if (_nameKey(profile.displayName) == name) {
        return profile.modelId.trim() == modelId ? profile : null;
      }
    }
    return null;
  }

  String _nameKey(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  /// Validates the form and builds the input. Every problem is reported on its
  /// own field, and nothing is saved or tested while a field is invalid.
  LlmProfileInput? _buildInput({
    bool forModelFetch = false,
    bool ready = true,
  }) {
    final name = _name.text.trim();
    final baseUrl = _baseUrl.text.trim();
    final endpointPath = _endpointPath.text.trim();
    final modelId = _modelId.text.trim();
    final authHeaderName = _trimToNull(_authHeaderName.text);
    final authValueTemplate = _trimToNull(_authValueTemplate.text);
    final anthropicVersion = _trimToNull(_anthropicVersion.text);
    final maxOutputTokens = int.tryParse(_maxOutputTokens.text.trim());
    final headers = _parseLines(_extraHeaders.text);
    final query = _parseLines(_extraQuery.text);
    final apiKeyText = _apiKey.text.trim();
    final apiKeyAvailable = _usingStoredKey || apiKeyText.isNotEmpty;

    final nameError = forModelFetch || !ready
        ? (name.length > _maxNameLength ? '名称不能超过 40 个字符' : null)
        : (name.isEmpty || name.length > _maxNameLength
              ? '名称需要 1-40 个字符'
              : null);
    final baseUrlError = (!ready && baseUrl.isEmpty)
        ? null
        : !_isValidBaseUrl(baseUrl)
        ? 'Base URL 必须是 http/https 绝对地址，且不带参数'
        : null;
    final modelIdError = forModelFetch || !ready
        ? null
        : (modelId.isEmpty ? '请输入模型 ID' : null);
    final apiKeyError = _loadingStoredKey || (!ready && !forModelFetch)
        ? null
        : (apiKeyAvailable ? null : '请输入 API Key');
    final endpointPathError = !ready && endpointPath.isEmpty
        ? null
        : _isValidEndpointPath(endpointPath)
        ? null
        : '端点路径必须是不以 / 开头的相对路径';
    final authHeaderError = _authHeaderProblem(
      authHeaderName,
      authValueTemplate,
    );
    final anthropicVersionError = _versionProblem(anthropicVersion);
    final maxOutputTokensError =
        maxOutputTokens == null ||
            maxOutputTokens < _minMaxOutputTokens ||
            maxOutputTokens > _maxMaxOutputTokens
        ? '最大输出 token 必须是 $_minMaxOutputTokens-$_maxMaxOutputTokens 的整数'
        : null;
    final extraHeadersError =
        headers.error ?? _extraHeadersProblem(headers.entries, authHeaderName);
    final extraQueryError = query.error ?? _extraQueryProblem(query.entries);
    final advancedInvalid =
        endpointPathError != null ||
        authHeaderError != null ||
        anthropicVersionError != null ||
        maxOutputTokensError != null ||
        extraHeadersError != null ||
        extraQueryError != null;

    setState(() {
      _nameError = nameError;
      _baseUrlError = baseUrlError;
      _modelIdError = modelIdError;
      _apiKeyError = apiKeyError;
      _endpointPathError = endpointPathError;
      _authHeaderError = authHeaderError;
      _anthropicVersionError = anthropicVersionError;
      _maxOutputTokensError = maxOutputTokensError;
      _extraHeadersError = extraHeadersError;
      _extraQueryError = extraQueryError;
    });

    if (advancedInvalid && !_advancedExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_advancedExpanded) {
          _advancedController.expand();
        }
      });
    }

    final invalid =
        nameError != null ||
        baseUrlError != null ||
        modelIdError != null ||
        apiKeyError != null ||
        endpointPathError != null ||
        authHeaderError != null ||
        anthropicVersionError != null ||
        maxOutputTokensError != null ||
        extraHeadersError != null ||
        extraQueryError != null;
    if (invalid) {
      return null;
    }

    return LlmProfileInput(
      displayName: name,
      protocol: _protocol,
      baseUrl: baseUrl,
      endpointPath: endpointPath,
      modelId: modelId,
      authHeaderName: authHeaderName,
      authValueTemplate: authValueTemplate,
      anthropicVersion: _protocol == LlmProtocol.anthropicMessages
          ? anthropicVersion ?? defaultAnthropicVersion
          : null,
      maxOutputTokens: maxOutputTokens ?? defaultMaxOutputTokens,
      extraHeaders: headers.entries,
      extraQuery: query.entries,
      isReady: ready,
    );
  }

  String? _trimToNull(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  bool _isValidBaseUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.hasAuthority &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }

  bool _isValidEndpointPath(String value) {
    if (value.isEmpty ||
        value.startsWith('/') ||
        value.contains('?') ||
        value.contains('#')) {
      return false;
    }
    final uri = Uri.tryParse(value);
    return uri != null && !uri.hasScheme && !uri.hasAuthority;
  }

  String? _authHeaderProblem(String? name, String? template) {
    if (name == null && template == null) {
      return null;
    }
    if (name == null || template == null) {
      return '认证头名称和认证值模板必须同时填写';
    }
    if (!_headerNamePattern.hasMatch(name)) {
      return '认证头名称含有非法字符';
    }
    if (!llmTemplateUsesApiKey(template)) {
      return '认证值模板必须包含 $_apiKeyPlaceholder';
    }
    return null;
  }

  String? _versionProblem(String? version) {
    if (version == null) {
      return null;
    }
    if (version.contains('\n') || version.contains('\r')) {
      return 'Anthropic 版本不能包含换行';
    }
    return null;
  }

  String? _extraHeadersProblem(
    Map<String, String> entries,
    String? authHeaderName,
  ) {
    if (entries.length > _maxExtraParameters) {
      return '额外请求头最多 $_maxExtraParameters 项';
    }
    final authKey = authHeaderName?.toLowerCase();
    final seen = <String>{};
    for (final entry in entries.entries) {
      final name = entry.key;
      if (!_headerNamePattern.hasMatch(name)) {
        return '请求头名称“$name”含有非法字符';
      }
      final lower = name.toLowerCase();
      if (lower == authKey || _reservedAuthHeaderNames.contains(lower)) {
        return '认证相关请求头请通过“认证头名称”设置';
      }
      if (!seen.add(lower)) {
        return '请求头名称“$name”重复';
      }
      if (!llmTemplateUsesApiKey(entry.value) &&
          (llmNameLooksCredentialBearing(name) ||
              llmValueLooksCredential(entry.value))) {
        return '认证类请求头必须使用 $_apiKeyPlaceholder';
      }
    }
    return null;
  }

  String? _extraQueryProblem(Map<String, String> entries) {
    if (entries.length > _maxExtraParameters) {
      return '额外 query 最多 $_maxExtraParameters 项';
    }
    for (final entry in entries.entries) {
      if (entry.key.contains(_apiKeyPlaceholder) ||
          entry.value.contains(_apiKeyPlaceholder)) {
        return '额外 query 不允许包含 $_apiKeyPlaceholder';
      }
      if (llmNameLooksCredentialBearing(entry.key) ||
          llmValueLooksCredential(entry.value)) {
        return '额外 query 不允许包含字面量认证信息';
      }
    }
    return null;
  }

  /// Parses one `name=value` pair per line. A malformed line is reported as a
  /// field error instead of being dropped, so a typo can never silently change
  /// what the request sends.
  ({Map<String, String> entries, String? error}) _parseLines(String source) {
    final entries = <String, String>{};
    for (final raw in source.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) {
        continue;
      }
      final separator = line.indexOf('=');
      if (separator <= 0) {
        return (entries: const <String, String>{}, error: '每行格式应为 name=value');
      }
      final name = line.substring(0, separator).trim();
      final value = line.substring(separator + 1).trim();
      if (entries.containsKey(name)) {
        return (entries: const <String, String>{}, error: '参数名“$name”重复');
      }
      entries[name] = value;
    }
    return (entries: entries, error: null);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(llmSettingsControllerProvider(widget.space));
    final busy =
        state.busy ||
        _loadingStoredKey ||
        _revealingStoredKey ||
        _fetchingModels;
    final status = llmStatusLine(state);
    final isAnthropic = _protocol == LlmProtocol.anthropicMessages;
    final apiKeyHelper = _loadingStoredKey
        ? '正在检查已保存的 API Key…'
        : _usingStoredKey
        ? '已保存 API Key；点击眼睛图标可查看原 Key'
        : '必填；填写后可获取模型，只保存在本机安全存储，不会写入日志或导出';

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.profile == null ? '添加文本模型' : '编辑文本模型',
                      style: AppType.title.copyWith(color: tokens.ink),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              _textField(
                fieldKey: const Key('llm-name'),
                controller: _name,
                label: '名称',
                hint: '例如：OpenAI',
                helper: '1-40 个字符，同一用户内不可重复',
                errorText: _nameError,
              ),
              _protocolField(),
              _textField(
                fieldKey: const Key('llm-base-url'),
                controller: _baseUrl,
                label: 'Base URL',
                hint: _presetFor(_protocol).baseUrl,
                errorText: _baseUrlError,
              ),
              // Warn about a cleartext base URL without blocking the save: a
              // local gateway is a legitimate target. The listenable keeps the
              // warning in step with the field while the user types.
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _baseUrl,
                builder: (context, value, _) {
                  if (!usesCleartextHttp(value.text)) {
                    return const SizedBox.shrink();
                  }
                  return const CleartextHttpWarning();
                },
              ),
              _textField(
                fieldKey: const Key('llm-api-key'),
                controller: _apiKey,
                label: 'API Key *',
                hint: '输入 API Key',
                helper: apiKeyHelper,
                errorText: _apiKeyError,
                obscureText: _obscureKey,
                onTap: _apiKeyIsStoredMask
                    ? () {
                        _apiKey.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _apiKey.text.length,
                        );
                      }
                    : null,
                onChanged: _onApiKeyChanged,
                suffixIcon: IconButton(
                  tooltip: _obscureKey ? '显示 API Key' : '隐藏 API Key',
                  onPressed: busy ? null : _toggleApiKeyVisibility,
                  icon: Icon(
                    _obscureKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _baseUrl,
                builder: (context, value, _) {
                  if (isMimoTextBaseUrl(value.text)) {
                    return _mimoModelField(busy: busy);
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const Key('llm-fetch-models'),
                            onPressed: busy ? null : _fetchModels,
                            icon: _fetchingModels
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.cloud_download_outlined),
                            label: Text(
                              _fetchingModels ? '正在获取模型…' : '从服务端获取模型',
                            ),
                          ),
                        ),
                      ),
                      if (_modelFetchError != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.md),
                          child: LlmStatusBanner(
                            message: _modelFetchError!,
                            isError: true,
                          ),
                        ),
                      _textField(
                        fieldKey: const Key('llm-model'),
                        controller: _modelId,
                        label: '模型 ID',
                        hint: '获取后自动填入，也可手动输入',
                        helper: '模型列表由当前 Base URL 与 API Key 决定',
                        errorText: _modelIdError,
                      ),
                    ],
                  );
                },
              ),
              ExpansionTile(
                key: const Key('llm-advanced-settings'),
                controller: _advancedController,
                initiallyExpanded: _advancedExpanded,
                maintainState: true,
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text(
                  '高级设置',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                subtitle: Text(
                  '一般不需要修改。切换协议时，没有填写过的字段会套用对应预设。',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
                onExpansionChanged: (expanded) {
                  setState(() => _advancedExpanded = expanded);
                },
                children: [
                  const SizedBox(height: AppSpacing.md),
                  _textField(
                    fieldKey: const Key('llm-endpoint-path'),
                    controller: _endpointPath,
                    label: '端点路径',
                    hint: _presetFor(_protocol).endpointPath,
                    errorText: _endpointPathError,
                  ),
                  _textField(
                    fieldKey: const Key('llm-auth-header'),
                    controller: _authHeaderName,
                    label: '认证头名称',
                    hint: 'Authorization',
                    helper: '留空表示不发送认证头',
                    errorText: _authHeaderError,
                  ),
                  _textField(
                    fieldKey: const Key('llm-auth-template'),
                    controller: _authValueTemplate,
                    label: '认证值模板',
                    hint: 'Bearer {{apiKey}}',
                    helper: '必须包含 $_apiKeyPlaceholder；只保存模板',
                    errorText: _authHeaderError,
                  ),
                  if (isAnthropic)
                    _textField(
                      fieldKey: const Key('llm-anthropic-version'),
                      controller: _anthropicVersion,
                      label: 'Anthropic 版本',
                      hint: defaultAnthropicVersion,
                      errorText: _anthropicVersionError,
                    ),
                  _textField(
                    fieldKey: const Key('llm-max-tokens'),
                    controller: _maxOutputTokens,
                    label: '最大输出 token',
                    enabled: isAnthropic,
                    keyboardType: TextInputType.number,
                    helper: isAnthropic
                        ? 'Anthropic 请求必填，范围 $_minMaxOutputTokens-$_maxMaxOutputTokens'
                        : 'OpenAI 兼容协议不发送该参数',
                    errorText: _maxOutputTokensError,
                  ),
                  _textField(
                    fieldKey: const Key('llm-extra-headers'),
                    controller: _extraHeaders,
                    label: '额外请求头',
                    hint: '每行一个 name=value',
                    maxLines: 4,
                    errorText: _extraHeadersError,
                  ),
                  _textField(
                    fieldKey: const Key('llm-extra-query'),
                    controller: _extraQuery,
                    label: '额外 query',
                    hint: '每行一个 name=value；认证信息请使用认证头模板',
                    maxLines: 4,
                    errorText: _extraQueryError,
                  ),
                ],
              ),
              if (status != null) ...[
                const SizedBox(height: AppSpacing.sm),
                LlmStatusBanner(
                  message: status.message,
                  isError: status.isError,
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('llm-save-draft'),
                      onPressed: busy ? null : () => _save(activate: false),
                      child: const Text('保存草稿'),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: FilledButton(
                      key: const Key('llm-save'),
                      onPressed: busy ? null : () => _save(activate: true),
                      child: const Text('保存并启用'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mimoModelField({required bool busy}) {
    final current = _modelId.text.trim();
    final options = <String>[
      ...mimoTextModels,
      if (current.isNotEmpty && !mimoTextModels.contains(current)) current,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: '模型 ID',
          helperText: 'MiMo 按量付费模型，默认 $mimoDefaultTextModel',
          errorText: _modelIdError,
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const Key('llm-mimo-model'),
            value: current.isEmpty ? null : current,
            hint: const Text('选择模型'),
            isDense: true,
            isExpanded: true,
            items: [
              for (final model in options)
                DropdownMenuItem<String>(value: model, child: Text(model)),
            ],
            onChanged: busy
                ? null
                : (value) {
                    if (value == null) {
                      return;
                    }
                    setState(() {
                      _modelId.text = value;
                      _modelIdError = null;
                    });
                  },
          ),
        ),
      ),
    );
  }

  Widget _protocolField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: InputDecorator(
        decoration: const InputDecoration(labelText: '协议'),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<LlmProtocol>(
            key: const Key('llm-protocol'),
            value: _protocol,
            isDense: true,
            isExpanded: true,
            items: const [
              DropdownMenuItem(
                value: LlmProtocol.openAiChatCompletions,
                child: Text('OpenAI Chat Completions'),
              ),
              DropdownMenuItem(
                value: LlmProtocol.anthropicMessages,
                child: Text('Anthropic Messages'),
              ),
              DropdownMenuItem(
                value: LlmProtocol.openAiResponses,
                child: Text('OpenAI Responses'),
              ),
            ],
            onChanged: _onProtocolChanged,
          ),
        ),
      ),
    );
  }

  Widget _textField({
    required Key fieldKey,
    required TextEditingController controller,
    required String label,
    String? hint,
    String? helper,
    String? errorText,
    bool obscureText = false,
    bool enabled = true,
    Widget? suffixIcon,
    TextInputType? keyboardType,
    int maxLines = 1,
    VoidCallback? onTap,
    ValueChanged<String>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: TextField(
        key: fieldKey,
        controller: controller,
        enabled: enabled,
        obscureText: obscureText,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: keyboardType,
        maxLines: obscureText ? 1 : maxLines,
        onTap: onTap,
        onChanged: onChanged,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          helperText: helper,
          errorText: errorText,
          suffixIcon: suffixIcon,
        ),
      ),
    );
  }
}

class _ModelPickerSheet extends StatefulWidget {
  const _ModelPickerSheet({required this.models, required this.selected});

  final List<String> models;
  final String selected;

  @override
  State<_ModelPickerSheet> createState() => _ModelPickerSheetState();
}

class _ModelPickerSheetState extends State<_ModelPickerSheet> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final query = _search.text.trim().toLowerCase();
    final visible = query.isEmpty
        ? widget.models
        : widget.models
              .where((model) => model.toLowerCase().contains(query))
              .toList(growable: false);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.78,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('选择模型', style: AppType.headline.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '从服务端返回的模型中选择一个，也可以返回后手动输入。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('llm-model-search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: '搜索模型',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              if (visible.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
                  child: Text(
                    '没有匹配的模型。',
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final model = visible[index];
                      return ListTile(
                        key: Key('llm-model-option-$model'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(model),
                        trailing: model == widget.selected
                            ? Icon(Icons.check_circle, color: tokens.primary)
                            : null,
                        onTap: () => Navigator.of(context).pop(model),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
