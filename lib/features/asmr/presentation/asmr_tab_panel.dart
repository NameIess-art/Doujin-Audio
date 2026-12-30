part of 'asmr_tab.dart';

class _AsmrPanelCard extends StatelessWidget {
  const _AsmrPanelCard({
    required this.header,
    required this.child,
    required this.actions,
  });

  final AppEditPanelHeader header;
  final Widget child;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: header,
        ),
        const SizedBox(height: AppSpacing.md),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: child,
          ).withWindowsSmoothScroll(),
        ),
        const SizedBox(height: AppSpacing.lg),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: AppDialogActions(children: actions),
        ),
      ],
    ),
  );
}

class _AsmrAccountStatusLine extends StatelessWidget {
  const _AsmrAccountStatusLine({
    required this.icon,
    required this.text,
    this.color,
    this.tabularFigures = false,
  });

  final IconData icon;
  final Color? color;
  final String text;
  final bool tabularFigures;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        children: [
          Container(
            width: tokens.iconContainerSize,
            height: tokens.iconContainerSize,
            decoration: BoxDecoration(
              color: (color ?? cs.primary).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(tokens.radiusSmall),
            ),
            child: Icon(
              icon,
              size: AppDesignTokens.opticalIconSize(icon, 20),
              color: color ?? cs.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: color ?? cs.onSurface,
                fontFeatures: tabularFigures
                    ? const [FontFeature.tabularFigures()]
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AsmrAccountPanel extends ConsumerStatefulWidget {
  const _AsmrAccountPanel({this.preferRelogin = false});

  final bool preferRelogin;

  @override
  ConsumerState<_AsmrAccountPanel> createState() => _AsmrAccountPanelState();
}

class _AsmrAccountPanelState extends ConsumerState<_AsmrAccountPanel> {
  final TextEditingController _accountController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _submitting = false;
  bool _obscurePassword = true;
  bool _reloginMode = false;

  @override
  void initState() {
    super.initState();
    if (widget.preferRelogin) {
      final authState = ref.read(asmrAuthStateProvider).value;
      if (authState?.isLoggedIn == true) {
        _accountController.text = authState!.userName;
        _reloginMode = true;
      }
    }
  }

  @override
  void dispose() {
    _accountController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _resetPassword() {
    _passwordController.clear();
    _obscurePassword = true;
  }

  Future<void> _login() async {
    if (_submitting) {
      return;
    }
    final account = _accountController.text;
    final password = _passwordController.text;
    if (account.trim().isEmpty || password.isEmpty) {
      return;
    }
    setState(() => _submitting = true);
    try {
      final controller = ref.read(asmrLibraryControllerProvider);
      if (controller == null) return;
      await controller.loginAsmrAccount(account, password);
      TextInput.finishAutofillContext();
      if (!mounted) {
        return;
      }
      _resetPassword();
      if (_reloginMode) {
        setState(() => _reloginMode = false);
      }
      showAppSnackBar(
        context,
        ref.read(appLanguageProviderInstanceProvider).tr('asmr_login_success'),
        tone: AppFeedbackTone.success,
        icon: Icons.verified_user_rounded,
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final isCredentialError =
          AsmrApiException.isAuthenticationError(error) ||
          (error is AsmrApiException &&
              error.statusCode == HttpStatus.badRequest);
      if (!isCredentialError && shouldShowAsmrUnavailableFeedback(error)) {
        showAsmrUnavailableFeedback(
          context: context,
          i18n: i18n,
          error: error,
          onRetry: () {
            if (mounted && !_submitting) unawaited(_login());
          },
        );
        return;
      }
      showAppSnackBar(
        context,
        isCredentialError
            ? i18n.tr('asmr_login_failed')
            : localizedAsmrCatalogErrorText(i18n, error),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _sync() async {
    if (_submitting) {
      return;
    }
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null) return;
    setState(() => _submitting = true);
    try {
      await controller.syncAsmrAccount(force: true);
      if (!mounted) {
        return;
      }
      final syncState = controller.syncViewState;
      final failed = syncState.phase == AsmrSyncPhase.failed;
      final authExpired = _isAuthExpired(syncState.lastError);
      final serverUnavailable = AsmrApiException.isServerUnavailable(
        syncState.lastError,
      );
      if (serverUnavailable) {
        showAsmrUnavailableFeedback(
          context: context,
          i18n: ref.read(appLanguageProviderInstanceProvider),
          error: syncState.lastError!,
          onRetry: () {
            if (mounted && !_submitting) unawaited(_sync());
          },
        );
        return;
      }
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr(
              authExpired
                  ? 'asmr_token_expired'
                  : failed
                  ? 'asmr_account_sync_failed'
                  : 'asmr_account_sync_done',
            ),
        tone: failed ? AppFeedbackTone.destructive : AppFeedbackTone.success,
        icon: failed ? Icons.sync_problem_rounded : Icons.sync_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _importPlaylists() async {
    if (_submitting) return;
    final controller = ref.read(asmrLibraryControllerProvider);
    final collections = ref.read(collectionControllerProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    if (controller == null || collections == null) {
      showAppSnackBar(context, i18n.tr('operation_failed_retry'));
      return;
    }
    setState(() => _submitting = true);
    try {
      final result = await controller.loadAccountPlaylists();
      if (!mounted) return;
      if (result.playlists.isEmpty) {
        showAppSnackBar(context, i18n.tr('asmr_playlists_empty'));
        return;
      }
      final selected = <String>{};
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => AppDialog(
            title: i18n.tr('asmr_import_playlists'),
            icon: Icons.playlist_add_rounded,
            content: SizedBox(
              width: 380,
              child: Theme(
                data: AppEntryInkWell.entryTheme(context),
                child: ListTileTheme.merge(
                  minTileHeight: AppControlMetrics.modalTileMinHeight(
                    Theme.of(context).platform,
                  ),
                  minVerticalPadding:
                      AppControlMetrics.modalTileMinVerticalPadding,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDesignTokens.of(context).radiusCard,
                    ),
                  ),
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: result.playlists.length,
                    itemBuilder: (context, index) {
                      final playlist = result.playlists[index];
                      return CheckboxListTile(
                        contentPadding: AppControlMetrics.modalTilePadding,
                        title: Text(playlist.name),
                        value: selected.contains(playlist.id),
                        onChanged: (v) => update(() {
                          if (v == true) {
                            selected.add(playlist.id);
                          } else {
                            selected.remove(playlist.id);
                          }
                        }),
                      );
                    },
                  ),
                ),
              ),
            ),
            actions: AppDialogActions(
              children: [
                AppSecondaryButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  label: i18n.tr('cancel'),
                ),
                AppPrimaryButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.of(dialogContext).pop(true),
                  label: i18n.tr('confirm'),
                ),
              ],
            ),
          ),
        ),
      );
      if (confirmed != true || !mounted) return;
      final count = await controller.importPlaylists(
        result.epoch,
        result.playlists.where((item) => selected.contains(item.id)).toList(),
        collections,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          i18n.tr('asmr_playlist_result', {
            'count': count,
            'total': selected.length,
          }),
          tone: count == selected.length
              ? AppFeedbackTone.success
              : AppFeedbackTone.warning,
        );
      }
    } catch (error, stack) {
      AppLogService.warning(
        'asmr_playlist_request_failed',
        error: error,
        stackTrace: stack,
      );
      if (mounted) showAppSnackBar(context, i18n.tr('operation_failed_retry'));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _logout() async {
    if (_submitting) {
      return;
    }
    final controller = ref.read(asmrLibraryControllerProvider);
    if (controller == null) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final pendingCount = controller.syncViewState.pendingCount;
    final confirmMessage = pendingCount > 0
        ? '${i18n.tr('asmr_logout_confirm_message')}\n\n${i18n.tr('asmr_logout_pending_warning', {'count': pendingCount})}'
        : i18n.tr('asmr_logout_confirm_message');
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('asmr_logout_confirm_title'),
      message: confirmMessage,
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('asmr_logout_action'),
      icon: Icons.logout_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _submitting = true);
    try {
      await controller.logoutAsmrAccount();
      if (!mounted) {
        return;
      }
      _resetPassword();
      showAppSnackBar(
        context,
        ref.read(appLanguageProviderInstanceProvider).tr('asmr_logout_success'),
        icon: Icons.logout_rounded,
        tone: AppFeedbackTone.success,
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    ref.listen(asmrAuthStateProvider, (previous, next) {
      if (previous?.value?.isLoggedIn == true &&
          next.value?.isLoggedIn == false) {
        _resetPassword();
      }
    });
    final authState =
        ref.watch(asmrAuthStateProvider).value ??
        const AsmrAuthViewState(
          isLoggedIn: false,
          isRestoring: true,
          userName: '',
          revision: 0,
        );
    final syncState =
        ref.watch(asmrSyncStateProvider).value ??
        const AsmrSyncViewState(
          phase: AsmrSyncPhase.idle,
          lastSyncAt: null,
          pendingCount: 0,
          lastError: null,
          revision: 0,
        );
    final syncing = syncState.phase == AsmrSyncPhase.syncing;
    final busy = syncing || _submitting;
    final header = AppEditPanelHeader(
      icon: Icons.account_circle_rounded,
      title: i18n.tr('asmr_account_title'),
    );

    Widget content;
    String contentKey;
    if (authState.isRestoring) {
      contentKey = 'asmr_account_restoring';
      content = _AsmrPanelCard(
        header: header,
        actions: [
          AppSecondaryButton(
            label: i18n.tr('close'),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Center(
            child: AppLoadingTitle(
              loading: true,
              child: Text(i18n.tr('asmr_account_restoring')),
            ),
          ),
        ),
      );
    } else if (!authState.isLoggedIn || _reloginMode) {
      contentKey = 'asmr_account_login';
      content = ListenableBuilder(
        listenable: Listenable.merge([_accountController, _passwordController]),
        builder: (context, fields) {
          final canLogin =
              _accountController.text.trim().isNotEmpty &&
              _passwordController.text.isNotEmpty &&
              !_submitting;
          return AppEditPanelForm(
            header: header,
            cancelLabel: i18n.tr('close'),
            submitLabel: i18n.tr(
              _submitting ? 'asmr_logging_in' : 'asmr_login_action',
            ),
            onCancel: _submitting ? null : () => Navigator.of(context).pop(),
            onSubmit: canLogin ? _login : null,
            fields: fields!,
          );
        },
        child: AutofillGroup(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                contextMenuBuilder: buildAppEditableTextMenu,
                controller: _accountController,
                enabled: !_submitting,
                autofillHints: const [AutofillHints.username],
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: i18n.tr('asmr_login_account'),
                  prefixIcon: Icon(
                    Icons.person_outline_rounded,
                    size: AppDesignTokens.opticalIconSize(
                      Icons.person_outline_rounded,
                      24,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                contextMenuBuilder: buildAppEditableTextMenu,
                controller: _passwordController,
                enabled: !_submitting,
                autofillHints: const [AutofillHints.password],
                obscureText: _obscurePassword,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => unawaited(_login()),
                decoration: InputDecoration(
                  labelText: i18n.tr('asmr_login_password'),
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  suffixIcon: IconButton(
                    style: appIconButtonStyle(),
                    onPressed: _submitting
                        ? null
                        : () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                    tooltip: i18n.tr(
                      _obscurePassword ? 'show_password' : 'hide_password',
                    ),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      final lastSyncAt = syncState.lastSyncAt;
      final authExpired =
          syncState.phase == AsmrSyncPhase.failed &&
          _isAuthExpired(syncState.lastError);
      final cs = Theme.of(context).colorScheme;
      final tokens = AppDesignTokens.of(context);
      final syncColor = switch (syncState.phase) {
        AsmrSyncPhase.failed => cs.error,
        AsmrSyncPhase.syncing => cs.primary,
        _ when syncState.pendingCount > 0 => tokens.warning,
        _ => tokens.success,
      };
      final divider = Divider(
        height: 1,
        thickness: 1,
        indent: 12,
        endIndent: 12,
        color: appOverlayBorderColor(cs, tokens),
      );
      contentKey = 'asmr_account_logged_in';
      content = _AsmrPanelCard(
        header: header,
        actions: [
          AppSecondaryButton(
            label: i18n.tr('asmr_logout_action'),
            isDestructive: true,
            onPressed: busy ? null : _logout,
          ),
          if (authExpired)
            AppPrimaryButton(
              key: const ValueKey<String>('asmr_account_relogin_button'),
              label: i18n.tr('asmr_relogin'),
              onPressed: busy
                  ? null
                  : () {
                      _accountController.text = authState.userName;
                      _resetPassword();
                      setState(() => _reloginMode = true);
                    },
            )
          else
            AppPrimaryButton(
              label: syncing
                  ? i18n.tr('asmr_account_syncing')
                  : i18n.tr('asmr_account_sync_now'),
              isLoading: syncing,
              onPressed: busy ? null : _sync,
            ),
        ],
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(tokens.radiusCard),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _AsmrAccountStatusLine(
                icon: Icons.person_outline_rounded,
                text: i18n.tr('asmr_logged_in_as', {
                  'name': authState.userName.isEmpty ? '-' : authState.userName,
                }),
              ),
              if (!authExpired) ...[
                divider,
                Padding(
                  padding: AppControlMetrics.cardInsetPadding,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: AppLabelledButton(
                      TextButton.icon,
                      style: appCompactTextButtonStyle(
                        platform: Theme.of(context).platform,
                      ),
                      onPressed: busy ? null : _importPlaylists,
                      icon: const Icon(
                        Icons.playlist_add_rounded,
                        size: AppControlMetrics.buttonIconSize,
                      ),
                      label: Text(i18n.tr('asmr_import_playlists')),
                    ),
                  ),
                ),
              ],
              divider,
              _AsmrAccountStatusLine(
                icon: Icons.schedule_rounded,
                tabularFigures: true,
                text: lastSyncAt == null
                    ? i18n.tr('asmr_account_not_synced')
                    : i18n.tr('asmr_account_last_sync', {
                        'time': _formatAsmrSyncTime(lastSyncAt),
                      }),
              ),
              divider,
              _AsmrAccountStatusLine(
                color: syncColor,
                tabularFigures: syncState.pendingCount > 0,
                icon: syncState.phase == AsmrSyncPhase.failed
                    ? Icons.sync_problem_rounded
                    : Icons.sync_rounded,
                text: _syncStatusText(i18n, syncState),
              ),
            ],
          ),
        ),
      );
    }
    final effects = AppInteractionEffects.of(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : effects.menuSwitchEnterDuration;
    return AnimatedSize(
      alignment: Alignment.topCenter,
      clipBehavior: Clip.none,
      duration: duration,
      curve: kAppFadeCurve,
      child: AnimatedSwitcher(
        duration: duration,
        switchInCurve: kAppFadeCurve,
        switchOutCurve: kAppFadeCurve,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topCenter,
          children: [
            for (final child in [...previous, ?current])
              child == current
                  ? child
                  : Align(widthFactor: 0, heightFactor: 0, child: child),
          ],
        ),
        transitionBuilder: (child, animation) =>
            AppFadeTransition(opacity: animation, child: child),
        child: KeyedSubtree(key: ValueKey(contentKey), child: content),
      ),
    );
  }

  String _syncStatusText(
    AppLanguageProvider i18n,
    AsmrSyncViewState syncState,
  ) {
    if (syncState.phase == AsmrSyncPhase.syncing) {
      return i18n.tr('asmr_account_syncing');
    }
    if (syncState.phase == AsmrSyncPhase.failed) {
      if (_isAuthExpired(syncState.lastError)) {
        return i18n.tr('asmr_token_expired');
      }
      if (AsmrApiException.isServerUnavailable(syncState.lastError)) {
        return i18n.tr('asmr_one_server_unavailable_retry');
      }
      return i18n.tr('asmr_account_sync_failed');
    }
    if (syncState.pendingCount > 0) {
      return i18n.tr('asmr_account_pending_count', {
        'count': syncState.pendingCount.toString(),
      });
    }
    return i18n.tr('asmr_account_sync_done');
  }

  bool _isAuthExpired(Object? error) =>
      error != null && AsmrApiException.isAuthenticationError(error);
}

String _formatAsmrSyncTime(DateTime value) {
  final local = value.toLocal();
  return '${formatDateYmd(local)} ${formatClockTime(local.hour, local.minute)}';
}
