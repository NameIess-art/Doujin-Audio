import 'package:flutter/material.dart';

import '../media/audio_detail.dart';
import '../ui/app_design_tokens.dart';
import 'duration_overlay.dart';
import 'library_like_cards.dart'
    show WorkCardThemeScope, resolveWorkListenStatusDotColor;

String workListenStatusTranslationKey(WorkListenStatus status) =>
    switch (status) {
      WorkListenStatus.marked => 'work_status_marked',
      WorkListenStatus.listening => 'work_status_listening',
      WorkListenStatus.listened => 'work_status_listened',
      WorkListenStatus.replay => 'work_status_replay',
      WorkListenStatus.postponed => 'work_status_postponed',
    };

IconData workListenStatusIcon(WorkListenStatus status) => switch (status) {
  WorkListenStatus.marked => Icons.bookmark_rounded,
  WorkListenStatus.listening => Icons.headphones_rounded,
  WorkListenStatus.listened => Icons.check_circle_rounded,
  WorkListenStatus.replay => Icons.replay_rounded,
  WorkListenStatus.postponed => Icons.pause_circle_filled_rounded,
};

class WorkListenStatusBadge extends StatelessWidget {
  const WorkListenStatusBadge({
    super.key,
    required this.status,
    required this.label,
  });

  final WorkListenStatus status;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scope = WorkCardThemeScope.maybeOf(context);
    final dotColor = scope?.listenStatusDotColor(status);
    if (dotColor != null) {
      return CoverOverlayLabel(label: label, dotColor: dotColor);
    }
    return CoverOverlayLabel(
      label: label,
      dotColor: resolveWorkListenStatusDotColor(
        status,
        colorScheme: Theme.of(context).colorScheme,
        tokens: AppDesignTokens.of(context),
      ),
    );
  }
}
