import 'package:flutter/material.dart';

import '../../core/logging/app_log_service.dart';
import '../../core/platform/platform_channels.dart';
import '../../core/platform/windows_desktop_service.dart';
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
    () => WindowsDesktopService.instance.setFloatingPlayer(true),
  );
  if (!opened && context.mounted) {
    showAppSnackBar(context, i18n.tr('operation_failed'));
  }
}

class WindowsFloatingPlayerHost extends StatelessWidget {
  const WindowsFloatingPlayerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final desktop = WindowsDesktopService.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: desktop.floatingPlayer,
      child: child,
      builder: (context, floating, mainWindow) => Stack(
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
                  minWidth: floating ? 960 : null,
                  maxWidth: floating ? 960 : null,
                  minHeight: floating ? 600 : null,
                  maxHeight: floating ? 600 : null,
                  child: mainWindow,
                ),
              ),
            ),
          ),
          if (floating)
            FloatingPlaybackPanel(
              dragArea: (child) =>
                  WindowsWindowDragArea(allowMaximize: false, child: child),
              restore: () => _runFloatingWindowAction(
                () => desktop.setFloatingPlayer(false),
              ),
              close: () => _runFloatingWindowAction(
                () => desktop.runWindowCommand(WindowsWindowCommand.close),
              ),
              dragging: desktop.floatingPlayerDragging,
              resize: (height) => _runFloatingWindowAction(
                () => desktop.setFloatingPlayerHeight(height),
              ),
            ),
        ],
      ),
    );
  }
}
