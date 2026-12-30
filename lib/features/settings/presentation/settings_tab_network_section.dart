part of 'settings_tab.dart';

class _NetworkSettingsDraft {
  const _NetworkSettingsDraft({
    required this.mode,
    required this.authentication,
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    required this.dns,
    required this.validateProxy,
    required this.validateDns,
  });

  final AppProxyMode mode;
  final bool authentication;
  final String host;
  final String port;
  final String username;
  final String password;
  final String dns;
  final bool validateProxy;
  final bool validateDns;
}

class _NetworkSettingsControls extends ConsumerStatefulWidget {
  const _NetworkSettingsControls({
    required this.buildSections,
    this.onRegisterLeaveGuard,
    this.initialDraft,
    this.onPreserveDraft,
  });

  final Widget Function(List<_SettingsSectionCard>) buildSections;
  final _RegisterLeaveGuard? onRegisterLeaveGuard;
  final _NetworkSettingsDraft? initialDraft;
  final ValueChanged<_NetworkSettingsDraft?>? onPreserveDraft;
  @override
  ConsumerState<_NetworkSettingsControls> createState() =>
      _NetworkSettingsControlsState();
}

class _NetworkSettingsControlsState
    extends ConsumerState<_NetworkSettingsControls> {
  final _probe = NetworkServiceProbe();
  late final SettingsRepository _settingsRepo;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _username;
  late final TextEditingController _password;
  late final TextEditingController _dns;
  late AppProxyMode _mode;
  late bool _authentication;
  bool _obscurePassword = true;
  bool _saving = false;
  bool _validateProxy = false;
  bool _validateDns = false;
  bool _allowPop = false;
  bool _confirmingLeave = false;
  bool _discarded = false;

  SettingsRepository get _settings => ref.read(settingsRepositoryProvider);

  bool _sameProxyIdentity(NetworkRouteSettings route) {
    final normalizedHost =
        NetworkRouteSettings.normalizeHost(_host.text) ?? _host.text.trim();
    return _mode == route.proxyMode &&
        normalizedHost == route.proxyHost &&
        (int.tryParse(_port.text.trim()) ?? 0) == route.proxyPort &&
        _username.text.trim() == route.proxyUsername;
  }

  bool _hasUnsavedProxyChanges(NetworkRouteSettings route) {
    if (_mode == AppProxyMode.system) return false;
    final normalizedHost =
        NetworkRouteSettings.normalizeHost(_host.text) ?? _host.text.trim();
    return _mode != route.proxyMode ||
        normalizedHost != route.proxyHost ||
        (int.tryParse(_port.text.trim()) ?? 0) != route.proxyPort ||
        _authentication != route.proxyAuthenticationEnabled ||
        (_authentication &&
            (_username.text.trim() != route.proxyUsername ||
                _password.text.isNotEmpty));
  }

  bool _hasUnsavedDnsChanges(NetworkRouteSettings route) {
    final normalized =
        NetworkRouteSettings.normalizeDns(_dns.text) ?? _dns.text.trim();
    return normalized != route.customDnsServer;
  }

  bool _hasUnsavedChanges(NetworkRouteSettings route) =>
      _hasUnsavedProxyChanges(route) || _hasUnsavedDnsChanges(route);

  _NetworkSettingsDraft _captureDraft() => _NetworkSettingsDraft(
    mode: _mode,
    authentication: _authentication,
    host: _host.text,
    port: _port.text,
    username: _username.text,
    password: _password.text,
    dns: _dns.text,
    validateProxy: _validateProxy,
    validateDns: _validateDns,
  );

  Future<bool> _confirmLeaveIfNeeded() async {
    if (_confirmingLeave) return false;
    final route = _settings.networkRouteSettings;
    if (!_hasUnsavedChanges(route)) {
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

  @override
  void initState() {
    super.initState();
    _settingsRepo = _settings;
    final route = _settingsRepo.networkRouteSettings;
    final draft = widget.initialDraft;
    _mode = draft?.mode ?? route.proxyMode;
    _authentication = draft?.authentication ?? route.proxyAuthenticationEnabled;
    _host = TextEditingController(text: draft?.host ?? route.proxyHost);
    _port = TextEditingController(
      text: draft?.port ?? (route.proxyPort == 0 ? '' : '${route.proxyPort}'),
    );
    _username = TextEditingController(
      text: draft?.username ?? route.proxyUsername,
    );
    _password = TextEditingController(text: draft?.password ?? '');
    _dns = TextEditingController(text: draft?.dns ?? route.customDnsServer);
    _validateProxy = draft?.validateProxy ?? false;
    _validateDns = draft?.validateDns ?? false;
    widget.onRegisterLeaveGuard?.call(this, _confirmLeaveIfNeeded);
  }

  @override
  void didUpdateWidget(covariant _NetworkSettingsControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterLeaveGuard != widget.onRegisterLeaveGuard) {
      oldWidget.onRegisterLeaveGuard?.call(this, null);
      widget.onRegisterLeaveGuard?.call(this, _confirmLeaveIfNeeded);
    }
  }

  @override
  void dispose() {
    widget.onRegisterLeaveGuard?.call(this, null);
    if (!_discarded && _hasUnsavedChanges(_settingsRepo.networkRouteSettings)) {
      widget.onPreserveDraft?.call(_captureDraft());
    } else {
      widget.onPreserveDraft?.call(null);
    }
    _probe.dispose();
    for (final controller in [_host, _port, _username, _password, _dns]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<bool> _save(Future<void> Function() operation) async {
    if (_saving) return false;
    setState(() => _saving = true);
    try {
      final saved = await saveSettingsWithFeedback(context, operation);
      if (saved) _probe.reset();
      return saved;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _applyProxy() async {
    setState(() => _validateProxy = true);
    final current = _settings.networkRouteSettings;
    final canReusePassword =
        _authentication &&
        current.proxyPasswordConfigured &&
        _sameProxyIdentity(current);
    final value = current.copyWith(
      proxyMode: _mode,
      proxyHost: _host.text.trim(),
      proxyPort: int.tryParse(_port.text.trim()) ?? 0,
      proxyAuthenticationEnabled: _authentication,
      proxyUsername: _username.text.trim(),
      proxyPasswordConfigured:
          _authentication && (_password.text.isNotEmpty || canReusePassword),
    );
    try {
      value.validate();
    } on FormatException {
      return;
    }
    final saved = await _save(
      () => _settings.setNetworkRouteSettings(
        value,
        password: _authentication ? _password.text : null,
      ),
    );
    if (saved && mounted) {
      _password.clear();
      if (!_hasUnsavedChanges(_settings.networkRouteSettings)) {
        widget.onPreserveDraft?.call(null);
      }
    }
  }

  Future<void> _applyDns({bool reset = false}) async {
    setState(() => _validateDns = true);
    final value = reset ? '' : _dns.text.trim();
    if (value.isNotEmpty && NetworkRouteSettings.normalizeDns(value) == null) {
      return;
    }
    final saved = await _save(
      () => _settings.setNetworkRouteSettings(
        _settings.networkRouteSettings.copyWith(customDnsServer: value),
      ),
    );
    if (saved && mounted) {
      if (reset) _dns.clear();
      if (!_hasUnsavedChanges(_settings.networkRouteSettings)) {
        widget.onPreserveDraft?.call(null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final (route, asmrApiDomain) = ref.watch(
      settingsStateProvider.select(
        (state) => (
          state.value?.networkRouteSettings ?? _settings.networkRouteSettings,
          state.value?.asmrApiDomain ?? _settings.asmrApiDomain,
        ),
      ),
    );
    ref.listen(
      settingsStateProvider.select(
        (state) =>
            (state.value?.networkRouteSettings, state.value?.asmrApiDomain),
      ),
      (previous, next) {
        if (previous != next) {
          _probe.reset();
        }
      },
    );
    final cs = Theme.of(context).colorScheme;
    bool isHostInvalid() =>
        NetworkRouteSettings.normalizeHost(_host.text) == null;
    bool isPortInvalid() {
      final port = int.tryParse(_port.text.trim());
      return port == null || port < 1 || port > 65535;
    }

    bool isUsernameInvalid() =>
        _username.text.trim().isEmpty ||
        (_mode == AppProxyMode.socks5 &&
            utf8.encode(_username.text.trim()).length > 255);
    bool isPasswordInvalid() =>
        (_password.text.isEmpty &&
            !(route.proxyPasswordConfigured && _sameProxyIdentity(route))) ||
        (_mode == AppProxyMode.socks5 &&
            utf8.encode(_password.text).length > 255);
    bool isDnsInvalid() =>
        _dns.text.trim().isNotEmpty &&
        NetworkRouteSettings.normalizeDns(_dns.text) == null;
    Widget field(
      TextEditingController controller,
      String label, {
      bool secret = false,
      bool obscureText = false,
      Widget? suffixIcon,
      bool numeric = false,
      required bool validate,
      required bool Function() isInvalid,
      String? hint,
    }) {
      Widget buildTextField(bool invalid) => _settingsTextField(
        controller: controller,
        enabled: !_saving,
        obscure: secret ? obscureText : null,
        numeric: numeric,
        label: i18n.tr(label),
        hint: hint,
        suffixIcon: suffixIcon,
        error: invalid ? i18n.tr('network_invalid_value') : null,
      );
      if (!validate) return buildTextField(false);
      return ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, _, _) => buildTextField(isInvalid()),
      );
    }

    Widget inset(Widget child) =>
        Padding(padding: const EdgeInsets.all(16), child: child);
    String modeLabel(AppProxyMode mode) => switch (mode) {
      AppProxyMode.system => i18n.tr('network_system_vpn'),
      AppProxyMode.http => 'HTTP',
      AppProxyMode.socks5 => 'SOCKS5',
    };
    final currentProxy = route.proxyMode == AppProxyMode.system
        ? modeLabel(route.proxyMode)
        : '${modeLabel(route.proxyMode)} · ${route.proxyHost}:${route.proxyPort}';
    final platform = Theme.of(context).platform;
    final sections = widget.buildSections([
      _SettingsSectionCard(
        title: i18n.tr('network_site_tests'),
        childrenUseOwnCards: true,
        children: [
          ListenableBuilder(
            listenable: _probe,
            builder: (context, _) => AppSettingsGroupCard(
              children: [
                _probeRow(
                  i18n,
                  'dlsite',
                  'DLsite',
                  Uri.parse('https://www.dlsite.com/'),
                ),
                _probeTile(
                  title: UnifiedDropdownButton<String>(
                    value: asmrApiDomain,
                    key: ValueKey(asmrApiDomain),
                    insetTrigger: false,
                    blurBackground: false,
                    multilineItems: true,
                    items: [
                      for (final domain in asmrApiDomains)
                        DropdownMenuItem(
                          value: domain,
                          child: Text(Uri.parse(domain).host, softWrap: true),
                        ),
                    ],
                    onChanged: _saving
                        ? null
                        : (value) {
                            if (value != null) {
                              unawaited(
                                _save(() => _settings.setAsmrApiDomain(value)),
                              );
                            }
                          },
                  ),
                  i18n: i18n,
                  key: 'asmr',
                  uri: Uri.parse('$asmrApiDomain/api/works?page=1&pageSize=1'),
                ),
                _probeRow(
                  i18n,
                  'japanese',
                  'Japanese ASMR',
                  japaneseAsmrSearchUri(keyword: '', pageSize: 1),
                ),
              ],
            ),
          ),
        ],
      ),
      _SettingsSectionCard(
        title: i18n.tr('network_proxy'),
        children: [
          inset(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing:
                      Theme.of(context).platform == TargetPlatform.android
                      ? 0
                      : 8,
                  children: [
                    for (final mode in AppProxyMode.values)
                      appNoPointerInkTheme(
                        context: context,
                        androidPressHighlight: true,
                        child: ChoiceChip(
                          materialTapTargetSize:
                              AppControlMetrics.compactTapTargetSize(
                                Theme.of(context).platform,
                              ),
                          mouseCursor: WidgetStateMouseCursor.clickable,
                          showCheckmark: false,
                          label: Text(modeLabel(mode)),
                          selected: _mode == mode,
                          onSelected: _saving
                              ? null
                              : (_) async {
                                  if (mode == AppProxyMode.system) {
                                    final saved = await _save(
                                      () => _settings.setNetworkRouteSettings(
                                        route.copyWith(proxyMode: mode),
                                      ),
                                    );
                                    if (saved && mounted) {
                                      setState(() => _mode = mode);
                                      if (!_hasUnsavedChanges(
                                        _settings.networkRouteSettings,
                                      )) {
                                        widget.onPreserveDraft?.call(null);
                                      }
                                    }
                                  } else {
                                    setState(() {
                                      _mode = mode;
                                      _validateProxy = false;
                                    });
                                  }
                                },
                        ),
                      ),
                  ],
                ),
                AnimatedSectionReveal(
                  visible: _mode != AppProxyMode.system,
                  builder: (context) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height:
                            Theme.of(context).platform == TargetPlatform.android
                            ? AppSpacing.xs
                            : AppSpacing.md,
                      ),
                      field(
                        _host,
                        'network_proxy_host',
                        validate: _validateProxy,
                        isInvalid: isHostInvalid,
                      ),
                      const SizedBox(height: 12),
                      field(
                        _port,
                        'network_proxy_port',
                        numeric: true,
                        validate: _validateProxy,
                        isInvalid: isPortInvalid,
                      ),
                      SwitchListTile(
                        contentPadding: AppControlMetrics.modalTilePadding,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppDesignTokens.of(context).radiusCard,
                          ),
                        ),
                        title: Text(i18n.tr('network_proxy_authentication')),
                        value: _authentication,
                        onChanged: _saving
                            ? null
                            : (value) {
                                unawaited(
                                  AppInteractionFeedback.trigger(
                                    AppInteractionFeedbackType.selection,
                                  ),
                                );
                                setState(() {
                                  _authentication = value;
                                  if (!value) _password.clear();
                                });
                              },
                      ),
                      AnimatedSectionReveal(
                        visible: _authentication,
                        builder: (context) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            field(
                              _username,
                              'network_proxy_username',
                              validate: _validateProxy && _authentication,
                              isInvalid: isUsernameInvalid,
                            ),
                            const SizedBox(height: 12),
                            field(
                              _password,
                              'network_proxy_password',
                              secret: true,
                              obscureText: _obscurePassword,
                              suffixIcon: _secretVisibilityButton(
                                i18n,
                                _obscurePassword,
                                _saving
                                    ? null
                                    : () => setState(
                                        () => _obscurePassword =
                                            !_obscurePassword,
                                      ),
                              ),
                              hint:
                                  route.proxyPasswordConfigured &&
                                      _sameProxyIdentity(route)
                                  ? i18n.tr('network_password_keep')
                                  : null,
                              validate: _validateProxy && _authentication,
                              isInvalid: isPasswordInvalid,
                            ),
                            const SizedBox(height: 12),
                          ],
                        ),
                      ),
                      ListenableBuilder(
                        listenable: Listenable.merge([
                          _host,
                          _port,
                          _username,
                          _password,
                        ]),
                        builder: (context, _) {
                          final hasUnsavedProxyChanges =
                              _hasUnsavedProxyChanges(route);
                          final tokens = AppDesignTokens.of(context);
                          return AnimatedSectionReveal(
                            visible: hasUnsavedProxyChanges,
                            builder: (context) => Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.xs,
                              ),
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
                                      i18n.tr('network_proxy_unsaved'),
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodySmall
                                          ?.copyWith(color: tokens.warning),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      AppPillButton(
                        onPressed: _saving ? null : _applyProxy,
                        child: Text(i18n.tr('network_apply_proxy')),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: Theme.of(context).platform == TargetPlatform.android
                      ? AppSpacing.xxs
                      : AppSpacing.sm,
                ),
                Text(
                  '${i18n.tr('network_current_proxy')}: $currentProxy',
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
      _SettingsSectionCard(
        title: i18n.tr('network_dns'),
        children: [
          inset(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                field(
                  _dns,
                  'network_dns_ip',
                  validate: _validateDns,
                  isInvalid: isDnsInvalid,
                ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final reset = AppPillButton.outlined(
                      onPressed: _saving
                          ? null
                          : () => _applyDns(reset: true),
                      style: ButtonStyle(
                        minimumSize: FilledButtonTheme.of(
                          context,
                        ).style?.minimumSize,
                      ),
                      child: Text(i18n.tr('network_reset_dns')),
                    );
                    final apply = AppPillButton(
                      onPressed: _saving ? null : _applyDns,
                      child: Text(i18n.tr('network_apply_dns')),
                    );
                    if (constraints.maxWidth < 320 ||
                        MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.3) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: AppSpacing.xs,
                        children: [reset, apply],
                      );
                    }
                    return Row(
                      spacing: AppSpacing.xs,
                      children: [
                        Expanded(child: reset),
                        Expanded(child: apply),
                      ],
                    );
                  },
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '${i18n.tr('network_current_dns')}: ${route.customDnsServer.isEmpty ? i18n.tr('network_system_dns') : route.customDnsServer}',
                  style: TextStyle(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
      if (platform == TargetPlatform.windows ||
          platform == TargetPlatform.android)
        _SettingsSectionCard(
          title: i18n.tr('lan_server_title'),
          children: const [_LanServerSettingsCard()],
        ),
    ]);
    return ListenableBuilder(
      listenable: Listenable.merge([_host, _port, _username, _password, _dns]),
      child: sections,
      builder: (context, child) {
        final hasUnsaved =
            _hasUnsavedProxyChanges(route) || _hasUnsavedDnsChanges(route);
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

  Widget _probeRow(
    AppLanguageProvider i18n,
    String key,
    String title,
    Uri uri,
  ) => _probeTile(
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    i18n: i18n,
    key: key,
    uri: uri,
  );

  Widget _probeTile({
    required Widget title,
    required AppLanguageProvider i18n,
    required String key,
    required Uri uri,
  }) {
    final result = _probe.result(key);
    final testing = result.status == NetworkProbeStatus.testing;
    final statusText = switch (result.status) {
      NetworkProbeStatus.untested => i18n.tr('network_untested'),
      NetworkProbeStatus.testing => i18n.tr('network_testing'),
      NetworkProbeStatus.success => '${result.milliseconds} ms',
      NetworkProbeStatus.serverUnavailable =>
        result.statusCode != null
            ? '${i18n.tr('network_server_unavailable')} (${result.statusCode})'
            : i18n.tr('network_server_unavailable'),
      NetworkProbeStatus.failed => i18n.tr('network_failed'),
    };
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tokens = AppDesignTokens.of(context);
    final statusColor = switch (result.status) {
      NetworkProbeStatus.serverUnavailable => tokens.warning,
      NetworkProbeStatus.failed => cs.error,
      NetworkProbeStatus.success when result.milliseconds! < 300 =>
        tokens.success,
      NetworkProbeStatus.success when result.milliseconds! < 800 =>
        tokens.warning,
      NetworkProbeStatus.success => cs.error,
      _ => cs.onSurfaceVariant,
    };
    final enabled = !testing && !_saving;
    final titleWidget = key == 'asmr'
        ? Semantics(label: i18n.tr('network_asmr_domain'), child: title)
        : title;
    final subtitleStyle =
        ListTileTheme.of(context).subtitleTextStyle ??
        theme.textTheme.bodySmall;
    return ListTile(
      minTileHeight: SettingsTileTheme.minTileHeight,
      leading: _settingsIcon(
        key == 'asmr' ? Icons.cloud_rounded : Icons.public_rounded,
        cs.primary,
      ),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          titleWidget,
          Text(
            statusText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: subtitleStyle?.copyWith(color: statusColor),
          ),
        ],
      ),
      trailing: FilledButton.tonal(
        style: _settingsCompactTonalButtonStyle(context, height: 40),
        onPressed: enabled ? () => _probe.test(key, uri) : null,
        child: testing
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(i18n.tr('network_test')),
      ),
    );
  }
}

class _LanServerSettingsCard extends ConsumerStatefulWidget {
  const _LanServerSettingsCard();

  @override
  ConsumerState<_LanServerSettingsCard> createState() =>
      _LanServerSettingsCardState();
}

class _LanServerSettingsCardState
    extends ConsumerState<_LanServerSettingsCard> {
  late final TextEditingController _portController;
  final FocusNode _portFocusNode = FocusNode();
  bool _busy = false;
  bool _showPin = false;
  bool _validatePort = false;

  bool _isPortValid(String raw) {
    final parsed = int.tryParse(raw.trim());
    return parsed != null && parsed >= 1024 && parsed <= 65535;
  }

  @override
  void initState() {
    super.initState();
    final server = ref.read(lanMediaServerServiceProvider);
    _portController = TextEditingController(text: '${server.settings.port}');
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await server.initialize();
      if (!mounted || _portFocusNode.hasFocus) return;
      final portText = '${server.settings.port}';
      if (_portController.text != portText) {
        _portController.text = portText;
      }
    });
  }

  @override
  void dispose() {
    _portFocusNode.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _copy(String value, String successMessage) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } on Object {
      if (!mounted) return;
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
      return;
    }
    if (!mounted) return;
    showAppSnackBar(context, successMessage, tone: AppFeedbackTone.success);
  }

  bool _showPortRecovery = false;

  Future<void> _update(
    Future<void> Function() action, {
    String? errorKey,
    bool revealPortOnError = false,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted && _showPortRecovery) {
        setState(() => _showPortRecovery = false);
      }
    } on Object {
      if (!mounted) return;
      if (revealPortOnError && !_showPortRecovery) {
        setState(() => _showPortRecovery = true);
      }
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      showAppSnackBar(
        context,
        i18n.tr(errorKey ?? 'operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final server = ref.watch(lanMediaServerServiceProvider.notifier);
    final (cfg, activePort, accessCode, addresses) = ref.watch(
      lanMediaServerServiceProvider.select(
        (service) => (
          service.settings,
          service.boundPort ?? service.settings.port,
          service.accessCode,
          service.isRunning ? service.localAddresses : const <String>[],
        ),
      ),
    );
    final cs = Theme.of(context).colorScheme;
    final platform = Theme.of(context).platform;
    Widget serverSwitch(
      String label,
      bool value,
      Future<void> Function(bool) save, {
      Key? key,
      Widget? subtitle,
    }) => SwitchListTile(
      key: key,
      contentPadding: AppControlMetrics.modalTilePadding,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          AppDesignTokens.of(context).radiusCard,
        ),
      ),
      title: Text(i18n.tr(label)),
      subtitle: subtitle,
      value: value,
      onChanged: _busy
          ? null
          : (next) {
              unawaited(
                AppInteractionFeedback.trigger(
                  AppInteractionFeedbackType.selection,
                ),
              );
              unawaited(
                _update(
                  () => save(next),
                  revealPortOnError: label == 'lan_server_enable' && next,
                ),
              );
            },
    );

    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            serverSwitch(
              'lan_server_enable',
              cfg.enabled,
              (v) => server.updateSettings(cfg.copyWith(enabled: v)),
              key: const ValueKey('lan-server-enable-switch'),
              subtitle: Text(
                i18n.tr('lan_server_subtitle'),
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            ),
            AnimatedSectionReveal(
              visible: cfg.enabled || _showPortRecovery,
              builder: (context) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 12),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _portController,
                    builder: (context, portValue, _) {
                      final trimmed = portValue.text.trim();
                      final showError =
                          (_validatePort || trimmed.isNotEmpty) &&
                          !_isPortValid(trimmed);
                      return TextField(
                        key: const ValueKey('lan-server-port-field'),
                        contextMenuBuilder: buildAppEditableTextMenu,
                        controller: _portController,
                        focusNode: _portFocusNode,
                        enabled: !_busy,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(
                          labelText: i18n.tr('lan_server_port'),
                          errorText: showError
                              ? i18n.tr('lan_port_range_hint')
                              : null,
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  AppPillButton(
                    onPressed: _busy
                        ? null
                        : () {
                            final parsed = int.tryParse(
                              _portController.text.trim(),
                            );
                            if (parsed == null ||
                                parsed < 1024 ||
                                parsed > 65535) {
                              setState(() => _validatePort = true);
                              return;
                            }
                            setState(() => _validatePort = false);
                            unawaited(
                              _update(
                                () => server.updateSettings(
                                  cfg.copyWith(
                                    port: parsed,
                                    enabled: cfg.enabled || _showPortRecovery,
                                  ),
                                ),
                                revealPortOnError: true,
                              ),
                            );
                          },
                    child: Text(i18n.tr('confirm')),
                  ),
                ],
              ),
            ),
            AnimatedSectionReveal(
              visible: cfg.enabled,
              builder: (context) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  serverSwitch(
                    'lan_server_require_pin',
                    cfg.requireAccessCode,
                    (v) => server.updateSettings(
                      cfg.copyWith(requireAccessCode: v),
                    ),
                  ),
                  if (accessCode.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${i18n.tr('remote_source_access_code')}: '
                              '${_showPin ? accessCode : '••••••'}',
                              maxLines: 2,
                              softWrap: true,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          const SizedBox(width: 4),
                          IconButton(
                            style: appCompactIconButtonStyle(
                              size: AppControlMetrics.compactIconButtonSize,
                              iconSize: AppControlMetrics.buttonIconSize,
                            ),
                            tooltip: i18n.tr(
                              _showPin ? 'hide_password' : 'show_password',
                            ),
                            icon: Icon(
                              _showPin
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                            ),
                            onPressed: () =>
                                setState(() => _showPin = !_showPin),
                          ),
                          IconButton(
                            style: appCompactIconButtonStyle(
                              size: AppControlMetrics.compactIconButtonSize,
                              iconSize: AppControlMetrics.buttonIconSize,
                            ),
                            tooltip: i18n.tr('element_copy'),
                            icon: const Icon(Icons.content_copy_rounded),
                            onPressed: () =>
                                _copy(accessCode, i18n.tr('copied')),
                          ),
                          IconButton(
                            style: appCompactIconButtonStyle(
                              size: AppControlMetrics.compactIconButtonSize,
                              iconSize: AppControlMetrics.buttonIconSize,
                            ),
                            tooltip: i18n.tr('lan_server_regenerate_pin'),
                            icon: const Icon(Icons.refresh_rounded),
                            onPressed: _busy
                                ? null
                                : () => _update(server.regenerateAccessCode),
                          ),
                        ],
                      ),
                    ),
                  serverSwitch(
                    'lan_server_allow_sync',
                    cfg.allowSync,
                    (v) => server.updateSettings(cfg.copyWith(allowSync: v)),
                  ),
                  if (platform == TargetPlatform.windows)
                    serverSwitch(
                      'lan_server_allow_edit',
                      cfg.allowRemoteEdit,
                      (v) => server.updateSettings(
                        cfg.copyWith(allowRemoteEdit: v),
                      ),
                      key: const ValueKey('lan-server-allow-edit-switch'),
                    )
                  else if (platform == TargetPlatform.android)
                    serverSwitch(
                      'lan_server_allow_metadata_edit',
                      cfg.allowRemoteMetadataEdit,
                      (v) => server.updateSettings(
                        cfg.copyWith(allowRemoteMetadataEdit: v),
                      ),
                      key: const ValueKey(
                        'lan-server-allow-metadata-edit-switch',
                      ),
                    ),
                  if (addresses.isNotEmpty) ...[
                    const Divider(height: 20),
                    Text(
                      i18n.tr('lan_server_addresses'),
                      style: Theme.of(
                        context,
                      ).textTheme.labelLarge?.copyWith(color: cs.primary),
                    ),
                    if (Theme.of(context).platform != TargetPlatform.android)
                      const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing:
                          Theme.of(context).platform == TargetPlatform.android
                          ? 0
                          : 8,
                      children: [
                        for (final ip in addresses)
                          appNoPointerInkTheme(
                            context: context,
                            androidPressHighlight: true,
                            child: ActionChip(
                              materialTapTargetSize:
                                  AppControlMetrics.compactTapTargetSize(
                                    Theme.of(context).platform,
                                  ),
                              avatar: const Icon(
                                Icons.copy_rounded,
                                size: AppControlMetrics.chipIconSize,
                              ),
                              label: Text('http://$ip:$activePort'),
                              onPressed: () async {
                                final url = 'http://$ip:$activePort';
                                await _copy(
                                  url,
                                  i18n.tr('copied_to_clipboard', {
                                    'value': url,
                                  }),
                                );
                              },
                            ),
                          ),
                        appNoPointerInkTheme(
                          context: context,
                          androidPressHighlight: true,
                          child: ActionChip(
                            materialTapTargetSize:
                                AppControlMetrics.compactTapTargetSize(
                                  Theme.of(context).platform,
                                ),
                            avatar: const Icon(
                              Icons.link_rounded,
                              size: AppControlMetrics.chipIconSize,
                            ),
                            label: Text(i18n.tr('lan_copy_pairing_link')),
                            onPressed: () async {
                              final pairingUri = LanPairing.buildPairingUri(
                                host: addresses.first,
                                port: activePort,
                                serverId: server.serverId,
                                name: server.serverName,
                                accessCode: cfg.requireAccessCode
                                    ? accessCode
                                    : null,
                              );
                              await _copy(
                                pairingUri,
                                i18n.tr('lan_pairing_link_copied'),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
