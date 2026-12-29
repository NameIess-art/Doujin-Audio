import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/interaction_effects.dart';
import '../../core/logging/app_log_service.dart';
import '../../core/platform/platform_channels.dart';
import '../state/app_runtime_providers.dart';
import '../../core/widgets/app_brand_icon.dart';
import '../localization/app_language_en.dart';
import '../localization/app_language_ja.dart';
import '../localization/app_language_provider.dart';
import '../localization/app_language_zh.dart';
import '../theme/app_styles.dart';
import '../theme/app_design_tokens.dart';

Future<void> _runWindowCommand(
  Future<void> Function(WindowsWindowCommand) runCommand,
  WindowsWindowCommand command,
) async {
  try {
    await runCommand(command);
  } catch (error, stackTrace) {
    AppLogService.warning(
      'windows_window_command_failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

Future<void> _syncCaptionVisible(
  Future<void> Function(bool visible) setCaptionVisible,
  bool visible,
) async {
  try {
    await setCaptionVisible(visible);
  } catch (error, stackTrace) {
    AppLogService.warning(
      'windows_caption_visible_sync_failed',
      error: error,
      stackTrace: stackTrace,
    );
  }
}

/// Moves the window like the caption when its area is dragged. Place it behind
/// interactive content so only otherwise unhandled space receives the input.
class WindowsWindowDragArea extends StatefulWidget {
  const WindowsWindowDragArea({
    super.key,
    required this.child,
    this.runCommand,
    this.allowMaximize = true,
    this.allowSystemMenu = false,
  });

  final Widget child;
  final Future<void> Function(WindowsWindowCommand)? runCommand;
  final bool allowMaximize;
  final bool allowSystemMenu;

  @override
  State<WindowsWindowDragArea> createState() => _WindowsWindowDragAreaState();
}

class _WindowsWindowDragAreaState extends State<WindowsWindowDragArea> {
  static const double _mouseDragSlop = 4.0;

  int? _activePointer;
  Offset _downPosition = Offset.zero;
  bool _dragStarted = false;
  int? _pendingDoubleClickPointer;
  Duration? _lastPrimaryDownTime;
  Offset? _lastPrimaryDownPosition;

  void _handlePointerDown(
    PointerDownEvent event,
    Future<void> Function(WindowsWindowCommand) commandRunner,
  ) {
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    final previousTime = _lastPrimaryDownTime;
    final previousPosition = _lastPrimaryDownPosition;
    if (widget.allowMaximize &&
        previousTime != null &&
        previousPosition != null) {
      final elapsed = event.timeStamp - previousTime;
      final distance = (event.position - previousPosition).distance;
      if (elapsed >= Duration.zero &&
          elapsed <= kDoubleTapTimeout &&
          distance <= kDoubleTapSlop) {
        _activePointer = event.pointer;
        _downPosition = event.position;
        _dragStarted = false;
        _pendingDoubleClickPointer = event.pointer;
        return;
      }
    }
    _activePointer = event.pointer;
    _downPosition = event.position;
    _dragStarted = false;
    _lastPrimaryDownTime = event.timeStamp;
    _lastPrimaryDownPosition = event.position;
  }

  void _handlePointerMove(
    PointerMoveEvent event,
    Future<void> Function(WindowsWindowCommand) commandRunner,
  ) {
    if (event.pointer != _activePointer || _dragStarted) return;
    final slop = event.kind == PointerDeviceKind.touch
        ? kTouchSlop
        : _mouseDragSlop;
    if ((event.position - _downPosition).distance < slop) return;
    _dragStarted = true;
    _pendingDoubleClickPointer = null;
    _lastPrimaryDownTime = null;
    _lastPrimaryDownPosition = null;
    unawaited(_runWindowCommand(commandRunner, WindowsWindowCommand.drag));
  }

  void _handlePointerEnd(
    int pointer,
    Future<void> Function(WindowsWindowCommand) commandRunner, {
    bool cancelled = false,
  }) {
    if (pointer != _activePointer) return;
    final isDoubleClickRelease =
        !cancelled && pointer == _pendingDoubleClickPointer;
    _activePointer = null;
    _pendingDoubleClickPointer = null;
    _dragStarted = false;
    if (cancelled) {
      _lastPrimaryDownTime = null;
      _lastPrimaryDownPosition = null;
    }
    if (isDoubleClickRelease) {
      _lastPrimaryDownTime = null;
      _lastPrimaryDownPosition = null;
      unawaited(
        _runWindowCommand(commandRunner, WindowsWindowCommand.toggleMaximized),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final overrideCommand = widget.runCommand;
    if (overrideCommand != null) {
      return _buildListener(overrideCommand);
    }
    return Consumer(
      builder: (context, ref, _) =>
          _buildListener(ref.watch(windowsWindowControlsProvider).runCommand),
    );
  }

  Widget _buildListener(
    Future<void> Function(WindowsWindowCommand) commandRunner,
  ) {
    final listener = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) => _handlePointerDown(event, commandRunner),
      onPointerMove: (event) => _handlePointerMove(event, commandRunner),
      onPointerUp: (event) => _handlePointerEnd(event.pointer, commandRunner),
      onPointerCancel: (event) =>
          _handlePointerEnd(event.pointer, commandRunner, cancelled: true),
      child: widget.child,
    );
    if (!widget.allowSystemMenu) return listener;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (_) => unawaited(
        _runWindowCommand(commandRunner, WindowsWindowCommand.systemMenu),
      ),
      child: listener,
    );
  }
}

class WindowsWindowTitleBar extends ConsumerStatefulWidget {
  const WindowsWindowTitleBar({super.key, this.language});

  static const double height = 32.0;

  final AppLanguageProvider? language;

  @override
  ConsumerState<WindowsWindowTitleBar> createState() =>
      _WindowsWindowTitleBarState();
}

class _WindowsWindowTitleBarState extends ConsumerState<WindowsWindowTitleBar> {
  static final Set<_WindowsWindowTitleBarState> _activeInstances = {};
  Future<void> Function(bool visible)? _setCaptionVisible;
  bool _routeCurrent = false;
  bool _captionSyncScheduled = false;

  void _scheduleCaptionSync() {
    if (_captionSyncScheduled) return;
    _captionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captionSyncScheduled = false;
      _applyCaptionRegistration();
    });
  }

  void _applyCaptionRegistration() {
    if (!mounted) return;
    final setCaptionVisible = _setCaptionVisible;
    if (setCaptionVisible == null) return;
    final wasEmpty = _activeInstances.isEmpty;
    if (_routeCurrent) {
      _activeInstances.add(this);
      if (wasEmpty) {
        unawaited(_syncCaptionVisible(setCaptionVisible, true));
      }
    } else if (_activeInstances.remove(this) && _activeInstances.isEmpty) {
      unawaited(_syncCaptionVisible(setCaptionVisible, false));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeCurrent = ModalRoute.isCurrentOf(context) != false;
    _setCaptionVisible = ref
        .read(windowsWindowControlsProvider)
        .setCaptionVisible;
    _scheduleCaptionSync();
  }

  @override
  void dispose() {
    final setCaptionVisible = _setCaptionVisible;
    if (_activeInstances.remove(this) &&
        _activeInstances.isEmpty &&
        setCaptionVisible != null) {
      unawaited(_syncCaptionVisible(setCaptionVisible, false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = widget.language;
    final controls = ref.watch(windowsWindowControlsProvider);
    ref.listen(windowsWindowControlsProvider, (_, next) {
      _setCaptionVisible = next.setCaptionVisible;
      _scheduleCaptionSync();
    });
    if (lang != null) {
      ref.watch(appLanguageStateProvider);
      return _buildBar(
        context,
        translate: lang.tr,
        runCommand: controls.runCommand,
        maximized: controls.maximized,
        maximizeButtonState: controls.maximizeButtonState,
      );
    }
    final languageCode = Localizations.maybeLocaleOf(context)?.languageCode;
    final strings = switch (languageCode) {
      'zh' => appLanguageZh,
      'ja' => appLanguageJa,
      _ => appLanguageEn,
    };
    return _buildBar(
      context,
      translate: (key) => strings[key] ?? appLanguageEn[key] ?? key,
      runCommand: controls.runCommand,
      maximized: controls.maximized,
      maximizeButtonState: controls.maximizeButtonState,
    );
  }

  Widget _buildBar(
    BuildContext context, {
    required String Function(String key) translate,
    required Future<void> Function(WindowsWindowCommand) runCommand,
    required ValueListenable<bool> maximized,
    required ValueListenable<String> maximizeButtonState,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final hoverDuration = reduceMotion
        ? Duration.zero
        : AppInteractionEffects.of(
            context,
          ).buttonDuration(AppButtonFeedbackKind.icon, pressed: false);
    Widget button(
      WindowsWindowCommand command,
      String label, {
      bool restore = false,
      String? nativeState,
    }) {
      final isClose = command == WindowsWindowCommand.close;
      const closeHoverColor = Color(0xFFC42B1C);
      const closePressColor = Color(0xFFB3261E);
      final captionHoverColor = colors.onSurface.withValues(
        alpha: isDark ? 0.10 : 0.07,
      );
      final captionPressColor = colors.onSurface.withValues(
        alpha: isDark ? 0.16 : 0.12,
      );
      const captionSize = WidgetStatePropertyAll(
        Size(46, WindowsWindowTitleBar.height),
      );
      final nativePressed = nativeState == 'pressed';
      final nativeHovered = nativeState == 'hovered';
      return IconButton(
        onPressed: () => unawaited(_runWindowCommand(runCommand, command)),
        tooltip: translate(label),
        key: ValueKey(command),
        icon: Builder(
          builder: (context) => CustomPaint(
            size: const Size.square(16),
            painter: _CaptionPainter(
              command,
              restore,
              IconTheme.of(context).color ?? colors.onSurface,
              MediaQuery.devicePixelRatioOf(context),
            ),
          ),
        ),
        style:
            appCompactIconButtonStyle(
              iconSize: 16,
              shape: const RoundedRectangleBorder(),
              allowThemeHighlight: false,
            ).copyWith(
              fixedSize: captionSize,
              minimumSize: captionSize,
              maximumSize: captionSize,
              animationDuration: hoverDuration,
              backgroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return Colors.transparent;
                }
                if (nativePressed || states.contains(WidgetState.pressed)) {
                  return isClose ? closePressColor : captionPressColor;
                }
                if (nativeHovered || states.contains(WidgetState.hovered)) {
                  return isClose ? closeHoverColor : captionHoverColor;
                }
                return Colors.transparent;
              }),
              foregroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return colors.onSurface.withValues(alpha: 0.38);
                }
                if (isClose &&
                    (nativeHovered ||
                        nativePressed ||
                        states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.pressed))) {
                  return Colors.white;
                }
                return colors.onSurface;
              }),
              side: WidgetStateProperty.resolveWith((states) {
                if (!states.contains(WidgetState.focused) ||
                    states.contains(WidgetState.disabled)) {
                  return BorderSide.none;
                }
                final onRedCloseSurface =
                    isClose &&
                    (nativeHovered ||
                        nativePressed ||
                        states.contains(WidgetState.hovered) ||
                        states.contains(WidgetState.pressed));
                return BorderSide(
                  color: onRedCloseSurface ? Colors.white : colors.primary,
                  width: 2,
                );
              }),
            ),
      );
    }

    final titleBarColor = landscapeNavigationBackground(colors);
    final tokens = AppDesignTokens.of(context);
    final showDivider = tokens.highContrast || tokens.pureBlack;
    return SizedBox(
      height: WindowsWindowTitleBar.height,
      child: Material(
        color: titleBarColor,
        child: DecoratedBox(
          decoration: showDivider
              ? BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: appOverlayBorderColor(colors, tokens),
                    ),
                  ),
                )
              : const BoxDecoration(),
          child: Row(
            children: [
              Expanded(
                child: WindowsWindowDragArea(
                  runCommand: runCommand,
                  allowSystemMenu: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    child: Row(
                      children: [
                        // The asset's transparent margins halve its visible size.
                        const AppBrandIcon(size: WindowsWindowTitleBar.height),
                        const SizedBox(width: AppSpacing.tight),
                        Flexible(
                          child: MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.25,
                            child: Text(
                              translate('app_title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurface,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  button(WindowsWindowCommand.minimize, 'window_minimize'),
                  ValueListenableBuilder<bool>(
                    valueListenable: maximized,
                    builder: (context, isMaximized, _) =>
                        ValueListenableBuilder<String>(
                          valueListenable: maximizeButtonState,
                          builder: (context, nativeState, _) => button(
                            WindowsWindowCommand.toggleMaximized,
                            isMaximized ? 'window_restore' : 'window_maximize',
                            restore: isMaximized,
                            nativeState: nativeState,
                          ),
                        ),
                  ),
                  button(WindowsWindowCommand.close, 'close'),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CaptionPainter extends CustomPainter {
  const _CaptionPainter(this.command, this.restore, this.color, this.dpr);

  final WindowsWindowCommand command;
  final bool restore;
  final Color color;
  final double dpr;

  @override
  void paint(Canvas canvas, Size size) {
    // Stroke on physical pixel centers, including fractional Windows scaling.
    final extent = (10 * dpr).roundToDouble() - 1;
    final stroke = math.max(1.0, dpr.roundToDouble());
    final x = ((size.width * dpr - extent) / 2).roundToDouble() + 0.5;
    final y = ((size.height * dpr - extent) / 2).roundToDouble() + 0.5;
    final bounds = Rect.fromLTWH(x, y, extent, extent);
    final paint = Paint()
      ..color = color
      ..strokeWidth = stroke
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.square;
    canvas.save();
    canvas.scale(1 / dpr);
    switch (command) {
      case WindowsWindowCommand.minimize:
        final center = bounds.center.dy.floorToDouble() + 0.5;
        canvas.drawLine(Offset(x, center), Offset(bounds.right, center), paint);
      case WindowsWindowCommand.close:
        canvas.drawLine(bounds.topLeft, bounds.bottomRight, paint);
        canvas.drawLine(bounds.bottomLeft, bounds.topRight, paint);
      case WindowsWindowCommand.toggleMaximized:
        if (restore) {
          final gap = (2 * dpr).roundToDouble();
          canvas.drawRect(
            Rect.fromLTRB(x, y + gap, bounds.right - gap, bounds.bottom),
            paint,
          );
          canvas.drawPath(
            Path()
              ..moveTo(x + gap, y + gap)
              ..lineTo(x + gap, y)
              ..lineTo(bounds.right, y)
              ..lineTo(bounds.right, bounds.bottom - gap)
              ..lineTo(bounds.right - gap, bounds.bottom - gap),
            paint,
          );
        } else {
          canvas.drawRect(bounds, paint);
        }
      default:
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CaptionPainter oldDelegate) =>
      oldDelegate.command != command ||
      oldDelegate.restore != restore ||
      oldDelegate.color != color ||
      oldDelegate.dpr != dpr;
}

/// Hosts [WindowsWindowTitleBar] above a [Navigator] subtree while giving its
/// caption tooltips a full-window [Overlay] ancestor that stays separate from
/// the navigator's own root overlay.
class WindowsTitleBarShell extends StatelessWidget {
  const WindowsTitleBarShell({
    super.key,
    required this.child,
    this.language,
    this.hideTitleBar = false,
  });

  final Widget child;
  final AppLanguageProvider? language;
  final bool hideTitleBar;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Column(
          children: [
            if (!hideTitleBar)
              const SizedBox(height: WindowsWindowTitleBar.height),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(size: constraints.biggest),
                  child: child,
                ),
              ),
            ),
          ],
        ),
        if (!hideTitleBar)
          Positioned.fill(
            child: Overlay.wrap(
              child: Align(
                alignment: Alignment.topCenter,
                child: WindowsWindowTitleBar(language: language),
              ),
            ),
          ),
      ],
    );
  }
}
