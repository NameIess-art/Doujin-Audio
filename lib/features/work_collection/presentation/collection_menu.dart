import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/presentation/item_actions.dart';
import 'collection_actions.dart';

ItemCommand collectionCommand(
  BuildContext context,
  WidgetRef ref,
  AppLanguageProvider language,
  CollectionWork work,
) {
  final action = isWorkCollected(ref, work)
      ? ItemAction.collected
      : ItemAction.collect;
  return ItemCommand(
    action,
    language.tr(action.label),
    () => chooseWorkGroups(context, ref, [work]),
  );
}
