part of 'asmr_tab.dart';

class _AsmrDownloadProgressInlineButton extends ConsumerWidget {
  const _AsmrDownloadProgressInlineButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final state =
        ref.watch(asmrDownloadButtonViewStateProvider).value ??
        const AsmrDownloadButtonViewState(visible: false, progress: null);
    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedSize(
      duration: reducedMotion ? Duration.zero : kAppMotionFast,
      curve: kAppSpringCurve,
      alignment: Alignment.centerRight,
      child: AppDeferredFade(
        visible: state.visible,
        beginScale: 0.88,
        fadeInDuration: kAppMotionFast,
        fadeOutDuration: const Duration(milliseconds: 160),
        child: Padding(
          padding: const EdgeInsets.only(
            left: AppPageHeaderMetrics.buttonSpacing,
          ),
          child: HeaderFloatingButton(
            child: IconButton(
              icon: RepaintBoundary(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (state.progress == null)
                      const Icon(Icons.downloading_rounded)
                    else
                      const Icon(Icons.arrow_downward_rounded, size: 16),
                    if (state.progress != null)
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: TweenAnimationBuilder<double>(
                          tween: Tween<double>(end: state.progress!),
                          duration: reducedMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 110),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, _) =>
                              CircularProgressIndicator(
                                value: value,
                                strokeWidth: 2,
                                backgroundColor: Theme.of(
                                  context,
                                ).colorScheme.primary.withValues(alpha: 0.18),
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                      ),
                  ],
                ),
              ),
              tooltip: i18n.tr('downloads'),
              onPressed: () {
                Navigator.of(context).push(
                  buildAppPageRoute<void>(
                    context: context,
                    child: const AsmrDownloadTaskPage(),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _AsmrAccountButton extends ConsumerWidget {
  const _AsmrAccountButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final isLoggedIn = ref.watch(
      asmrAuthStateProvider.select((state) => state.value?.isLoggedIn ?? false),
    );
    final syncStatus = ref.watch(
      asmrSyncStateProvider.select((state) {
        final value = state.value;
        return (
          failed: value?.phase == AsmrSyncPhase.failed,
          hasPending: (value?.pendingCount ?? 0) > 0,
        );
      }),
    );
    final syncFailed = syncStatus.failed;
    final hasPending = syncStatus.hasPending;
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final badgeColor = !isLoggedIn
        ? null
        : syncFailed
        ? cs.error
        : hasPending
        ? tokens.warning
        : tokens.success;
    return IconButton(
      onPressed: onPressed,
      icon: Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(
            Icons.account_circle_rounded,
            color: syncFailed && isLoggedIn ? cs.error : null,
          ),
          if (badgeColor != null)
            Positioned(
              right: -1,
              top: -1,
              child: Container(
                key: ValueKey<String>(
                  syncFailed
                      ? 'asmr_account_status_error'
                      : hasPending
                      ? 'asmr_account_status_pending'
                      : 'asmr_account_status_logged_in',
                ),
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: badgeColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: HeaderFloatingSurface.backgroundColorFor(cs),
                    width: 1.5,
                  ),
                ),
              ),
            ),
        ],
      ),
      tooltip: i18n.tr('asmr_account_menu'),
    );
  }
}

String _asmrCategoryLabel(
  AppLanguageProvider i18n,
  AsmrCategoryType category, {
  required bool? ascending,
}) {
  final label = i18n.tr('asmr_category_${category.name}');
  if (ascending == null || !_canSortAsmrCategory(category)) return label;
  return '$label ${ascending ? '\u2191' : '\u2193'}';
}
