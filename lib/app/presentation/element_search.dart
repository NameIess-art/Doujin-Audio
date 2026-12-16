import 'package:flutter/material.dart';

import '../../core/widgets/app_search_page.dart';
import '../../core/widgets/app_transitions.dart';
import '../../features/asmr/presentation/asmr_tab.dart';
import '../../features/library/presentation/library_search_page.dart';
import '../../features/player/presentation/playlist/session_detail_exit.dart';
import 'work_detail_navigation.dart';

Future<void> openElementSearch(
  BuildContext context,
  String value, {
  required bool online,
}) async {
  final searchPage = online
      ? AsmrSearchPage(initialQuery: value)
      : LibrarySearchPage(initialQuery: value);
  final origin = readAppRoute(context);
  final navigator = Navigator.of(context, rootNavigator: true);
  final navigation = WorkDetailNavigationScope.maybeOf(context);
  final keepDetailPane =
      !(origin is SessionDetailExit && origin.requiresPortraitRestore) &&
      WorkDetailNavigationScope.isLandscapeOf(context);
  // Rotating back can dispose this inline element while its route stays alive.
  if (origin is SessionDetailExit) await origin.prepareForExit();
  if (!navigator.mounted ||
      (origin is SessionDetailExit && !origin.isCurrent)) {
    return;
  }
  PageRoute<void> buildSearchRoute(BuildContext routeContext) =>
      buildAppSearchPageRoute(context: routeContext, child: searchPage);

  if (navigation != null) {
    await navigation.openFromMain(
      buildSearchRoute,
      keepDetailPane: keepDetailPane,
      origin: origin,
    );
    return;
  }
  await navigator.pushAndRemoveUntil<void>(
    buildSearchRoute(navigator.context),
    (route) => route.isFirst,
  );
}
