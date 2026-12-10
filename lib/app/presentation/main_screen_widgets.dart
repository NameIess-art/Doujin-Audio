part of 'main_screen.dart';

class _AmbientBackground extends StatelessWidget {
  const _AmbientBackground({this.tinyMode = false});

  final bool tinyMode;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (tinyMode) {
      return DecoratedBox(decoration: BoxDecoration(color: cs.surface));
    }
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border(
            top: BorderSide(color: cs.primary.withValues(alpha: 0.045)),
          ),
        ),
      ),
    );
  }
}

class _BottomDestinationInkResponse extends StatefulWidget {
  const _BottomDestinationInkResponse({
    required this.inkKey,
    required this.onTap,
    required this.inkRect,
    required this.child,
  });

  final Key inkKey;
  final VoidCallback onTap;

  /// Ink bounds in this response's local coordinates. Read at paint time so
  /// press, hover and focus feedback track the selection indicator while the
  /// dock morphs.
  final RectCallback inkRect;
  final Widget child;

  @override
  State<_BottomDestinationInkResponse> createState() =>
      _BottomDestinationInkResponseState();
}

class _BottomDestinationInkResponseState
    extends State<_BottomDestinationInkResponse> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return _BottomDestinationInk(
      inkRect: widget.inkRect,
      key: widget.inkKey,
      onTap: widget.onTap,
      hoverColor: appHoverTint(colors),
      splashColor: appPressedTint(colors),
      statesController: _states,
      child: AppTouchFeedback(
        enabled: true,
        child: AppButtonIcon(states: _states, child: widget.child),
      ),
    );
  }
}

/// Keeps the full destination cell as the hit target while confining ink to
/// the selection indicator's inset capsule.
class _BottomDestinationInk extends InkResponse {
  _BottomDestinationInk({
    super.key,
    required this.inkRect,
    required super.onTap,
    required super.hoverColor,
    required super.splashColor,
    required super.statesController,
    required super.child,
  }) : super(
         mouseCursor: WidgetStateMouseCursor.clickable,
         enableFeedback: false,
         // Consume long presses so they do not turn into navigation taps.
         onLongPress: () {},
         containedInkWell: true,
         highlightShape: BoxShape.rectangle,
         customBorder: const StadiumBorder(),
         highlightColor: Colors.transparent,
         splashFactory: AppTapHighlightFactory.button,
       );

  final RectCallback inkRect;

  @override
  RectCallback getRectCallback(RenderBox referenceBox) => inkRect;
}

class _GlobalUpdateOperationBanner extends ConsumerWidget {
  const _GlobalUpdateOperationBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final operation = ref.watch(
      uiOperationForScopeProvider(UiOperationScope.settingsUpdate),
    );
    final isDownloadOperation = operation.labelKey == 'downloading_update';
    if (!isDownloadOperation || (!operation.isBusy && !operation.hasError)) {
      return const SizedBox.shrink();
    }

    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final hasError = operation.hasError;
    final progress = operation.progress;
    final percent = progress == null ? '--' : '${(progress * 100).round()}';
    final message = hasError
        ? i18n.tr('update_download_failed_next_step')
        : i18n.tr('downloading_update', {'percent': percent});
    return AppOperationFeedback(
      routeScoped: false,
      persistent: !hasError,
      tone: hasError ? AppFeedbackTone.destructive : AppFeedbackTone.info,
      icon: hasError ? Icons.error_outline_rounded : Icons.download_rounded,
      title: hasError
          ? i18n.tr('update_download_failed')
          : i18n.tr('download_update'),
      message: message,
      actionLabel: hasError ? i18n.tr('close') : null,
      onAction: hasError
          ? () => ref
                .read(uiOperationServiceProvider)
                .clear(UiOperationScope.settingsUpdate)
          : null,
    );
  }
}

class _TimerPresentation {
  const _TimerPresentation({
    required this.duration,
    required this.remaining,
    required this.active,
    required this.mode,
  });

  final Duration? duration;
  final Duration? remaining;
  final bool active;
  final TimerMode? mode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _TimerPresentation &&
        other.duration == duration &&
        other.remaining == remaining &&
        other.active == active &&
        other.mode == mode;
  }

  @override
  int get hashCode => Object.hash(duration, remaining, active, mode);
}
