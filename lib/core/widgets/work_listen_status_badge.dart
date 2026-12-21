import 'package:flutter/material.dart';

import '../media/audio_detail.dart';
import '../ui/app_design_tokens.dart';
import '../ui/color_contrast.dart';
import 'duration_overlay.dart';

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
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final accent = switch (status) {
      WorkListenStatus.marked => tokens.warning,
      WorkListenStatus.listening => cs.primary,
      WorkListenStatus.listened => tokens.success,
      WorkListenStatus.replay => cs.tertiary,
      WorkListenStatus.postponed => cs.onSurfaceVariant,
    };
    return CoverOverlayLabel(
      label: label,
      dotColor: appReadableAccentColor(accent, Colors.black),
    );
  }
}
