import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/work_detail_navigation.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import 'dlsite_metadata_review_page.dart';
import 'library_providers.dart';

Future<DlsiteMetadataReviewResult?> showAudioDetailEditor(
  BuildContext context,
  WidgetRef ref,
  AudioDetailTarget target, {
  bool openInRightPane = false,
}) async {
  final navigator = Navigator.of(context);
  final origin = readAppRoute(context);
  try {
    final result = await ref
        .read(libraryFacadeProvider)
        .loadAudioDetail(target);
    if (!context.mounted || !navigator.mounted || origin?.isCurrent == false) {
      return null;
    }
    PageRoute<DlsiteMetadataReviewResult> buildRoute(
      BuildContext routeContext,
    ) => buildAppPageRoute<DlsiteMetadataReviewResult>(
      context: routeContext,
      child: DlsiteMetadataReviewPage.edit(detail: result.detail),
    );
    if (openInRightPane && WorkDetailNavigationScope.isLandscapeOf(context)) {
      final navigation = WorkDetailNavigationScope.maybeOf(context);
      if (navigation != null && navigation.canOpenInPane(context)) {
        return await navigation.open((
          'local-editor',
          result.detail.target,
        ), buildRoute);
      }
    }
    final route = buildRoute(context);
    // The caller refreshes the work and its directory when it gets the result.
    await navigator.push(route);
    return await route.completed;
  } catch (error, stackTrace) {
    AppLogService.warning(
      'audio_detail_editor_load_failed',
      error: error,
      stackTrace: stackTrace,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('audio_detail_load_failed'),
        tone: AppFeedbackTone.warning,
      );
    }
    return null;
  }
}
