import 'package:flutter/material.dart';

import '../../core/logging/app_log_service.dart';
import '../../core/platform/platform_channels.dart';
import '../state/app_runtime_providers.dart';
import '../../core/widgets/app_feedback.dart';
import '../../features/player/presentation/floating_playback_panel.dart';
import '../localization/app_language_provider.dart';
import 'windows_window_title_bar.dart';

Future<bool> _runFloatingWindowAction(Future<void> Function() action) async {
  try {
    await action();
    return true;
  } catch (error, stackTrace) {
    AppLogService.warning(
      'windows_floating_player_command_failed',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  }
}

Future<void> openWindowsFloatingPlayer(
  BuildContext context,
  AppLanguageProvider i18n,
) async {
  final opened = await _runFloatingWindowAction(
    () => windowsFloatingPlayerControls.setFloatingPlayer(true),
  );
  if (!opened && context.mounted) {
    showAppSnackBar(context, i18n.tr('operation_failed'));
  }
}

class WindowsFloatingPlayerHost extends StatefulWidget {
  const WindowsFloatingPlayerHost({super.key, required this.child});

  final Widget child;

  @override
  State<WindowsFloatingPlayerHost> createState() =>
      _WindowsFloatingPlayerHostState();
}

class _WindowsFloatingPlayerHostState extends State<WindowsFloatingPlayerHost> {
  Size? _desktopSize;
  MediaQueryData? _desktopMediaQuery;

  @override
  Widget build(BuildContext context) {
    final desktop = windowsFloatingPlayerControls;
    return ValueListenableBuilder<bool>(
      valueListenable: desktop.floatingPlayer,
      child: widget.child,
      builder: (context, floating, mainWindow) => LayoutBuilder(
        builder: (context, constraints) {
          final incoming = constraints.biggest;
          final isDesktopSized =
              incoming.width >= 600 && incoming.height >= 400;
          // Read the inherited data without subscribing to unrelated inset and
          // accessibility changes. LayoutBuilder already rebuilds for size changes.
          final mediaQuery =
              context.getInheritedWidgetOfExactType<MediaQuery>()?.data ??
              const MediaQueryData();
          if (!floating && isDesktopSized) {
            _desktopSize = incoming;
            _desktopMediaQuery = mediaQuery.copyWith(size: incoming);
          }
          // Hold the last full desktop size and MediaQuery if Win32 delivers
          // the restored WM_SIZE one frame after floatingPlayer flips back.
          final freezeDesktop = floating || !isDesktopSized;
          final size = freezeDesktop ? _desktopSize : null;
          final effectiveMediaQuery =
              (freezeDesktop ? _desktopMediaQuery : null) ?? mediaQuery;
          return Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: floating,
                child: TickerMode(
                  enabled: !floating,
                  child: ExcludeFocus(
                    excluding: floating,
                    // The native window shrinks around the same Flutter view.
                    // Keep the hidden navigator and its routes laid out at desktop size.
                    child: OverflowBox(
                      alignment: Alignment.topLeft,
                      minWidth: size?.width,
                      maxWidth: size?.width,
                      minHeight: size?.height,
                      maxHeight: size?.height,
                      child: MediaQuery(
                        data: effectiveMediaQuery,
                        child: mainWindow!,
                      ),
                    ),
                  ),
                ),
              ),
              if (floating)
                Focus(
                  autofocus: true,
                  skipTraversal: true,
                  child: FloatingPlaybackPanel(
                    dragArea: (child) => WindowsWindowDragArea(
                      allowMaximize: false,
                      child: child,
                    ),
                    restore: () => _runFloatingWindowAction(
                      () => desktop.setFloatingPlayer(false),
                    ),
                    close: () => _runFloatingWindowAction(
                      () =>
                          desktop.runWindowCommand(WindowsWindowCommand.close),
                    ),
                    dragging: desktop.floatingPlayerDragging,
                    resize: (height) => _runFloatingWindowAction(
                      () => desktop.setFloatingPlayerHeight(height),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
