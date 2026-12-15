import 'dart:async';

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
  static const double _mouseDragSlop = 1.0;

  int? _activePointer;
  Offset _downPosition = Offset.zero;
  bool _dragStarted = false;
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
        _lastPrimaryDownTime = null;
        _lastPrimaryDownPosition = null;
        _activePointer = null;
        _dragStarted = false;
        unawaited(
          _runWindowCommand(commandRunner, WindowsWindowCommand.toggleMaximized),
        );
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
    _lastPrimaryDownTime = null;
    _lastPrimaryDownPosition = null;
    unawaited(_runWindowCommand(commandRunner, WindowsWindowCommand.drag));
  }

  void _handlePointerEnd(int pointer) {
    if (pointer != _activePointer) return;
    _activePointer = null;
    _dragStarted = false;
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
      onPointerUp: (event) => _handlePointerEnd(event.pointer),
      onPointerCancel: (event) => _handlePointerEnd(event.pointer),
      child: widget.child,
    );
    if (!widget.allowSystemMenu) return listener;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (_) =>
          unawaited(_runWindowCommand(commandRunner, WindowsWindowCommand.systemMenu)),
      child: listener,
    );
  }
}

class WindowsWindowTitleBar extends StatefulWidget {
  const WindowsWindowTitleBar({super.key, this.language});

  static const double height = 32.0;

  final AppLanguageProvider? language;

  @override
  State<WindowsWindowTitleBar> createState() => _WindowsWindowTitleBarState();
}

class _WindowsWindowTitleBarState extends State<WindowsWindowTitleBar> {
  static int _mountedCount = 0;
  Future<void> Function(bool visible)? _setCaptionVisible;
  bool _registered = false;

  void _syncCaptionRegistration(
    BuildContext context,
    Future<void> Function(bool visible) setCaptionVisible,
  ) {
    _setCaptionVisible = setCaptionVisible;
    final active = ModalRoute.isCurrentOf(context) != false;
    if (active == _registered) return;
    _registered = active;
    if (active) {
      _mountedCount++;
      if (_mountedCount == 1) {
        unawaited(_syncCaptionVisible(setCaptionVisible, true));
      }
    } else {
      _mountedCount = _mountedCount > 0 ? _mountedCount - 1 : 0;
      if (_mountedCount == 0) {
        unawaited(_syncCaptionVisible(setCaptionVisible, false));
      }
    }
  }

  @override
  void dispose() {
    if (_registered) {
      _registered = false;
      _mountedCount = _mountedCount > 0 ? _mountedCount - 1 : 0;
      if (_mountedCount == 0 && _setCaptionVisible != null) {
        unawaited(_syncCaptionVisible(_setCaptionVisible!, false));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = widget.language;
    return Consumer(
      builder: (context, ref, _) {
        final controls = ref.watch(windowsWindowControlsProvider);
        _syncCaptionRegistration(context, controls.setCaptionVisible);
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
      },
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
      String label,
      IconData icon, {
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
      final nativePressed = nativeState == 'pressed';
      final nativeHovered = nativeState == 'hovered';
      return IconButton(
        onPressed: () => unawaited(_runWindowCommand(runCommand, command)),
        icon: Icon(icon, size: 16, semanticLabel: translate(label)),
        style: appIconButtonStyle(
          IconButton.styleFrom(
            padding: EdgeInsets.zero,
            fixedSize: const Size(46, WindowsWindowTitleBar.height),
            minimumSize: const Size(46, WindowsWindowTitleBar.height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.standard,
            shape: const RoundedRectangleBorder(),
          ).copyWith(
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
                  (states.contains(WidgetState.hovered) ||
                      states.contains(WidgetState.pressed))) {
                return Colors.white;
              }
              return colors.onSurface;
            }),
          ),
          null,
          false,
        ),
      );
    }

    final titleBarColor = landscapeNavigationBackground(colors);
    final showPureBlackDivider = isDark && titleBarColor == colors.surface;
    return SizedBox(
      height: WindowsWindowTitleBar.height,
      child: Material(
        color: titleBarColor,
        child: DecoratedBox(
          decoration: showPureBlackDivider
              ? BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: colors.outlineVariant.withValues(alpha: 0.22),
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
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        // The asset's transparent margins halve its visible size.
                        const AppBrandIcon(size: WindowsWindowTitleBar.height),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            translate('app_title'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              ExcludeFocus(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    button(
                      WindowsWindowCommand.minimize,
                      'window_minimize',
                      Icons.remove,
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: maximized,
                      builder: (context, isMaximized, _) =>
                          ValueListenableBuilder<String>(
                            valueListenable: maximizeButtonState,
                            builder: (context, nativeState, _) => button(
                              WindowsWindowCommand.toggleMaximized,
                              isMaximized
                                  ? 'window_restore'
                                  : 'window_maximize',
                              isMaximized
                                  ? Icons.filter_none
                                  : Icons.crop_square,
                              nativeState: nativeState,
                            ),
                          ),
                    ),
                    button(WindowsWindowCommand.close, 'close', Icons.close),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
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
