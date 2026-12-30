part of 'settings_tab.dart';

class _AiSettingsDraft {
  const _AiSettingsDraft({
    required this.provider,
    required this.scope,
    required this.endpoint,
    required this.apiKey,
    required this.model,
    required this.prompt,
    required this.glossary,
    required this.fallbackToGoogle,
    required this.clearStoredApiKey,
    required this.validateCustom,
  });

  final TranslationProviderKind provider;
  final CustomTranslationScope scope;
  final String endpoint;
  final String apiKey;
  final String model;
  final String prompt;
  final String glossary;
  final bool fallbackToGoogle;
  final bool clearStoredApiKey;
  final bool validateCustom;
}

class _AiSettingsControls extends ConsumerStatefulWidget {
  const _AiSettingsControls({
    required this.buildSections,
    this.onRegisterLeaveGuard,
    this.initialDraft,
    this.onPreserveDraft,
  });

  final Widget Function(List<_SettingsSectionCard>) buildSections;
  final _RegisterLeaveGuard? onRegisterLeaveGuard;
  final _AiSettingsDraft? initialDraft;
  final ValueChanged<_AiSettingsDraft?>? onPreserveDraft;

  @override
  ConsumerState<_AiSettingsControls> createState() =>
      _AiSettingsControlsState();
}

class _AiSettingsControlsState extends ConsumerState<_AiSettingsControls> {
  late final SettingsRepository _settingsRepo;
  late TranslationProviderKind _provider;
  late CustomTranslationScope _scope;
  late final TextEditingController _endpoint;
  late final TextEditingController _apiKey;
  late final TextEditingController _model;
  late final TextEditingController _prompt;
  late final TextEditingController _glossary;
  bool _fallbackToGoogle = false;
  bool _obscureApiKey = true;
  bool _clearStoredApiKey = false;
  bool _saving = false;
  bool _validateCustom = false;
  bool _fetchingModels = false;
  bool _testing = false;
  bool _allowPop = false;
  bool _confirmingLeave = false;
  bool _discarded = false;
  CustomTranslationTestOutcome? _testOutcome;

  SettingsRepository get _settings => ref.read(settingsRepositoryProvider);

  bool _hasUnsavedChanges(TranslationServiceSettings saved) {
    if (_provider != TranslationProviderKind.openAiCompatible) return false;
    return _provider != saved.provider ||
        _scope != saved.scope ||
        _endpoint.text.trim() != saved.apiBaseUrl ||
        _model.text.trim() != saved.model ||
        normalizeCustomTranslationPrompt(_prompt.text) != saved.customPrompt ||
        _glossary.text.trim() != saved.glossary ||
        _fallbackToGoogle != saved.fallbackToGoogleOnLlmFailure ||
        _apiKey.text.trim().isNotEmpty ||
        _clearStoredApiKey;
  }

  _AiSettingsDraft _captureDraft() => _AiSettingsDraft(
    provider: _provider,
    scope: _scope,
    endpoint: _endpoint.text,
    apiKey: _apiKey.text,
    model: _model.text,
    prompt: _prompt.text,
    glossary: _glossary.text,
    fallbackToGoogle: _fallbackToGoogle,
    clearStoredApiKey: _clearStoredApiKey,
    validateCustom: _validateCustom,
  );

  Future<bool> _confirmLeaveIfNeeded() async {
    if (_confirmingLeave) return false;
    if (!_hasUnsavedChanges(_settings.translationSettings)) {
      _discarded = true;
      widget.onPreserveDraft?.call(null);
      return true;
    }
    _confirmingLeave = true;
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final discard = await _confirmDiscardUnsavedChanges(context, i18n);
      if (discard) {
        _discarded = true;
        widget.onPreserveDraft?.call(null);
      }
      return discard;
    } finally {
      _confirmingLeave = false;
    }
  }

  static bool _sameTranslationEndpoint(String a, String b) {
    final normA =
        TranslationServiceSettings.resolveChatCompletionsUri(a)?.toString() ??
        a.trim();
    final normB =
        TranslationServiceSettings.resolveChatCompletionsUri(b)?.toString() ??
        b.trim();
    return normA == normB;
  }

  ({String endpoint, String apiKey, bool useSavedKey}) get _draftConnection => (
    endpoint: _endpoint.text.trim(),
    apiKey: _apiKey.text.trim(),
    useSavedKey:
        !_clearStoredApiKey &&
        _sameTranslationEndpoint(
          _endpoint.text,
          _settings.translationSettings.apiBaseUrl,
        ),
  );

  void _clearTestOutcome() {
    if (_testOutcome != null) setState(() => _testOutcome = null);
  }

  @override
  void initState() {
    super.initState();
    _settingsRepo = _settings;
    final initial = _settingsRepo.translationSettings;
    final draft = widget.initialDraft;
    final language = ref.read(appLanguageProviderInstanceProvider).language;
    _provider = draft?.provider ?? initial.provider;
    _scope = draft?.scope ?? initial.scope;
    _endpoint = TextEditingController(
      text: draft?.endpoint ?? initial.apiBaseUrl,
    );
    _apiKey = TextEditingController(text: draft?.apiKey ?? '');
    _model = TextEditingController(text: draft?.model ?? initial.model);
    _prompt = TextEditingController(
      text: draft?.prompt ?? initial.effectivePrompt(language),
    );
    _glossary = TextEditingController(
      text: draft?.glossary ?? initial.glossary,
    );
    _fallbackToGoogle =
        draft?.fallbackToGoogle ?? initial.fallbackToGoogleOnLlmFailure;
    _clearStoredApiKey = draft?.clearStoredApiKey ?? false;
    _validateCustom = draft?.validateCustom ?? false;
    widget.onRegisterLeaveGuard?.call(this, _confirmLeaveIfNeeded);
  }

  @override
  void didUpdateWidget(covariant _AiSettingsControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterLeaveGuard != widget.onRegisterLeaveGuard) {
      oldWidget.onRegisterLeaveGuard?.call(this, null);
      widget.onRegisterLeaveGuard?.call(this, _confirmLeaveIfNeeded);
    }
  }

  @override
  void dispose() {
    widget.onRegisterLeaveGuard?.call(this, null);
    if (!_discarded && _hasUnsavedChanges(_settingsRepo.translationSettings)) {
      widget.onPreserveDraft?.call(_captureDraft());
    } else {
      widget.onPreserveDraft?.call(null);
    }
    for (final controller in [_endpoint, _apiKey, _model, _prompt, _glossary]) {
      controller.dispose();
    }
    super.dispose();
  }

  String _languageTarget(AppLanguage language) => switch (language) {
    AppLanguage.zh => 'zh-CN',
    AppLanguage.en => 'en',
    AppLanguage.ja => 'ja',
  };

  TranslationServiceSettings _draftSettings(TranslationServiceSettings saved) =>
      saved.copyWith(
        provider: _provider,
        scope: _scope,
        apiBaseUrl: _endpoint.text.trim(),
        model: _model.text.trim(),
        customPrompt: normalizeCustomTranslationPrompt(_prompt.text),
        glossary: _glossary.text.trim(),
        fallbackToGoogleOnLlmFailure: _fallbackToGoogle,
      );

  String _failureKey(TextTranslationFailure failure) => switch (failure) {
    TextTranslationFailure.unavailable => 'work_translation_unavailable',
    TextTranslationFailure.invalidResponse =>
      'work_translation_invalid_response',
    TextTranslationFailure.rateLimited => 'work_translation_rate_limited',
    TextTranslationFailure.unusualTraffic => 'work_translation_unusual_traffic',
    TextTranslationFailure.unauthorized => 'work_translation_unauthorized',
    TextTranslationFailure.misconfigured => 'work_translation_misconfigured',
  };

  Future<void> _selectProvider(
    TranslationProviderKind provider,
    TranslationServiceSettings saved,
  ) async {
    if (_saving || _provider == provider) return;
    if (provider == TranslationProviderKind.google) {
      setState(() {
        _saving = true;
        _testOutcome = null;
      });
      try {
        final ok = await saveSettingsWithFeedback(
          context,
          () => _settings.setTranslationSettings(
            saved.copyWith(provider: TranslationProviderKind.google),
          ),
        );
        if (ok && mounted) {
          widget.onPreserveDraft?.call(null);
          setState(() => _provider = TranslationProviderKind.google);
        }
      } finally {
        if (mounted) setState(() => _saving = false);
      }
      return;
    }
    setState(() {
      _provider = provider;
      _validateCustom = false;
      _testOutcome = null;
    });
  }

  Future<void> _applyCustomSettings(TranslationServiceSettings saved) async {
    if (_saving) return;
    setState(() {
      _validateCustom = true;
      _testOutcome = null;
    });
    final candidate = _draftSettings(
      saved,
    ).copyWith(provider: TranslationProviderKind.openAiCompatible);
    try {
      candidate.validate();
    } on FormatException {
      return;
    }
    setState(() => _saving = true);
    try {
      final ok = await saveSettingsWithFeedback(
        context,
        () => _settings.setTranslationSettings(
          candidate,
          apiKey: _apiKey.text,
          clearApiKey: _clearStoredApiKey && _apiKey.text.trim().isEmpty,
        ),
      );
      if (ok && mounted) {
        widget.onPreserveDraft?.call(null);
        setState(() {
          _apiKey.clear();
          _clearStoredApiKey = false;
          _validateCustom = false;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _fetchModels() async {
    if (_fetchingModels || _saving) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final translations = ref.read(textTranslationServiceProvider);
    final revision = translations.configurationRevision.value;
    final connection = _draftConnection;
    bool isCurrentDraft() =>
        revision == translations.configurationRevision.value &&
        _provider == TranslationProviderKind.openAiCompatible &&
        connection == _draftConnection;
    if (TranslationServiceSettings.resolveModelsUri(connection.endpoint) ==
        null) {
      setState(() => _validateCustom = true);
      return;
    }
    setState(() => _fetchingModels = true);
    final List<String> models;
    try {
      models = await translations.fetchAvailableModels(
        apiBaseUrl: connection.endpoint,
        apiKey: connection.apiKey,
        useSavedApiKeyIfEmpty: connection.useSavedKey,
      );
    } on TextTranslationFailure catch (failure) {
      if (!mounted || !isCurrentDraft()) return;
      showAppSnackBar(
        context,
        i18n.tr(_failureKey(failure)),
        tone: AppFeedbackTone.warning,
      );
      return;
    } finally {
      if (mounted && _fetchingModels) {
        setState(() => _fetchingModels = false);
      }
    }
    if (!mounted || !isCurrentDraft()) return;
    if (models.isEmpty) {
      showAppSnackBar(
        context,
        i18n.tr('translation_models_empty'),
        tone: AppFeedbackTone.warning,
      );
      return;
    }
    final selectedModel = _model.text.trim();
    final selected = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: i18n.tr('translation_select_model_title'),
        icon: Icons.auto_awesome_outlined,
        content: Theme(
          data: AppEntryInkWell.entryTheme(dialogContext),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: ListView.builder(
              shrinkWrap: true,
              addAutomaticKeepAlives: false,
              itemCount: models.length,
              itemBuilder: (context, index) {
                final item = models[index];
                return ListTile(
                  dense: true,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(dialogContext).radiusCard,
                    ),
                  ),
                  title: Text(
                    item,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: item == selectedModel
                      ? Icon(
                          Icons.check_rounded,
                          color: Theme.of(dialogContext).colorScheme.primary,
                        )
                      : null,
                  onTap: () => Navigator.pop(dialogContext, item),
                );
              },
            ).withWindowsSmoothScroll(),
          ),
        ),
        actions: AppDialogActions(
          children: [
            AppSecondaryButton(
              onPressed: () => Navigator.pop(dialogContext),
              label: i18n.tr('cancel'),
            ),
          ],
        ),
      ),
    );
    if (mounted && isCurrentDraft() && selected != null) {
      setState(() {
        _model.text = selected;
        _testOutcome = null;
      });
    }
  }

  Future<void> _testTranslation(TranslationServiceSettings saved) async {
    if (_testing || _saving) return;
    setState(() {
      _validateCustom = true;
      _testing = true;
      _testOutcome = null;
    });
    final candidate = _draftSettings(
      saved,
    ).copyWith(provider: TranslationProviderKind.openAiCompatible);
    if (!candidate.isCustomReady) {
      setState(() => _testing = false);
      return;
    }
    final connection = _draftConnection;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final language = i18n.language;
    final translations = ref.read(textTranslationServiceProvider);
    final revision = translations.configurationRevision.value;
    try {
      final outcome = await translations.testCustomConfiguration(
        settings: candidate,
        apiKey: connection.apiKey,
        useSavedApiKeyIfEmpty: connection.useSavedKey,
        target: _languageTarget(language),
      );
      if (mounted &&
          revision == translations.configurationRevision.value &&
          connection == _draftConnection &&
          language == i18n.language &&
          candidate == _draftSettings(_settings.translationSettings)) {
        setState(() => _testOutcome = outcome);
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    ref.listen(
      appLanguageStateProvider.select((state) => state.value?.language),
      (previous, next) {
        _clearTestOutcome();
        if (next != null &&
            _prompt.text.trim().isNotEmpty &&
            normalizeCustomTranslationPrompt(_prompt.text).isEmpty) {
          _prompt.text = defaultAsmrTranslationPrompt(next);
        }
      },
    );
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final (savedTranslation, selectedAsrId) = ref.watch(
      settingsStateProvider.select(
        (state) => (
          state.value?.translationSettings ?? _settings.translationSettings,
          state.value?.selectedAsrModelId ?? _settings.selectedAsrModelId,
        ),
      ),
    );
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    final activeAsr = SubtitleModelStore.resolveAsrModel(selectedAsrId);
    final unavailableReason = subtitleGenerationUnavailableReason;
    final isCustom = _provider == TranslationProviderKind.openAiCompatible;
    final providerLabels = <TranslationProviderKind, String>{
      TranslationProviderKind.google: i18n.tr('translation_provider_google'),
      TranslationProviderKind.openAiCompatible: i18n.tr(
        'translation_provider_custom',
      ),
    };
    final scopeLabels = <CustomTranslationScope, String>{
      CustomTranslationScope.scriptAndSubtitles: i18n.tr(
        'translation_scope_script_subtitles',
      ),
      CustomTranslationScope.all: i18n.tr('translation_scope_all'),
    };
    final inlineActionStyle = appCompactTextButtonStyle(
      textStyle: theme.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
    final needsSurfaceBorder =
        tokens.highContrast ||
        tokens.pureBlack ||
        MediaQuery.highContrastOf(context);
    Widget cardBlock(
      Widget child, {
      EdgeInsets padding = const EdgeInsets.all(16),
    }) {
      return Padding(padding: padding, child: child);
    }

    bool isEndpointInvalid() =>
        TranslationServiceSettings.resolveChatCompletionsUri(_endpoint.text) ==
        null;
    bool isModelInvalid() => _model.text.trim().isEmpty;

    final sections = widget.buildSections([
      _SettingsSectionCard(
        title: i18n.tr('settings_group_translation_service'),
        children: [
          _settingsChoice<TranslationProviderKind>(
            key: const ValueKey('translation_provider_tile'),
            leading: _settingsIcon(Icons.translate_rounded, cs.primary),
            title: i18n.tr('translation_provider'),
            value: _provider,
            values: TranslationProviderKind.values,
            labelFor: (provider) => providerLabels[provider]!,
            onChanged: _saving
                ? null
                : (value) =>
                      unawaited(_selectProvider(value, savedTranslation)),
          ),
          if (isCustom) ...[
            _settingsChoice<CustomTranslationScope>(
              key: const ValueKey('translation_scope_tile'),
              leading: _settingsIcon(Icons.layers_outlined, cs.primary),
              title: i18n.tr('translation_scope_label'),
              value: _scope,
              values: CustomTranslationScope.values,
              labelFor: (scope) => scopeLabels[scope]!,
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                      _scope = value;
                      _testOutcome = null;
                    }),
            ),
            cardBlock(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: Theme.of(context).platform ==
                            TargetPlatform.android
                        ? 0
                        : 8,
                    children: [
                      for (final template in kBuiltInTranslationProfileTemplates)
                        appNoPointerInkTheme(
                          context: context,
                          androidPressHighlight: true,
                          child: ActionChip(
                            key: ValueKey('translation_template_${template.id}'),
                            materialTapTargetSize:
                                AppControlMetrics.compactTapTargetSize(
                                  Theme.of(context).platform,
                                ),
                            label: Text(template.name),
                            onPressed: _saving
                                ? null
                                : () => setState(() {
                                    if (TranslationServiceSettings
                                            .resolveChatCompletionsUri(
                                              _endpoint.text,
                                            ) !=
                                        TranslationServiceSettings
                                            .resolveChatCompletionsUri(
                                              template.apiBaseUrl,
                                            )) {
                                      _apiKey.clear();
                                    }
                                    _endpoint.text = template.apiBaseUrl;
                                    _model.text = template.model;
                                    _testOutcome = null;
                                  }),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ListenableBuilder(
                    listenable: _endpoint,
                    builder: (context, _) => _settingsTextField(
                      key: const ValueKey('translation_endpoint_field'),
                      controller: _endpoint,
                      onChanged: (_) => _clearTestOutcome(),
                      enabled: !_saving,
                      label: i18n.tr('translation_api_endpoint'),
                      hint: kDefaultOllamaApiBaseUrl,
                      error: _validateCustom && isEndpointInvalid()
                          ? i18n.tr('network_invalid_value')
                          : null,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ListenableBuilder(
                    listenable: Listenable.merge([_apiKey, _endpoint]),
                    builder: (context, _) {
                      final keyVal = _apiKey.value;
                      final hasStoredKey =
                          savedTranslation.apiKeyConfigured &&
                          !_clearStoredApiKey &&
                          _sameTranslationEndpoint(
                            _endpoint.text,
                            savedTranslation.apiBaseUrl,
                          );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _settingsTextField(
                            key: const ValueKey('translation_api_key_field'),
                            controller: _apiKey,
                            onChanged: (_) => _clearTestOutcome(),
                            enabled: !_saving,
                            obscure: _obscureApiKey,
                            label: i18n.tr('translation_api_key'),
                            hint: i18n.tr(
                              hasStoredKey
                                  ? 'translation_api_key_keep'
                                  : 'translation_api_key_optional_hint',
                            ),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hasStoredKey && keyVal.text.isEmpty)
                                  IconButton(
                                    key: const ValueKey(
                                      'translation_clear_api_key',
                                    ),
                                    style: appCompactIconButtonStyle(
                                      size:
                                          AppControlMetrics.compactIconButtonSize,
                                      platform: Theme.of(context).platform,
                                    ),
                                    tooltip: i18n.tr(
                                      'translation_api_key_clear',
                                    ),
                                    onPressed: _saving
                                        ? null
                                        : () => setState(() {
                                            _clearStoredApiKey = true;
                                            _testOutcome = null;
                                          }),
                                    icon: const Icon(Icons.clear_rounded),
                                  ),
                                _secretVisibilityButton(
                                  i18n,
                                  _obscureApiKey,
                                  _saving
                                      ? null
                                      : () => setState(
                                          () =>
                                              _obscureApiKey = !_obscureApiKey,
                                        ),
                                ),
                              ],
                            ),
                          ),
                          if (_clearStoredApiKey && keyVal.text.isEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              i18n.tr('translation_api_key_will_clear'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.warning,
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final modelField =
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _model,
                            builder: (context, _, _) => _settingsTextField(
                              key: const ValueKey('translation_model_field'),
                              controller: _model,
                              onChanged: (_) => _clearTestOutcome(),
                              enabled: !_saving,
                              label: i18n.tr('translation_model_name'),
                              hint: 'qwen2.5:7b / gpt-4o-mini',
                              error: _validateCustom && isModelInvalid()
                                  ? i18n.tr('network_invalid_value')
                                  : null,
                            ),
                          );
                      final fetchButton = FilledButton.tonal(
                        key: const ValueKey('translation_fetch_models_button'),
                        style: _settingsCompactTonalButtonStyle(
                          context,
                          height:
                              theme
                                  .inputDecorationTheme
                                  .constraints
                                  ?.minHeight ??
                              44,
                        ),
                        onPressed: _saving || _fetchingModels
                            ? null
                            : _fetchModels,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: AppLoadingTitle(
                            loading: _fetchingModels,
                            child: Text(i18n.tr('translation_fetch_models')),
                          ),
                        ),
                      );
                      return Row(
                        spacing: AppSpacing.xs,
                        children: [
                          Expanded(child: modelField),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: constraints.maxWidth * 0.42,
                            ),
                            child: fetchButton,
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            cardBlock(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _prompt,
                    builder: (context, promptVal, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          key: const ValueKey('translation_prompt_field'),
                          contextMenuBuilder: buildAppEditableTextMenu,
                          controller: _prompt,
                          onChanged: (_) => _clearTestOutcome(),
                          enabled: !_saving,
                          minLines: 3,
                          maxLines: 5,
                          decoration: InputDecoration(
                            labelText: i18n.tr('translation_custom_prompt'),
                            hintText: i18n.tr(
                              'translation_prompt_default_hint',
                            ),
                            alignLabelWithHint: true,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 4,
                          children: [
                            TextButton(
                              key: const ValueKey(
                                'translation_prompt_fill_default',
                              ),
                              style: inlineActionStyle,
                              onPressed: _saving
                                  ? null
                                  : () => setState(() {
                                      _prompt.text =
                                          defaultAsmrTranslationPrompt(
                                            i18n.language,
                                          );
                                      _testOutcome = null;
                                    }),
                              child: Text(
                                i18n.tr('translation_prompt_fill_default'),
                              ),
                            ),
                            if (promptVal.text.trim().isNotEmpty)
                              TextButton(
                                key: const ValueKey('translation_prompt_reset'),
                                style: inlineActionStyle,
                                onPressed: _saving
                                    ? null
                                    : () => setState(() {
                                        _prompt.clear();
                                        _testOutcome = null;
                                      }),
                                child: Text(i18n.tr('restore_default')),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('translation_glossary_field'),
                    contextMenuBuilder: buildAppEditableTextMenu,
                    controller: _glossary,
                    onChanged: (_) => _clearTestOutcome(),
                    enabled: !_saving,
                    minLines: 2,
                    maxLines: 4,
                    decoration: InputDecoration(
                      labelText: i18n.tr('translation_glossary_label'),
                      hintText: i18n.tr('translation_glossary_hint'),
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    key: const ValueKey('translation_fallback_google_switch'),
                    contentPadding: AppControlMetrics.modalTilePadding,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppDesignTokens.of(context).radiusCard,
                      ),
                    ),
                    title: Text(i18n.tr('translation_fallback_google')),
                    value: _fallbackToGoogle,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() {
                            _fallbackToGoogle = value;
                            _testOutcome = null;
                          }),
                  ),
                  const SizedBox(height: 12),
                  ListenableBuilder(
                    listenable: Listenable.merge([
                      _endpoint,
                      _apiKey,
                      _model,
                      _prompt,
                      _glossary,
                    ]),
                    builder: (context, _) {
                      final hasUnsaved = _hasUnsavedChanges(savedTranslation);
                      return AnimatedSectionReveal(
                        visible: hasUnsaved,
                        builder: (context) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            children: [
                              Icon(
                                Icons.info_outline_rounded,
                                size: 16,
                                color: tokens.warning,
                              ),
                              const SizedBox(width: AppSpacing.tight),
                              Expanded(
                                child: Text(
                                  i18n.tr('translation_unsaved_changes'),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: tokens.warning,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AppConnectionTestButton(
                          key: const ValueKey('translation_test_button'),
                          tooltip: i18n.tr('translation_test_connection'),
                          isTesting: _testing,
                          onPressed: _saving
                              ? null
                              : () => _testTranslation(savedTranslation),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: AppPrimaryButton(
                            key: const ValueKey('translation_save_button'),
                            label: i18n.tr('translation_apply_settings'),
                            isLoading: _saving,
                            onPressed: _saving
                                ? null
                                : () => _applyCustomSettings(savedTranslation),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_testOutcome case final outcome?) ...[
                    const SizedBox(height: 12),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: (outcome.isSuccess ? tokens.success : cs.error)
                            .withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(
                          tokens.radiusControl,
                        ),
                        border: needsSurfaceBorder
                            ? Border.all(
                                color:
                                    (outcome.isSuccess
                                            ? tokens.success
                                            : cs.error)
                                        .withValues(
                                          alpha: tokens.standardBorderAlpha,
                                        ),
                              )
                            : null,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                outcome.isSuccess
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.error_outline_rounded,
                                size: 16,
                                color: outcome.isSuccess
                                    ? tokens.success
                                    : cs.error,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SelectableText(
                                key: const ValueKey('translation_test_result'),
                                contextMenuBuilder: buildAppEditableTextMenu,
                                outcome.isSuccess
                                    ? i18n.tr('translation_test_success', {
                                        'ms':
                                            '${outcome.elapsedMilliseconds ?? 0}',
                                        'sample': outcome.sampleTranslation!,
                                      })
                                    : i18n.tr(_failureKey(outcome.failure!)),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: outcome.isSuccess
                                      ? tokens.success
                                      : cs.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
      _SettingsSectionCard(
        title: i18n.tr('settings_group_speech_models'),
        children: [
          if (unavailableReason != null)
            cardBlock(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              Text(
                i18n.tr(unavailableReason),
                style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
              ),
            ),
          ListTile(
            enabled: unavailableReason == null,
            leading: _settingsIcon(
              Icons.graphic_eq_rounded,
              unavailableReason == null
                  ? cs.primary
                  : cs.onSurface.withValues(alpha: 0.38),
            ),
            title: _settingsDropdownRow(
              label: _settingsTitle(
                i18n.tr('asr_active_model_label'),
                color: unavailableReason == null
                    ? null
                    : cs.onSurface.withValues(alpha: 0.38),
              ),
              dropdown: _settingsDropdown<String>(
                value: activeAsr.id,
                onChanged: unavailableReason != null
                    ? null
                    : (value) {
                        if (value == null) return;
                        unawaited(
                          saveSettingsWithFeedback(
                            context,
                            () => _settings.setSelectedAsrModelId(value),
                          ),
                        );
                      },
                items: [
                  for (final item in SubtitleModelStore.builtInAsrModels)
                    DropdownMenuItem<String>(
                      value: item.id,
                      child: _settingsDropdownText(i18n.tr(item.titleKey)),
                    ),
                ],
              ),
            ),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          _LocalSubtitleModelManageTile(
            tileKey: const ValueKey('manage_asr_model_tile'),
            icon: Icons.record_voice_over_outlined,
            title: i18n.tr(activeAsr.titleKey),
            description: activeAsr.descriptionKey == null
                ? null
                : i18n.tr(activeAsr.descriptionKey!),
            specs: activeAsr.bundleSpecs,
            subtitles: subtitles,
            taskKind: SubtitleDraftKind.transcription,
            unavailable: unavailableReason != null,
            onDelete: () => subtitles.modelStore.deleteAsrModel(activeAsr),
          ),
          _LocalSubtitleModelManageTile(
            tileKey: const ValueKey('manage_ctc_model_tile'),
            icon: Icons.subtitles_outlined,
            title: i18n.tr('subtitle_ctc_model_title'),
            specs: const <SubtitleModelSpec>[SubtitleModelStore.japaneseCtc],
            subtitles: subtitles,
            taskKind: SubtitleDraftKind.script,
            unavailable: unavailableReason != null,
            onDelete: () => subtitles.modelStore.deleteBundle(
              const <SubtitleModelSpec>[SubtitleModelStore.japaneseCtc],
            ),
          ),
        ],
      ),
    ]);
    return ListenableBuilder(
      listenable: Listenable.merge([_endpoint, _apiKey, _model, _prompt]),
      child: sections,
      builder: (context, child) {
        final hasUnsaved = _hasUnsavedChanges(savedTranslation);
        return PopScope(
          canPop: _allowPop || !hasUnsaved,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            unawaited(() async {
              final discard = await _confirmLeaveIfNeeded();
              if (!discard || !mounted) return;
              setState(() => _allowPop = true);
              Navigator.of(this.context).pop();
            }());
          },
          child: child!,
        );
      },
    );
  }
}

class _LocalSubtitleModelManageTile extends ConsumerStatefulWidget {
  const _LocalSubtitleModelManageTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    this.description,
    required this.specs,
    required this.subtitles,
    required this.taskKind,
    required this.unavailable,
    required this.onDelete,
  });

  final Key tileKey;
  final IconData icon;
  final String title;
  final String? description;
  final List<SubtitleModelSpec> specs;
  final PlaybackSubtitleService subtitles;
  final SubtitleDraftKind taskKind;
  final bool unavailable;
  final Future<int> Function() onDelete;

  @override
  ConsumerState<_LocalSubtitleModelManageTile> createState() =>
      _LocalSubtitleModelManageTileState();
}

class _LocalSubtitleModelManageTileState
    extends ConsumerState<_LocalSubtitleModelManageTile> {
  late Future<SubtitleModelStatus> _statusFuture;
  bool _deleting = false;
  late Listenable _mergedListenable;
  late int _modelRevision;
  late bool _inUse;
  late SubtitleModelDownloadSnapshot _progress;

  SubtitleModelStore get _store => widget.subtitles.modelStore;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([widget.subtitles, _store]);
    _mergedListenable.addListener(_handleStoreChanged);
    _bindModelState();
  }

  @override
  void didUpdateWidget(covariant _LocalSubtitleModelManageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.subtitles, widget.subtitles) ||
        !listEquals(oldWidget.specs, widget.specs)) {
      _mergedListenable.removeListener(_handleStoreChanged);
      _mergedListenable = Listenable.merge([widget.subtitles, _store]);
      _mergedListenable.addListener(_handleStoreChanged);
      _bindModelState();
    }
  }

  @override
  void dispose() {
    _mergedListenable.removeListener(_handleStoreChanged);
    super.dispose();
  }

  void _handleStoreChanged() {
    if (!mounted) return;
    final revision = _store.bundleRevision(widget.specs);
    final progress = _store.bundleSnapshot(widget.specs);
    final inUse = widget.subtitles.isModelTaskRunningFor(widget.taskKind);
    if (revision == _modelRevision &&
        inUse == _inUse &&
        progress.active == _progress.active &&
        (!progress.active || progress.received == _progress.received)) {
      return;
    }
    setState(() {
      if (!progress.active &&
          (_progress.active || revision != _modelRevision)) {
        _statusFuture = _store.bundleStatus(widget.specs);
      }
      _modelRevision = revision;
      _progress = progress;
      _inUse = inUse;
    });
  }

  void _bindModelState() {
    _modelRevision = _store.bundleRevision(widget.specs);
    _progress = _store.bundleSnapshot(widget.specs);
    _inUse = widget.subtitles.isModelTaskRunningFor(widget.taskKind);
    _statusFuture = _store.bundleStatus(widget.specs);
  }

  Future<void> _startDownload() async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    try {
      await _store.ensureBundle(widget.specs);
    } on SubtitleModelDownloadCancelled {
      return;
    } catch (_) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('subtitle_model_download_failed'),
        tone: AppFeedbackTone.warning,
      );
    }
  }

  Future<void> _confirmDelete() async {
    if (_deleting) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('ai_model_delete_title'),
      message: i18n.tr('ai_model_delete_message', {'name': widget.title}),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('ai_model_delete_action'),
      icon: Icons.delete_outline_rounded,
      confirmColor: Theme.of(context).colorScheme.error,
    );
    if (!confirmed || !mounted) return;
    setState(() => _deleting = true);
    try {
      await widget.onDelete();
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('ai_model_deleted'),
        tone: AppFeedbackTone.success,
      );
    } catch (_) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final description = widget.description?.trim() ?? '';
    final progress = _progress;
    final inUse = _inUse;

    return FutureBuilder<SubtitleModelStatus>(
      future: _statusFuture,
      builder: (context, snapshot) {
        final checking = snapshot.connectionState != ConnectionState.done;
        final ready = !checking && snapshot.data?.ready == true;
        final downloading = progress.active;

        final Widget statusSubtitle;
        if (downloading) {
          statusSubtitle = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: progress.fraction,
                minHeight: 4,
                borderRadius: BorderRadius.circular(tokens.radiusCapsule),
              ),
              const SizedBox(height: 4),
              Text(
                i18n.tr('subtitle_model_download_progress', {
                  'received': (progress.received / 1048576).toStringAsFixed(1),
                  'total': (progress.total / 1048576).toStringAsFixed(1),
                }),
              ),
            ],
          );
        } else if (checking || snapshot.hasError) {
          statusSubtitle = const SizedBox.shrink();
        } else {
          final totalBytes = widget.specs.fold<int>(
            0,
            (sum, spec) => sum + spec.bytes,
          );
          final sizeMiB = (totalBytes / 1048576).ceil();
          statusSubtitle = Text(
            i18n.tr(
              ready
                  ? 'ai_model_status_ready'
                  : 'ai_model_status_not_downloaded',
              {'size': '$sizeMiB MiB'},
            ),
            style: TextStyle(
              color: ready ? tokens.success : cs.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
        }

        final Widget trailing;
        if (downloading) {
          trailing = TextButton(
            key: ValueKey('${widget.tileKey}_cancel'),
            onPressed: () => _store.cancelBundleDownload(widget.specs),
            child: Text(i18n.tr('cancel')),
          );
        } else if (checking) {
          trailing = SizedBox(
            width: 64,
            height: 40,
            child: Center(
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: i18n.tr('loading_dot'),
                ),
              ),
            ),
          );
        } else if (snapshot.hasError) {
          trailing = IconButton(
            tooltip: i18n.tr('retry'),
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => setState(() {
              _statusFuture = _store.bundleStatus(widget.specs);
            }),
          );
        } else if (ready) {
          trailing = IconButton(
            key: ValueKey('${widget.tileKey}_delete'),
            tooltip: i18n.tr('ai_model_delete_action'),
            onPressed: inUse || _deleting || widget.unavailable
                ? null
                : _confirmDelete,
            icon: Icon(
              Icons.delete_outline_rounded,
              color: inUse ? cs.onSurfaceVariant : cs.error,
            ),
          );
        } else {
          trailing = FilledButton.tonal(
            key: ValueKey('${widget.tileKey}_download'),
            style: _settingsCompactTonalButtonStyle(context, height: 40),
            onPressed: widget.unavailable || _deleting ? null : _startDownload,
            child: Text(i18n.tr('asmr_download_action')),
          );
        }

        return ListTile(
          key: widget.tileKey,
          leading: _settingsIcon(widget.icon, cs.primary),
          title: _SettingsTitleBlock(
            title: widget.title,
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                statusSubtitle,
                if (inUse) Text(i18n.tr('ai_model_status_in_use')),
                if (description.isNotEmpty) Text(description),
              ],
            ),
          ),
          trailing: trailing,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
        );
      },
    );
  }
}
