import 'package:flutter/material.dart';

import '../../../app/presentation/work_detail_navigation.dart';
import '../../../core/media/audio_detail.dart';
import '../../../core/widgets/app_transitions.dart';
import 'work_detail_page.dart';

export 'audio_detail_editor.dart';

Future<void> showAudioDetailSheet(
  BuildContext context,
  AudioDetailTarget target, {
  bool returnToMain = false,
  AudioDetail? initialDetail,
  String? initialCoverPath,
}) => WorkDetailNavigation.openFrom(
  context,
  ('local', target),
  (routeContext) => buildAppPageRoute<void>(
    context: routeContext,
    settings: const RouteSettings(name: workDetailRouteName),
    separateHeader: true,
    child: WorkDetailPage.forLocal(
      target: target,
      initialDetail: initialDetail,
      initialCoverPath: initialCoverPath,
    ),
  ),
  returnToMain: returnToMain,
);
