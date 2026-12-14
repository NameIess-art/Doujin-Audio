import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/state/app_runtime_providers.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/destination_picker.dart';
import '../../../core/widgets/app_edit_panel.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_transitions.dart';
import '../application/collection_controller.dart';
import '../domain/collection_work.dart';
import 'collection_providers.dart';
import 'collection_page.dart';

export '../domain/collection_work.dart';

const workCollectionRouteName = '/work-collections';

Future<void> openWorkCollections(BuildContext context) =>
    Navigator.of(context).push(
      buildAppPageRoute<void>(
        context: context,
        settings: const RouteSettings(name: workCollectionRouteName),
        child: const CollectionPage(),
      ),
    );

bool canCollectWorks(WidgetRef ref, {required bool watch}) {
  final available = collectionControllerProvider.select(
    (controller) => controller != null && controller.error == null,
  );
  return watch ? ref.watch(available) : ref.read(available);
}

bool isWorkCollected(WidgetRef ref, CollectionWork work, {bool watch = true}) =>
    !watch
    ? ref.read(collectionControllerProvider)?.contains(work) ?? false
    : ref.watch(
        collectionControllerProvider.select((c) => c?.contains(work) ?? false),
      );

Future<T?> runCollectionEdit<T>(
  BuildContext context,
  WidgetRef ref,
  Future<T> Function() action,
) async {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  try {
    return await action();
  } catch (error, stack) {
    AppLogService.warning(
      'collection_edit_failed',
      error: error,
      stackTrace: stack,
    );
    if (context.mounted) {
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.warning,
      );
    }
    return null;
  }
}

Future<String?> editGroupName(
  BuildContext context,
  WidgetRef ref, {
  WorkGroup? group,
}) async {
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  final controller = ref.read(collectionControllerProvider)!;
  final name = await showAppTextInputPanel<String>(
    context: context,
    header: AppEditPanelHeader(
      icon: Icons.create_new_folder_rounded,
      title: i18n.tr(group == null ? 'collection_new' : 'rename'),
    ),
    initialValue: group?.name ?? '',
    cancelLabel: i18n.tr('cancel'),
    submitLabel: i18n.tr('confirm'),
    decoration: InputDecoration(hintText: i18n.tr('collection_name')),
    parse: (text) {
      if (controller.nameAvailable(text, except: group?.id)) return text.trim();
      showAppSnackBar(
        context,
        i18n.tr('collection_invalid'),
        tone: AppFeedbackTone.warning,
      );
      return null;
    },
  );
  if (!context.mounted || name == null) return null;
  return runCollectionEdit(
    context,
    ref,
    () => controller.saveGroup(name, id: group?.id),
  );
}

Future<bool> chooseWorkGroups(
  BuildContext context,
  WidgetRef ref,
  List<CollectionWork> works, {
  String? preselected,
}) async {
  if (works.isEmpty) return false;
  final controller = ref.read(collectionControllerProvider);
  if (controller == null) return false;
  final i18n = ref.read(appLanguageProviderInstanceProvider);
  await controller.settled;
  if (!context.mounted) return false;
  if (!controller.ready || controller.error != null) {
    controller.retry();
    showAppSnackBar(context, i18n.tr('operation_failed_retry'));
    return false;
  }
  final result = await showDestinationPicker<bool>(
    context,
    (_) => _GroupPicker(works: works, preselected: preselected),
  );
  if (result == true && context.mounted) {
    showAppSnackBar(
      context,
      i18n.tr('collection_saved'),
      icon: Icons.star_rounded,
    );
  }
  return result == true;
}

class _GroupPicker extends ConsumerStatefulWidget {
  const _GroupPicker({required this.works, this.preselected});
  final List<CollectionWork> works;
  final String? preselected;
  @override
  ConsumerState<_GroupPicker> createState() => _GroupPickerState();
}

class _GroupPickerState extends ConsumerState<_GroupPicker> {
  late final Map<String, bool> changes = {?widget.preselected: true};
  bool saving = false;
  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(appLanguageProviderInstanceProvider);
    final controller = ref.watch(collectionControllerProvider)!;
    final groups = controller.groups;
    final ids = widget.works.map(controller.identity).toSet();
    bool? initial(WorkGroup g) {
      final count = ids.where(g.workIds.contains).length;
      return count == 0
          ? false
          : count == ids.length
          ? true
          : null;
    }

    final pending = {
      for (final group in groups)
        if (changes.containsKey(group.id) &&
            changes[group.id] != initial(group))
          group.id: changes[group.id]!,
    };

    Future<void> submit() async {
      setState(() => saving = true);
      final success = await runCollectionEdit(context, ref, () async {
        await controller.setMembership(widget.works, pending);
        return true;
      });
      if (!context.mounted) return;
      if (success == true) {
        Navigator.pop(context, true);
      } else {
        setState(() => saving = false);
      }
    }

    return DestinationPicker(
      title: i18n.tr('collection_choose'),
      icon: Icons.folder_special_rounded,
      emptyLabel: groups.isEmpty ? i18n.tr('collection_empty') : null,
      createButton: TextButton.icon(
        icon: const Icon(Icons.create_new_folder_rounded),
        label: Text(i18n.tr('collection_new')),
        onPressed: saving
            ? null
            : () async {
                final id = await editGroupName(context, ref);
                if (mounted && id != null) {
                  setState(() => changes[id] = true);
                }
              },
      ),
      list: ListView.builder(
        shrinkWrap: true,
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final g = groups[index];
          final value = changes[g.id] ?? initial(g);
          return CheckboxListTile(
            key: ValueKey(g.id),
            tristate: true,
            value: value,
            title: Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              i18n.tr('collection_count', {'count': '${g.items.length}'}),
            ),
            onChanged: saving
                ? null
                : (_) => setState(() => changes[g.id] = value != true),
          );
        },
      ),
      actions: AppBottomSheetActions(
        cancelLabel: i18n.tr('cancel'),
        confirmLabel: i18n.tr('confirm'),
        onCancel: saving ? null : () => Navigator.pop(context),
        onConfirm: saving || pending.isEmpty ? null : submit,
      ),
    );
  }
}
