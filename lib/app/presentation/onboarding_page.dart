import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/widgets/app_buttons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/app_bootstrap_controller.dart';
import '../state/app_runtime_providers.dart';
import '../../core/widgets/app_brand_icon.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import '../../core/persistence/app_preferences.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/mobile_overlay_inset.dart';
import '../../core/widgets/page_header_inset.dart';
import '../../core/widgets/top_page_header.dart';
import '../../core/widgets/windows_smooth_scroll_controller.dart';

class OnboardingGate extends ConsumerStatefulWidget {
  const OnboardingGate({super.key, required this.child, this.initiallyVisible});

  final Widget child;
  final bool? initiallyVisible;

  @override
  ConsumerState<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends ConsumerState<OnboardingGate> {
  late bool _showOnboarding =
      widget.initiallyVisible ?? AppPreferences.shouldShowOnboardingSync();

  bool _completing = false;

  Future<void> _complete() async {
    if (_completing) return;
    setState(() => _completing = true);
    final saved = await AppPreferences.completeOnboarding();
    if (!mounted) return;
    setState(() {
      _completing = false;
      if (saved) _showOnboarding = false;
    });
    if (!saved) {
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('operation_failed_retry'),
        tone: AppFeedbackTone.destructive,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedSwitcher(
      duration: reducedMotion ? Duration.zero : kAppMotionStandard,
      switchInCurve: kAppSpringCurve,
      switchOutCurve: Curves.easeInCubic,
      child: _showOnboarding
          ? OnboardingPage(
              key: const ValueKey<String>('onboarding_gate_page'),
              onComplete: _complete,
              isCompleting: _completing,
            )
          : KeyedSubtree(
              key: const ValueKey<String>('onboarding_gate_ready'),
              child: widget.child,
            ),
    );
  }
}

/// Keeps the onboarding decision stable while starting the full runtime only
/// after a fresh install has rendered its first onboarding frame.
class OnboardingRuntimeGate extends StatefulWidget {
  const OnboardingRuntimeGate({
    super.key,
    required this.showOnboarding,
    required this.runtimeController,
    required this.child,
  });

  final bool showOnboarding;
  final AppBootstrapController runtimeController;
  final Widget child;

  @override
  State<OnboardingRuntimeGate> createState() => _OnboardingRuntimeGateState();
}

class _OnboardingRuntimeGateState extends State<OnboardingRuntimeGate> {
  @override
  void initState() {
    super.initState();
    if (widget.showOnboarding) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(widget.runtimeController.initialize());
        });
        WidgetsBinding.instance.scheduleFrame();
      });
    }
  }

  @override
  Widget build(BuildContext context) => OnboardingGate(
    initiallyVisible: widget.showOnboarding,
    child: widget.child,
  );
}

class OnboardingPage extends ConsumerWidget {
  const OnboardingPage({
    super.key,
    required this.onComplete,
    this.isCompleting = false,
  });

  final Future<void> Function() onComplete;
  final bool isCompleting;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final actions = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPrimaryButton(
          autofocus: true,
          onPressed: isCompleting ? null : onComplete,
          isLoading: isCompleting,
          label: i18n.tr('onboarding_start'),
        ),
        const SizedBox(height: AppSpacing.xs),
        AppSecondaryButton(
          onPressed: () => Navigator.of(context).push(
            buildAppPageRoute<void>(
              context: context,
              child: const PrivacySummaryPage(),
            ),
          ),
          label: i18n.tr('privacy_summary_action'),
        ),
      ],
    );
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 560,
                    minHeight: (constraints.maxHeight - AppSpacing.lg * 2).clamp(
                      0.0,
                      double.infinity,
                    ),
                  ),
                  child: IntrinsicHeight(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Spacer(),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Container(
                            width: 72,
                            height: 72,
                            decoration: BoxDecoration(
                              color: cs.primaryContainer,
                              borderRadius: BorderRadius.circular(
                                AppDesignTokens.of(context).radiusSection,
                              ),
                            ),
                              child: const AppBrandIcon(size: 72),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.lg),
                          Semantics(
                            header: true,
                            child: Text(
                              i18n.tr('onboarding_title'),
                              style: Theme.of(context).textTheme.headlineMedium,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            i18n.tr('onboarding_subtitle'),
                            style: Theme.of(context).textTheme.bodyLarge
                                ?.copyWith(color: cs.onSurfaceVariant),
                          ),
                          const SizedBox(height: AppSpacing.xl),
                          _TrustPoint(
                            icon: Icons.folder_copy_rounded,
                            text: i18n.tr('onboarding_local'),
                          ),
                          _TrustPoint(
                            icon: Icons.cloud_rounded,
                            text: i18n.tr('onboarding_online_optional'),
                          ),
                          _TrustPoint(
                            icon: Icons.admin_panel_settings_rounded,
                            text: i18n.tr('onboarding_permissions'),
                          ),
                          const Spacer(flex: 2),
                          const SizedBox(height: AppSpacing.md),
                          if (isWindows)
                            Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 320,
                                ),
                                child: actions,
                              ),
                            )
                          else
                            actions,
                        ],
                      ),
                    ),
                  ),
                ),
              ).withWindowsSmoothScroll();
            },
          ),
        ),
      );
  }
}

class _TrustPoint extends StatelessWidget {
  const _TrustPoint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(
                AppDesignTokens.of(context).radiusCard,
              ),
            ),
            child: Icon(
              icon,
              size: AppDesignTokens.opticalIconSize(icon, 21),
              color: cs.primary,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PrivacySummaryPage extends ConsumerWidget {
  const PrivacySummaryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final tokens = AppDesignTokens.of(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final topInset = AppPageHeaderMetrics.contentTopInset(context);
    final bottomInset =
        math.max(mediaPadding.bottom, MobileOverlayInset.of(context)) + 32;
    return Scaffold(
      body: PageHeaderInset(
        topInset: topInset,
        child: Stack(
          children: [
            AppPageContentTransition(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  tokens.pageHorizontalPadding + mediaPadding.left,
                  topInset,
                  tokens.pageHorizontalPadding + mediaPadding.right,
                  bottomInset,
                ),
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: tokens.readableContentMaxWidth,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _PrivacySection(
                            icon: Icons.storage_rounded,
                            title: i18n.tr('privacy_summary_local_title'),
                            body: i18n.tr('privacy_summary_local_body'),
                          ),
                          _PrivacySection(
                            icon: Icons.public_rounded,
                            title: i18n.tr('privacy_summary_network_title'),
                            body: i18n.tr('privacy_summary_network_body'),
                          ),
                          _PrivacySection(
                            icon: Icons.bug_report_rounded,
                            title: i18n.tr('privacy_summary_diagnostics_title'),
                            body: i18n.tr('privacy_summary_diagnostics_body'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ).withWindowsSmoothScroll(),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                icon: Icons.privacy_tip_rounded,
                title: i18n.tr('privacy_summary_title'),
                leading: const AppHeaderBackButton(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacySection extends StatelessWidget {
  const _PrivacySection({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Padding(
        padding: AppControlMetrics.cardContentPadding,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: AppSpacing.xxs),
                  Text(body, style: Theme.of(context).textTheme.bodyMedium),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
