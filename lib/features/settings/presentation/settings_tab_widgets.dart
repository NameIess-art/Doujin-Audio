part of 'settings_tab.dart';

Future<bool> _saveSettingsSwitch(
  BuildContext context,
  Future<void> Function() save, {
  bool retryOnFailure = false,
}) {
  unawaited(
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
  );
  return saveSettingsWithFeedback(
    context,
    save,
    retryOnFailure: retryOnFailure,
  );
}

typedef _SettingsLeaveGuard = Future<bool> Function();
typedef _RegisterLeaveGuard =
    void Function(Object owner, _SettingsLeaveGuard? guard);

Future<bool> _confirmDiscardUnsavedChanges(
  BuildContext context,
  AppLanguageProvider i18n,
) {
  return showConfirmActionDialog(
    context: context,
    title: i18n.tr('unsaved_changes_title'),
    message: i18n.tr('unsaved_changes_message'),
    cancelLabel: i18n.tr('cancel'),
    confirmLabel: i18n.tr('discard'),
    icon: Icons.warning_amber_rounded,
  );
}

Widget _settingsTitle(String text, {Color? color}) {
  return Text(
    text,
    maxLines: 3,
    softWrap: true,
    overflow: TextOverflow.ellipsis,
    style: color == null ? null : TextStyle(color: color),
  );
}

class _SettingsTitleBlock extends StatelessWidget {
  const _SettingsTitleBlock({
    required this.title,
    required this.subtitle,
    this.titleColor,
  });

  final String title;
  final Widget subtitle;
  final Color? titleColor;

  @override
  Widget build(BuildContext context) {
    final subtitleStyle =
        ListTileTheme.of(context).subtitleTextStyle ??
        Theme.of(context).textTheme.bodyMedium ??
        DefaultTextStyle.of(context).style;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _settingsTitle(title, color: titleColor),
        DefaultTextStyle(style: subtitleStyle, child: subtitle),
      ],
    );
  }
}

Widget _settingsDropdownText(String text, {TextStyle? style}) {
  return Text(
    text,
    softWrap: true,
    overflow: TextOverflow.visible,
    textAlign: TextAlign.right,
    style: style ?? const TextStyle(fontWeight: FontWeight.w700),
  );
}

Widget _settingsDropdownRow({required Widget label, required Widget dropdown}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final textScale = MediaQuery.textScalerOf(context).scale(1);
      final stacked =
          textScale >= 1.25 ||
          (constraints.hasBoundedWidth && constraints.maxWidth < 220);
      if (stacked) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.tight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              label,
              const SizedBox(height: AppSpacing.xxs),
              Align(alignment: AlignmentDirectional.centerEnd, child: dropdown),
            ],
          ),
        );
      }
      return Table(
        columnWidths: const {
          0: _SettingsOptionColumnWidth(flex: 1),
          1: FixedColumnWidth(_settingsDropdownGap),
          2: _SettingsOptionColumnWidth(),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(children: [label, const SizedBox.shrink(), dropdown]),
        ],
      );
    },
  );
}

const _settingsDropdownGap = 12.0;

class _SettingsOptionColumnWidth extends IntrinsicColumnWidth {
  const _SettingsOptionColumnWidth({super.flex});

  @override
  double minIntrinsicWidth(Iterable<RenderBox> cells, double containerWidth) {
    // Keep short labels whole while allowing long text or unbroken words to
    // give up space at large text scales.
    return min(
      super.maxIntrinsicWidth(cells, containerWidth),
      (containerWidth - _settingsDropdownGap).clamp(0.0, double.infinity) / 2,
    );
  }
}

Widget _settingsDropdown<T>({
  required T value,
  required List<DropdownMenuItem<T>> items,
  required ValueChanged<T?>? onChanged,
}) {
  return UnifiedDropdownButton<T>(
    value: value,
    items: items,
    onChanged: onChanged,
    alignment: Alignment.centerRight,
    multilineItems: true,
    blurBackground: false,
  );
}

Widget _settingsChoice<T>({
  Key? key,
  required Widget leading,
  required String title,
  required T value,
  required Iterable<T> values,
  required String Function(T) labelFor,
  required ValueChanged<T>? onChanged,
  bool enabled = true,
  Color? titleColor,
}) => _SettingsChoiceTile<T>(
  key: key,
  leading: leading,
  title: title,
  value: value,
  values: values,
  labelFor: labelFor,
  onChanged: onChanged,
  enabled: enabled,
  titleColor: titleColor,
);

class _SettingsChoiceTile<T> extends StatelessWidget {
  const _SettingsChoiceTile({
    super.key,
    required this.leading,
    required this.title,
    required this.value,
    required this.values,
    required this.labelFor,
    required this.onChanged,
    required this.enabled,
    this.titleColor,
  });

  final Widget leading;
  final String title;
  final T value;
  final Iterable<T> values;
  final String Function(T) labelFor;
  final ValueChanged<T>? onChanged;
  final bool enabled;
  final Color? titleColor;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      enabled: enabled,
      leading: leading,
      title: _settingsDropdownRow(
        label: _settingsTitle(title, color: titleColor),
        dropdown: _settingsDropdown<T>(
          value: value,
          onChanged: onChanged == null
              ? null
              : (next) {
                  if (next != null) onChanged!(next);
                },
          items: [
            for (final item in values)
              DropdownMenuItem<T>(
                value: item,
                child: _settingsDropdownText(labelFor(item)),
              ),
          ],
        ),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
    );
  }
}

ValueChanged<T> _saveChoice<T>(
  BuildContext context,
  Future<void> Function(T) save,
) =>
    (value) => unawaited(saveSettingsWithFeedback(context, () => save(value)));

const _savingIcon = SizedBox(
  width: SettingsTileTheme.leadingWidth,
  child: Center(
    child: SizedBox.square(
      dimension: 24,
      child: CircularProgressIndicator(strokeWidth: 2.2),
    ),
  ),
);

class _SettingsSwitchTile extends ConsumerStatefulWidget {
  const _SettingsSwitchTile({
    this.tileKey,
    required this.title,
    required this.icon,
    required this.iconColor,
    required this.select,
    required this.onSave,
    this.retryOnFailure = false,
    this.contentPadding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final Key? tileKey;
  final String title;
  final IconData icon;
  final Color iconColor;
  final bool Function(SettingsState? state) select;
  final Future<void> Function(bool value) onSave;
  final bool retryOnFailure;
  final EdgeInsetsGeometry? contentPadding;

  @override
  ConsumerState<_SettingsSwitchTile> createState() =>
      _SettingsSwitchTileState();
}

class _SettingsSwitchTileState extends ConsumerState<_SettingsSwitchTile> {
  static const Duration _savingIndicatorDelay = Duration(milliseconds: 200);
  bool _saving = false;
  bool _showSaving = false;
  bool? _optimisticValue;
  Timer? _savingTimer;

  @override
  void dispose() {
    _savingTimer?.cancel();
    super.dispose();
  }

  Future<void> _save(bool value) async {
    if (_saving) return;
    _saving = true;
    setState(() => _optimisticValue = value);
    _savingTimer?.cancel();
    _savingTimer = Timer(_savingIndicatorDelay, () {
      if (mounted && _saving) setState(() => _showSaving = true);
    });
    try {
      await _saveSettingsSwitch(
        context,
        () => widget.onSave(value),
        retryOnFailure: widget.retryOnFailure,
      );
    } finally {
      _savingTimer?.cancel();
      _savingTimer = null;
      _saving = false;
      if (mounted) {
        setState(() {
          _showSaving = false;
          _optimisticValue = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(
      settingsStateProvider.select((s) => widget.select(s.value)),
    );
    return SwitchListTile(
      key: widget.tileKey,
      value: _optimisticValue ?? value,
      onChanged: _showSaving ? null : _save,
      title: _settingsTitle(widget.title),
      secondary: _showSaving
          ? _savingIcon
          : _settingsIcon(widget.icon, widget.iconColor),
      contentPadding: widget.contentPadding,
    );
  }
}

class _SettingsDropdownTile<T> extends ConsumerStatefulWidget {
  const _SettingsDropdownTile({
    super.key,
    required this.title,
    required this.icon,
    required this.iconColor,
    required this.select,
    required this.values,
    required this.labelFor,
    required this.onSave,
    this.enabledWhen,
    this.retryOnFailure = false,
  });

  final String title;
  final IconData icon;
  final Color iconColor;
  final T Function(SettingsState? state) select;
  final List<T> values;
  final String Function(T value) labelFor;
  final Future<void> Function(T value) onSave;
  final bool Function(SettingsState?)? enabledWhen;
  final bool retryOnFailure;

  @override
  ConsumerState<_SettingsDropdownTile<T>> createState() =>
      _SettingsDropdownTileState<T>();
}

class _SettingsDropdownTileState<T>
    extends ConsumerState<_SettingsDropdownTile<T>> {
  static const Duration _savingIndicatorDelay = Duration(milliseconds: 200);
  bool _saving = false;
  bool _showSaving = false;
  Timer? _savingTimer;

  @override
  void dispose() {
    _savingTimer?.cancel();
    super.dispose();
  }

  Future<void> _save(T value) async {
    if (_saving) return;
    _saving = true;
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    _savingTimer?.cancel();
    _savingTimer = Timer(_savingIndicatorDelay, () {
      if (mounted && _saving) setState(() => _showSaving = true);
    });
    try {
      await saveSettingsWithFeedback(
        context,
        () => widget.onSave(value),
        retryOnFailure: widget.retryOnFailure,
      );
    } finally {
      _savingTimer?.cancel();
      _savingTimer = null;
      _saving = false;
      if (mounted) setState(() => _showSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = ref.watch(
      settingsStateProvider.select((s) => widget.select(s.value)),
    );
    final enabled =
        widget.enabledWhen == null ||
        ref.watch(
          settingsStateProvider.select((s) => widget.enabledWhen!(s.value)),
        );
    final disabledColor = Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: 0.38);
    return _settingsChoice<T>(
      enabled: enabled,
      leading: _showSaving
          ? _savingIcon
          : _settingsIcon(
              widget.icon,
              enabled ? widget.iconColor : disabledColor,
            ),
      title: widget.title,
      titleColor: enabled ? null : disabledColor,
      value: value,
      values: widget.values,
      labelFor: widget.labelFor,
      onChanged: !_saving && enabled ? _save : null,
    );
  }
}

class _SettingsSectionCard {
  const _SettingsSectionCard({
    required this.title,
    required this.children,
    this.leadingContent,
    this.childrenUseOwnCards = false,
  });

  final String title;
  final List<Widget> children;
  final Widget? leadingContent;
  final bool childrenUseOwnCards;

  Widget buildCard(Key titleKey) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            key: titleKey,
            header: true,
            label: title,
            child: const SizedBox(height: AppPageHeaderMetrics.contentHeight),
          ),
          const SizedBox(height: 8),
          if (leadingContent != null) ...[
            leadingContent!,
            const SizedBox(height: 12),
          ],
          if (childrenUseOwnCards)
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            )
          else
            AppSettingsGroupCard(children: children),
        ],
      ),
    );
  }
}

class _SettingsSectionTitlePill extends StatelessWidget {
  const _SettingsSectionTitlePill({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicHeaderBarStyle;
    return Semantics(
      header: true,
      child: Align(
        alignment: Alignment.centerLeft,
        child: HeaderFloatingSurface(
          followBarGlass: true,
          radius: isClassic
              ? tokens.classicRadiusField
              : AppPageHeaderMetrics.buttonSize / 2,
          height: isClassic ? 32 : AppPageHeaderMetrics.contentHeight,
          padding: EdgeInsets.symmetric(horizontal: isClassic ? 12 : 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth:
                  (MediaQuery.sizeOf(context).width -
                          MediaQuery.paddingOf(context).horizontal -
                          64)
                      .clamp(0.0, double.infinity),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                      fontWeight:
                          Theme.of(context).platform == TargetPlatform.windows
                          ? FontWeight.w600
                          : FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UpdateSettingsTile extends StatelessWidget {
  const _UpdateSettingsTile({
    required this.checking,
    required this.downloading,
    required this.progress,
    required this.updateInfo,
    required this.currentVersion,
    required this.textStyle,
    required this.onCheck,
  });

  final bool checking;
  final bool downloading;
  final double? progress;
  final AppUpdateInfo? updateInfo;
  final Future<AppVersionInfo> currentVersion;
  final TextStyle? textStyle;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final busy = checking || downloading;

    return AppEntryInkWell(
      borderRadius: BorderRadius.circular(
        AppDesignTokens.of(context).radiusCard,
      ),
      onTap: busy ? null : onCheck,
      child: ListTile(
        enabled: !busy,
        leading: _settingsIcon(
          Icons.system_update_alt_rounded,
          busy ? cs.onSurface.withValues(alpha: 0.38) : cs.primary,
        ),
        title: _SettingsTitleBlock(
          title: i18n.tr('check_updates'),
          subtitle: _UpdateSubtitle(
            checking: checking,
            downloading: downloading,
            progress: progress,
            updateInfo: updateInfo,
            currentVersion: currentVersion,
            textStyle: textStyle,
          ),
        ),
        trailing: SizedBox(
          width: 40,
          height: 40,
          child: Center(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : kAppFadeDuration,
              switchInCurve: kAppFadeCurve,
              switchOutCurve: kAppFadeCurve,
              child: busy
                  ? const SizedBox(
                      key: ValueKey('busy'),
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    )
                  : Icon(
                      Icons.refresh_rounded,
                      key: const ValueKey('idle'),
                      size: 20,
                      color: cs.onSurfaceVariant,
                    ),
            ),
          ),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      ),
    );
  }
}

class _UpdateSubtitle extends StatelessWidget {
  const _UpdateSubtitle({
    required this.checking,
    required this.downloading,
    required this.progress,
    required this.updateInfo,
    required this.currentVersion,
    required this.textStyle,
  });

  final bool checking;
  final bool downloading;
  final double? progress;
  final AppUpdateInfo? updateInfo;
  final Future<AppVersionInfo> currentVersion;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kAppFadeDuration,
      switchInCurve: kAppFadeCurve,
      switchOutCurve: kAppFadeCurve,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [...previousChildren, ?currentChild],
      ),
      child: KeyedSubtree(
        key: ValueKey((checking, downloading, updateInfo?.status)),
        child: _buildStatus(context),
      ),
    );
  }

  Widget _buildStatus(BuildContext context) {
    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    if (checking) {
      return Text(
        i18n.tr('checking_updates'),
        softWrap: true,
        style: textStyle,
      );
    }
    if (downloading) {
      final value = progress;
      final percent = value == null ? '--' : '${(value * 100).round()}';
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            i18n.tr('downloading_update', {'percent': percent}),
            softWrap: true,
            style: textStyle,
          ),
          if (value != null) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: value,
              minHeight: 4,
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCapsule,
              ),
            ),
          ],
        ],
      );
    }
    final info = updateInfo;
    if (info != null) {
      final key = switch (info.status) {
        AppUpdateStatus.updateAvailable => 'update_available_subtitle',
        AppUpdateStatus.noCompatibleRelease => 'update_no_compatible_release',
        AppUpdateStatus.missingAsset => 'update_missing_asset',
        AppUpdateStatus.missingChecksum => 'update_missing_checksum',
        _ => 'check_updates_subtitle_latest',
      };
      return Text(
        i18n.tr(key, {'version': info.latestVersionName}),
        softWrap: true,
        style: textStyle,
      );
    }
    return FutureBuilder<AppVersionInfo>(
      future: currentVersion,
      builder: (context, snapshot) => Text(
        i18n.tr('current_version_label', {
          'version': snapshot.data?.versionName ?? '...',
        }),
        softWrap: true,
        style: textStyle,
      ),
    );
  }
}

ButtonStyle _settingsCompactTonalButtonStyle(
  BuildContext context, {
  required double height,
}) => appTonalButtonStyle(context, minHeight: height);

Widget _secretVisibilityButton(
  AppLanguageProvider i18n,
  bool obscure,
  VoidCallback? toggle,
) => IconButton(
  tooltip: i18n.tr(obscure ? 'show_password' : 'hide_password'),
  onPressed: toggle,
  icon: Icon(
    obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined,
  ),
);

Widget _settingsTextField({
  Key? key,
  required TextEditingController controller,
  required String label,
  required bool enabled,
  String? hint,
  String? error,
  Widget? suffixIcon,
  ValueChanged<String>? onChanged,
  bool numeric = false,
  bool? obscure,
}) => TextField(
  key: key,
  contextMenuBuilder: buildAppEditableTextMenu,
  controller: controller,
  enabled: enabled,
  onChanged: onChanged,
  obscureText: obscure ?? false,
  enableSuggestions: obscure == null,
  autocorrect: false,
  keyboardType: numeric ? TextInputType.number : TextInputType.text,
  decoration: InputDecoration(
    labelText: label,
    hintText: hint,
    errorText: error,
    suffixIcon: suffixIcon,
  ),
);
