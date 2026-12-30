import '../../../app/presentation/work_page_translation_host.dart';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfx/pdfx.dart';

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../core/logging/app_log_service.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_bottom_sheet.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/file_tree_row.dart';
import '../../../core/widgets/mobile_overlay_inset.dart';
import '../../../core/widgets/page_header_inset.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/top_page_header.dart';
import '../application/work_text_service.dart';
import 'library_providers.dart';
import '../../../core/translation/translation_service_settings.dart';
import '../../../core/widgets/page_translation_scope.dart';
import '../../../core/widgets/windows_smooth_scroll_controller.dart';
import 'translated_markdown_body.dart';
import '../../../core/widgets/unified_popup_menu.dart';

class WorkTextViewerPage extends ConsumerStatefulWidget {
  const WorkTextViewerPage({
    super.key,
    required this.files,
    this.initialIndex = 0,
  });

  final List<WorkTextFile> files;
  final int initialIndex;

  @override
  ConsumerState<WorkTextViewerPage> createState() => _WorkTextViewerPageState();
}

class _WorkTextViewerPageState extends ConsumerState<WorkTextViewerPage> {
  late int _currentIndex;
  final ScrollController _scrollController = WindowsSmoothScrollController();
  ModalRoute<dynamic>? _route;

  bool _loading = true;
  PreparedWorkText? _document;
  bool _loadFailed = false;
  int _loadGeneration = 0;
  int _copyAllGeneration = 0;
  bool _loadPending = false;
  double _fontScale = 1.0;
  WorkTextEncoding? _encodingOverride;
  WorkTextReadRequest? _readRequest;
  late final _loadKey = 'work_text_load_${identityHashCode(this)}';
  late final _resultKey = 'work_text_result_${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(
      0,
      widget.files.isEmpty ? 0 : widget.files.length - 1,
    );
    _loadFile();
  }

  @override
  void didUpdateWidget(covariant WorkTextViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.files, widget.files)) return;
    final current = oldWidget.files.elementAtOrNull(_currentIndex);
    final nextIndex = current == null
        ? -1
        : widget.files.indexWhere(
            (file) =>
                file.path == current.path &&
                file.relativePath == current.relativePath,
          );
    if (nextIndex >= 0) {
      _currentIndex = nextIndex;
    } else {
      _currentIndex = widget.initialIndex.clamp(
        0,
        widget.files.isEmpty ? 0 : widget.files.length - 1,
      );
      _loadFile();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loadPending) _scheduleFileRead();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _readRequest?.cancel();
    UiInteractionCoordinator.instance.cancelCommit(_loadKey);
    UiInteractionCoordinator.instance.cancelCommit(_resultKey);
    _scrollController.dispose();
    super.dispose();
  }

  WorkTextFile? get _currentFile =>
      widget.files.isNotEmpty ? widget.files[_currentIndex] : null;

  void _loadFile() {
    _loadGeneration++;
    _readRequest?.cancel();
    _readRequest = null;
    UiInteractionCoordinator.instance.cancelCommit(_loadKey);
    UiInteractionCoordinator.instance.cancelCommit(_resultKey);
    final file = _currentFile;
    if (file == null) {
      setState(() {
        _loading = false;
        _document = null;
        _loadFailed = false;
      });
      _loadPending = false;
      return;
    }

    setState(() {
      _loading = true;
      _loadFailed = false;
      _document = null;
    });
    _loadPending = true;
    _scheduleFileRead();
  }

  void _scheduleFileRead() {
    final gen = _loadGeneration;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _loadKey,
      commit: () {
        if (!mounted ||
            gen != _loadGeneration ||
            !_loadPending ||
            _route?.isCurrent == false) {
          return;
        }
        _loadPending = false;
        final file = _currentFile!;
        if (file.isPdf) {
          setState(() {
            _readRequest = WorkTextReadRequest();
            _loading = false;
          });
        } else {
          unawaited(_readFile(file, gen));
        }
      },
    );
  }

  Future<void> _readFile(WorkTextFile file, int gen) async {
    final request = _readRequest = WorkTextReadRequest();
    try {
      final service = ref.read(workTextServiceProvider);
      final document = await service.readPreparedDocument(
        file,
        encodingOverride: _encodingOverride,
        request: request,
      );
      _publishFileResult(gen, () {
        setState(() {
          _loading = false;
          _document = document;
        });
      });
    } on WorkTextReadCancelled {
      // A replaced document has no result to publish.
    } catch (_) {
      _publishFileResult(gen, () {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      });
    } finally {
      if (identical(_readRequest, request)) _readRequest = null;
    }
  }

  void _publishFileResult(int gen, VoidCallback publish) {
    if (!mounted || gen != _loadGeneration) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _resultKey,
      commit: () {
        if (!mounted || gen != _loadGeneration) return;
        try {
          publish();
        } catch (_) {
          setState(() {
            _loading = false;
            _loadFailed = true;
          });
        }
      },
    );
  }

  void _onSwitchFile(int newIndex) {
    if (widget.files.length < 2) return;
    final wrappedIndex = newIndex % widget.files.length;
    if (wrappedIndex == _currentIndex) return;
    setState(() {
      _currentIndex = wrappedIndex;
      _encodingOverride = null;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _loadFile();
  }

  Future<void> _copyAllText() async {
    final document = _document;
    if (document == null || document.isEmpty) return;
    final copyGeneration = ++_copyAllGeneration;
    final isMarkdown = _currentFile?.isMarkdown == true;
    final parts = isMarkdown
        ? <String>[for (final node in document.markdownNodes) node.textContent]
        : document.textBlocks;
    final totalChars = parts.fold<int>(0, (sum, part) => sum + part.length);
    final content = totalChars >= 64 * 1024
        ? await Isolate.run(() => parts.join(isMarkdown ? '\n' : ''))
        : parts.join(isMarkdown ? '\n' : '');
    if (content.isEmpty ||
        !mounted ||
        copyGeneration != _copyAllGeneration ||
        !identical(_document, document)) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: content));
    unawaited(
      AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
    );
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('copied'),
      icon: Icons.content_copy_rounded,
    );
  }

  void _setEncodingOverride(WorkTextEncoding? encoding) {
    if (_encodingOverride == encoding) return;
    setState(() {
      _encodingOverride = encoding;
    });
    _loadFile();
  }

  Future<void> _showFileListSheet(BuildContext context) async {
    if (widget.files.length <= 2) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final selectedIndex = await AppBottomSheet.show<int>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: AppBottomSheet.bottomPadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: AppBottomSheet.headerPadding,
              child: AppBottomSheetHeader(
                title: i18n.tr('text_file_list'),
                icon: Icons.list_rounded,
              ),
            ),
            Flexible(
              child: ListView.builder(
                padding: AppBottomSheet.horizontalPadding,
                shrinkWrap: true,
                itemCount: widget.files.length,
                itemBuilder: (itemContext, index) {
                  final cs = Theme.of(itemContext).colorScheme;
                  final item = widget.files[index];
                  final selected = index == _currentIndex;
                  return Semantics(
                    selected: selected,
                    child: FileTreeRow(
                      key: ValueKey<String>('work_text_file_list_item_$index'),
                      title: item.displayName,
                      emphasized: selected,
                      titleColor: selected ? cs.primary : null,
                      backgroundColor: selected
                          ? cs.primaryContainer.withValues(alpha: 0.24)
                          : null,
                      leading: Icon(
                        item.isPdf
                            ? Icons.picture_as_pdf_rounded
                            : AppDesignTokens.textFileIcon,
                        color: AppDesignTokens.of(itemContext).textFileColor,
                        size: AppDesignTokens.fileEntryIconSize,
                      ),
                      trailing: selected
                          ? Icon(
                              Icons.check_circle_rounded,
                              size: 20,
                              color: cs.primary,
                            )
                          : null,
                      onTap: () => Navigator.of(sheetContext).pop(index),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && selectedIndex != null) {
      _onSwitchFile(selectedIndex);
    }
  }

  Future<void> _exportBilingualScript(BuildContext sheetContext) async {
    final document = _document;
    final file = _currentFile;
    if (document == null || document.isEmpty || file == null) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final translator = ref.read(textTranslationServiceProvider);
    final service = ref.read(workTextServiceProvider);
    final target = switch (i18n.language) {
      AppLanguage.zh => 'zh-CN',
      AppLanguage.en => 'en',
      AppLanguage.ja => 'ja',
    };
    try {
      final result = await service.exportBilingualDocument(
        document: document,
        sourceFileName: file.name,
        targetLanguage: target,
        translator: translator,
        dialogTitle: i18n.tr('script_export_bilingual'),
      );
      if (!mounted) return;
      switch (result.status) {
        case BilingualExportStatus.exported:
          showAppSnackBar(
            context,
            i18n.tr('script_bilingual_exported'),
            tone: AppFeedbackTone.success,
            icon: Icons.check_circle_outline_rounded,
          );
        case BilingualExportStatus.partial:
          showAppSnackBar(
            context,
            i18n.tr('script_bilingual_exported_partial', {
              'translated': '${result.translatedSegments}',
              'total': '${result.eligibleSegments}',
            }),
            tone: AppFeedbackTone.success,
            icon: Icons.check_circle_outline_rounded,
          );
        case BilingualExportStatus.noTranslations:
          showAppSnackBar(
            context,
            i18n.tr('script_bilingual_no_translations'),
            tone: AppFeedbackTone.warning,
            icon: Icons.translate_rounded,
          );
        case BilingualExportStatus.cancelled:
        case BilingualExportStatus.empty:
          break;
      }
    } catch (error, stackTrace) {
      AppLogService.warning(
        'export_bilingual_script_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      showAppSnackBar(
        context,
        i18n.tr('operation_failed_retry'),
        tone: AppFeedbackTone.warning,
      );
    }
  }

  Future<void> _showReadingOptionsSheet(BuildContext context) async {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final file = _currentFile;
    if (file == null || file.isPdf) return;
    await AppBottomSheet.show<void>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (innerContext, setSheetState) {
          final theme = Theme.of(innerContext);
          final cs = theme.colorScheme;
          final encodings = <WorkTextEncoding?>[
            null,
            WorkTextEncoding.utf8,
            WorkTextEncoding.shiftJis,
            WorkTextEncoding.gbk,
          ];
          final options = SingleChildScrollView(
            padding: AppBottomSheet.contentPadding.copyWith(top: 0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        i18n.tr('text_font_size'),
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    IconButton(
                      key: const ValueKey<String>('work_text_font_decrease'),
                      style: appCompactIconButtonStyle(
                        platform: theme.platform,
                      ),
                      tooltip: i18n.tr('text_font_decrease'),
                      onPressed: _fontScale <= 0.8
                          ? null
                          : () {
                              _adjustFontScale(-0.15);
                              setSheetState(() {});
                            },
                      icon: const Icon(Icons.text_decrease_rounded),
                    ),
                    SizedBox(
                      width: 48,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${(_fontScale * 100).round()}%',
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey<String>('work_text_font_increase'),
                      style: appCompactIconButtonStyle(
                        platform: theme.platform,
                      ),
                      tooltip: i18n.tr('text_font_increase'),
                      onPressed: _fontScale >= 1.8
                          ? null
                          : () {
                              _adjustFontScale(0.15);
                              setSheetState(() {});
                            },
                      icon: const Icon(Icons.text_increase_rounded),
                    ),
                    IconButton(
                      key: const ValueKey('work_text_font_reset'),
                      style: appCompactIconButtonStyle(
                        platform: theme.platform,
                      ),
                      tooltip: i18n.tr('reset_to_100_percent'),
                      onPressed: _fontScale == 1.0
                          ? null
                          : () {
                              _resetFontScale();
                              setSheetState(() {});
                            },
                      icon: const Icon(Icons.restart_alt_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  i18n.tr('text_encoding'),
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: theme.platform == TargetPlatform.android ? 0 : 8,
                  children: [
                    for (final encoding in encodings)
                      appNoPointerInkTheme(
                        context: context,
                        androidPressHighlight: true,
                        child: ChoiceChip(
                          materialTapTargetSize:
                              AppControlMetrics.compactTapTargetSize(
                                theme.platform,
                              ),
                          key: ValueKey<String>(
                            'work_text_encoding_${encoding?.name ?? 'auto'}',
                          ),
                          label: Text(
                            encoding?.label ?? i18n.tr('text_encoding_auto'),
                          ),
                          selected: _encodingOverride == encoding,
                          onSelected: (_) {
                            Navigator.of(sheetContext).pop();
                            _setEncodingOverride(encoding);
                          },
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
                const SizedBox(height: 4),
                Theme(
                  data: AppEntryInkWell.entryTheme(innerContext),
                  child: ListTileTheme.merge(
                    minTileHeight: AppControlMetrics.modalTileMinHeight(
                      theme.platform,
                    ),
                    minVerticalPadding:
                        AppControlMetrics.modalTileMinVerticalPadding,
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.borderCard,
                    ),
                    child: Column(
                      children: [
                        ListTile(
                          contentPadding: AppControlMetrics.modalTilePadding,
                          key: const ValueKey<String>(
                            'work_text_copy_all_action',
                          ),
                          leading: const Icon(Icons.content_copy_rounded),
                          iconColor: cs.primary,
                          title: Text(i18n.tr('copy_all')),
                          enabled: _document?.isEmpty == false,
                          onTap: _document?.isEmpty == false
                              ? () {
                                  Navigator.of(sheetContext).pop();
                                  unawaited(_copyAllText());
                                }
                              : null,
                        ),
                        ListTile(
                          contentPadding: AppControlMetrics.modalTilePadding,
                          key: const ValueKey<String>(
                            'work_text_export_bilingual_action',
                          ),
                          leading: const Icon(Icons.download_rounded),
                          iconColor: cs.primary,
                          title: Text(i18n.tr('script_export_bilingual')),
                          enabled: _document?.isEmpty == false,
                          onTap: _document?.isEmpty == false
                              ? () {
                                  Navigator.of(sheetContext).pop();
                                  unawaited(
                                    _exportBilingualScript(sheetContext),
                                  );
                                }
                              : null,
                        ),
                        if (widget.files.length > 2)
                          ListTile(
                            contentPadding: AppControlMetrics.modalTilePadding,
                            key: const ValueKey<String>(
                              'work_text_file_list_action',
                            ),
                            leading: const Icon(Icons.list_rounded),
                            iconColor: cs.primary,
                            title: Text(i18n.tr('text_file_list')),
                            trailing: Icon(
                              Icons.chevron_right_rounded,
                              size: AppControlMetrics.standardIconSize,
                              color: cs.onSurfaceVariant,
                            ),
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              unawaited(_showFileListSheet(context));
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: AppBottomSheet.headerPadding,
                child: AppBottomSheetHeader(
                  title: i18n.tr('more_actions'),
                  icon: Icons.tune_rounded,
                ),
              ),
              Flexible(child: options),
            ],
          );
        },
      ),
    );
  }

  void _adjustFontScale(double delta) {
    final file = _currentFile;
    if (file == null || file.isPdf) return;
    final next = (_fontScale + delta).clamp(0.8, 1.8);
    if (next == _fontScale) return;
    setState(() => _fontScale = next);
  }

  void _resetFontScale() {
    final file = _currentFile;
    if (file == null || file.isPdf || _fontScale == 1.0) return;
    setState(() => _fontScale = 1.0);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final file = _currentFile;
    final hasMultipleFiles = widget.files.length > 1;
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final canTranslate =
        !_loading &&
        !_loadFailed &&
        file != null &&
        !file.isPdf &&
        _document?.isEmpty == false;

    final mediaPadding = MediaQuery.paddingOf(context);
    final bottomPadding = math.max(
      mediaPadding.bottom,
      MobileOverlayInset.of(context),
    );
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);

    final translation = WorkPageTranslationButton(
      buttonKey: 'work_text_translation',
      enabled: canTranslate,
      grouped: isWindows,
    );
    final options = IconButton(
      key: const ValueKey<String>('work_text_options_button'),
      tooltip: i18n.tr('more_actions'),
      icon: const Icon(Icons.more_vert_rounded, size: 20),
      onPressed: () => _showReadingOptionsSheet(context),
    );

    final bottomRightSwitcher = hasMultipleFiles
        ? AppPageContentTransition(
            child: _buildBottomRightSwitcher(context, theme, cs, i18n),
          )
        : null;
    final isPdf = file?.isPdf == true;

    Widget page = Scaffold(
      backgroundColor: cs.surface,
      body: PageHeaderInset(
        topInset: contentTopInset,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tokens = AppDesignTokens.of(context);
            final availableHeaderWidth = math.max(
              0.0,
              constraints.maxWidth - mediaPadding.left - mediaPadding.right,
            );
            final alignedHorizontalPadding = math.max(
              AppPageHeaderMetrics.padding.left,
              (availableHeaderWidth - tokens.readableContentMaxWidth) / 2,
            );
            return Stack(
              children: [
                Positioned.fill(
                  child: AppPageContentTransition(
                    child: _buildContent(
                      context,
                      theme,
                      cs,
                      contentTopInset,
                      bottomPadding,
                      pdfBottomRightSwitcher: isPdf ? bottomRightSwitcher : null,
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: mediaPadding.left,
                  right: mediaPadding.right,
                  child: TopPageHeader(
                    key: const ValueKey<String>('work_text_header'),
                    padding: AppPageHeaderMetrics.padding.copyWith(
                      left: alignedHorizontalPadding,
                      right: alignedHorizontalPadding,
                    ),
                    titleSuffix: _loading
                        ? const SizedBox.square(
                            key: ValueKey('text_loading'),
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : null,
                    icon: AppDesignTokens.textFileIcon,
                    iconColor: tokens.textFileColor,
                    title:
                        file?.displayName ?? i18n.tr('script_text_viewer_title'),
                    trailing: file != null && !file.isPdf
                        ? isWindows
                              ? HeaderActionPill(
                                  forceStandardButtons: true,
                                  children: [translation, options],
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    translation,
                                    TopPageHeader.buttonGap,
                                    HeaderFloatingButton(child: options),
                                  ],
                                )
                        : widget.files.length > 2
                        ? HeaderFloatingButton(
                            child: IconButton(
                              key: const ValueKey<String>(
                                'work_text_file_list_button',
                              ),
                              tooltip: i18n.tr('text_file_list'),
                              icon: const Icon(Icons.list_rounded, size: 20),
                              onPressed: () => _showFileListSheet(context),
                            ),
                          )
                        : null,
                    leading: const AppHeaderBackButton(),
                  ),
                ),
                if (bottomRightSwitcher != null && !isPdf)
                  Positioned(
                    right: mediaPadding.right + 16,
                    bottom: bottomPadding + 20,
                    child: bottomRightSwitcher,
                  ),
              ],
            );
          },
        ),
      ),
    );
    page = CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        if (hasMultipleFiles) ...{
          const SingleActivator(
            LogicalKeyboardKey.arrowLeft,
            alt: true,
          ): () =>
              _onSwitchFile(_currentIndex - 1),
          const SingleActivator(
            LogicalKeyboardKey.arrowRight,
            alt: true,
          ): () =>
              _onSwitchFile(_currentIndex + 1),
        },
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            unawaited(Navigator.of(context).maybePop()),
        for (final key in [
          LogicalKeyboardKey.equal,
          LogicalKeyboardKey.add,
          LogicalKeyboardKey.numpadAdd,
        ])
          SingleActivator(key, control: true): () => _adjustFontScale(0.15),
        const SingleActivator(
          LogicalKeyboardKey.equal,
          control: true,
          shift: true,
        ): () =>
            _adjustFontScale(0.15),
        for (final key in [
          LogicalKeyboardKey.minus,
          LogicalKeyboardKey.numpadSubtract,
        ])
          SingleActivator(key, control: true): () => _adjustFontScale(-0.15),
        for (final key in [
          LogicalKeyboardKey.digit0,
          LogicalKeyboardKey.numpad0,
        ])
          SingleActivator(key, control: true): _resetFontScale,
      },
      child: Focus(autofocus: true, child: page),
    );
    final content = WorkPageTranslationHost(
      key: ValueKey(_loadGeneration),
      scene: TextTranslationScene.script,
      child: page,
    );
    return Builder(
      builder: (routeContext) {
        // Resuming a pending read must not rebuild an already loaded document.
        _route = ModalRoute.of(routeContext);
        if (_loadPending) _scheduleFileRead();
        return content;
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    double contentTopInset,
    double bottomPadding, {
    Widget? pdfBottomRightSwitcher,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final Widget content;
    if (_loading) {
      content = const SizedBox.shrink();
    } else if (_loadFailed) {
      content = AppOperationFeedback(
        key: const ValueKey('text_failed'),
        message: i18n.tr('text_file_load_failed'),
        actionLabel: i18n.tr('retry'),
        onAction: _loadFile,
      );
    } else {
      final file = _currentFile;
      if (file == null || (!file.isPdf && _document?.isEmpty != false)) {
        content = Padding(
          padding: EdgeInsets.only(top: contentTopInset, bottom: bottomPadding),
          child: AppEmptyState(
            key: file == null
                ? const ValueKey('text_empty_file')
                : const ValueKey('text_empty_doc'),
            icon: AppDesignTokens.textFileIcon,
            title: i18n.tr('empty_file'),
          ),
        );
      } else if (file.isPdf) {
        content = _WorkPdfContent(
          key: ValueKey(('text_pdf', _loadGeneration)),
          file: file,
          workTextService: ref.read(workTextServiceProvider),
          request: _readRequest!,
          errorMessage: i18n.tr('text_file_load_failed'),
          retryLabel: i18n.tr('retry'),
          onRetry: _loadFile,
          contentTopInset: contentTopInset,
          bottomPadding: bottomPadding,
          bottomRightSwitcher: pdfBottomRightSwitcher,
        );
      } else {
        content = KeyedSubtree(
          key: ValueKey('text_doc_${file.path}'),
          child: _buildDocumentContent(
            context,
            theme,
            cs,
            contentTopInset,
            bottomPadding,
          ),
        );
      }
    }

    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : kPlaceholderContentTransitionDuration,
      switchInCurve: kAppFadeCurve,
      switchOutCurve: kAppFadeCurve,
      child: content,
    );
  }

  Widget _buildDocumentContent(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    double contentTopInset,
    double bottomPadding,
  ) {
    final document = _document!;
    final markdown = _currentFile!.isMarkdown;
    final baseFontSize = theme.textTheme.bodyLarge?.fontSize ?? 16.0;
    final textStyle = theme.textTheme.bodyLarge?.copyWith(
      fontSize: baseFontSize * _fontScale,
      height: 1.65,
      letterSpacing: 0.2,
      fontFamilyFallback:
          theme.textTheme.bodyLarge?.fontFamilyFallback ??
          const ['Noto Sans CJK SC', 'Noto Sans CJK JP', 'sans-serif'],
    );
    final base = MarkdownStyleSheet.fromTheme(theme);
    TextStyle scaled(TextStyle? style) => (style ?? const TextStyle()).copyWith(
      fontSize: (style?.fontSize ?? baseFontSize) * _fontScale,
    );
    final tokens = AppDesignTokens.of(context);
    final markdownStyle = base.copyWith(
      p: textStyle,
      h1: theme.textTheme.headlineMedium?.copyWith(
        fontSize: (theme.textTheme.headlineMedium?.fontSize ?? 28) * _fontScale,
        fontWeight: FontWeight.w700,
        color: cs.onSurface,
      ),
      h2: theme.textTheme.headlineSmall?.copyWith(
        fontSize: (theme.textTheme.headlineSmall?.fontSize ?? 24) * _fontScale,
        fontWeight: FontWeight.w700,
        color: cs.onSurface,
      ),
      h3: theme.textTheme.titleLarge?.copyWith(
        fontSize: (theme.textTheme.titleLarge?.fontSize ?? 22) * _fontScale,
        fontWeight: FontWeight.w700,
        color: cs.onSurface,
      ),
      h4: scaled(base.h4),
      h5: scaled(base.h5),
      h6: scaled(base.h6),
      blockquote: scaled(base.blockquote).copyWith(color: cs.onSurfaceVariant),
      blockquoteDecoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        border: Border(left: BorderSide(width: 3, color: cs.primary)),
      ),
      blockquotePadding: const EdgeInsets.symmetric(
        horizontal: 16,
        vertical: 12,
      ),
      listBullet: scaled(base.listBullet),
      tableHead: scaled(base.tableHead),
      tableBody: scaled(base.tableBody),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: appOverlayBorderColor(cs, tokens)),
        ),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      code: theme.textTheme.bodyMedium?.copyWith(
        color: cs.onSurface,
        fontSize: (theme.textTheme.bodyMedium?.fontSize ?? 14) * _fontScale,
        fontFamily: 'monospace',
        backgroundColor: cs.surfaceContainerHighest,
      ),
      codeblockDecoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: AppRadius.borderSmall,
      ),
    );
    final mediaPadding = MediaQuery.paddingOf(context);
    final maxWidth = AppDesignTokens.of(context).readableContentMaxWidth;
    return SelectionArea(
      contextMenuBuilder: buildAppSelectableTextMenu,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final centeredPadding = (constraints.maxWidth - maxWidth) / 2;
          final leftPadding = math.max(
            mediaPadding.left + 20.0,
            centeredPadding,
          );
          final rightPadding = math.max(
            mediaPadding.right + 20.0,
            centeredPadding,
          );
          return CustomScrollView(
            controller: _scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  leftPadding,
                  contentTopInset,
                  rightPadding,
                  bottomPadding +
                      (widget.files.length > 1 ? 76 : AppSpacing.lg),
                ),
                sliver: SliverList.builder(
                  itemCount: markdown
                      ? document.markdownNodes.length
                      : document.textBlocks.length,
                  itemBuilder: (context, index) => Padding(
                    key: ValueKey('work_document_${_loadGeneration}_$index'),
                    padding: EdgeInsets.only(
                      bottom: markdown ? (markdownStyle.blockSpacing ?? 8) : 0,
                    ),
                    child: markdown
                        ? TranslatedMarkdownBody(
                            nodes: [document.markdownNodes[index]],
                            styleSheet: markdownStyle,
                          )
                        : _buildTextBlock(
                            document.textBlocks[index],
                            textStyle,
                            collapseBoundary:
                                index < document.textBlocks.length - 1,
                          ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTextBlock(
    String block,
    TextStyle? style, {
    required bool collapseBoundary,
  }) => WorkPageTranslationBuilder(
    texts: [block],
    builder: (context, translate, _) {
      final text = translate(block);
      final content = Text(text, style: style);
      return collapseBoundary && text.endsWith('\n')
          ? _TextBlockBoundary(textLength: text.length, child: content)
          : content;
    },
  );

  Widget _buildBottomRightSwitcher(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    AppLanguageProvider i18n,
  ) {
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicBarStyle;
    final switcherInset = HeaderFloatingSurface.innerInsetOf(context);
    final innerSize = AppPageHeaderMetrics.buttonSize - switcherInset * 2;
    final classicControlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(tokens.classicRadiusControl),
    );
    final buttonShape = isClassic ? classicControlShape : const CircleBorder();
    final labelShape = isClassic ? classicControlShape : const StadiumBorder();
    return HeaderFloatingSurface(
      followBarGlass: true,
      padding: EdgeInsets.symmetric(horizontal: switcherInset),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            style: appCompactIconButtonStyle(
              size: innerSize,
              shape: buttonShape,
            ),
            icon: const Icon(Icons.chevron_left_rounded),
            tooltip: i18n.tr('prev_text_file'),
            onPressed: () => _onSwitchFile(_currentIndex - 1),
          ),
          Material(
            type: MaterialType.transparency,
            shape: labelShape,
            clipBehavior: Clip.antiAlias,
            child: AppEntryInkWell(
              customBorder: labelShape,
              onTap: widget.files.length > 2
                  ? () => _showFileListSheet(context)
                  : null,
              child: SizedBox(
                height: innerSize,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${_currentIndex + 1} / ${widget.files.length}',
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                            color: cs.onSurface,
                          ),
                        ),
                        if (widget.files.length > 2) ...[
                          const SizedBox(width: AppSpacing.micro),
                          Icon(
                            Icons.unfold_more_rounded,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            style: appCompactIconButtonStyle(
              size: innerSize,
              shape: buttonShape,
            ),
            icon: const Icon(Icons.chevron_right_rounded),
            tooltip: i18n.tr('next_text_file'),
            onPressed: () => _onSwitchFile(_currentIndex + 1),
          ),
        ],
      ),
    );
  }
}

class _WorkPdfContent extends StatefulWidget {
  const _WorkPdfContent({
    super.key,
    required this.file,
    required this.workTextService,
    required this.request,
    required this.errorMessage,
    required this.retryLabel,
    required this.onRetry,
    required this.contentTopInset,
    required this.bottomPadding,
    this.bottomRightSwitcher,
  });

  final WorkTextFile file;
  final WorkTextService workTextService;
  final WorkTextReadRequest request;
  final String errorMessage;
  final String retryLabel;
  final VoidCallback onRetry;
  final double contentTopInset;
  final double bottomPadding;
  final Widget? bottomRightSwitcher;

  @override
  State<_WorkPdfContent> createState() => _WorkPdfContentState();
}

class _WorkPdfContentState extends State<_WorkPdfContent> {
  late final _opening = _openDocument();
  WorkPdfSource? _source;
  PdfDocument? _document;
  PdfController? _controller;
  final _pageRenders = <Future<Object?>>{};

  Future<PdfController?> _openDocument() async {
    final request = widget.request;
    final workTextService = widget.workTextService;
    final file = widget.file;
    WorkPdfSource? source;
    try {
      final PdfDocument document;
      if (Platform.isAndroid) {
        source = await workTextService.openPdfSource(file, request: request);
        if (!mounted || request.cancelled) return null;
        document = await PdfDocument.openFile(source.path);
      } else {
        // pdfx opens Windows paths with a synchronous whole-file ReadFile.
        final bytes = await workTextService.readDocumentBytes(
          file,
          request: request,
        );
        if (!mounted || request.cancelled) return null;
        if (bytes == null || bytes.isEmpty) throw StateError('PDF is empty');
        document = await PdfDocument.openData(bytes);
      }
      if (!mounted || request.cancelled) {
        await _closeDocument(document);
        return null;
      }
      _document = document;
      _source = source;
      // PdfView needs a resolved document because it may detach during opening.
      return _controller = PdfController(document: Future.value(document));
    } finally {
      if (!identical(_source, source)) await source?.release();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    final document = _document;
    if (document != null) {
      final source = _source;
      unawaited(_closeDocument(document).whenComplete(() => source?.release()));
    }
    super.dispose();
  }

  Future<void> _closeDocument(PdfDocument document) async {
    // Android requires each PdfRenderer.Page to be closed before its document.
    // PdfView's image futures complete after render and page.close().
    try {
      await Future.wait(_pageRenders);
    } catch (_) {
      // PdfView handles page-image errors. Still close the document.
    }
    try {
      await document.close();
    } catch (error, stackTrace) {
      AppLogService.warning(
        'Failed to close work PDF',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  void _trackPageRender(Future<Object?> render) {
    if (!_pageRenders.add(render)) return;
    unawaited(
      render.then<void>(
        (_) => _pageRenders.remove(render),
        onError: (Object _, StackTrace _) => _pageRenders.remove(render),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const builders = PdfViewBuilders<DefaultBuilderOptions>(
      options: DefaultBuilderOptions(),
    );
    const loader = Center(child: CircularProgressIndicator());

    return FutureBuilder<PdfController?>(
      future: _opening,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return AppOperationFeedback(
            key: const ValueKey<String>('work_pdf_load_error'),
            message: widget.errorMessage,
            actionLabel: widget.retryLabel,
            onAction: widget.onRetry,
          );
        }
        final controller = snapshot.data;
        final mediaPadding = MediaQuery.paddingOf(context);
        if (controller == null) {
          return Stack(
            children: [
              const Positioned.fill(child: loader),
              if (widget.bottomRightSwitcher != null)
                Positioned(
                  right: mediaPadding.right + 16,
                  bottom: widget.bottomPadding + 20,
                  child: widget.bottomRightSwitcher!,
                ),
            ],
          );
        }
        final hasPageBadge = (_document?.pagesCount ?? 0) > 1;
        final hasBottomControls =
            hasPageBadge || widget.bottomRightSwitcher != null;
        return Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  mediaPadding.left,
                  widget.contentTopInset,
                  mediaPadding.right,
                  widget.bottomPadding +
                      (hasBottomControls ? 76 : AppSpacing.lg),
                ),
                // The outer Padding already offsets below the floating header,
                // so clear PageHeaderInset here to avoid double top inset on
                // the Windows scrollbar and keep it flush against the viewport
                // right edge.
                child: PageHeaderInset(
                  topInset: 0,
                  child: PdfView(
                    controller: controller,
                    scrollDirection: Axis.vertical,
                    pageSnapping: false,
                    builders: PdfViewBuilders<DefaultBuilderOptions>(
                      options: builders.options,
                      documentLoaderBuilder: (_) => loader,
                      pageLoaderBuilder: (_) => loader,
                      pageBuilder: (context, render, index, document) {
                        _trackPageRender(render);
                        return builders.pageBuilder(
                          context,
                          render,
                          index,
                          document,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            if (hasBottomControls)
              Positioned(
                left: mediaPadding.left + 16,
                right: mediaPadding.right + 16,
                bottom: widget.bottomPadding + 20,
                child: Row(
                  children: [
                    if (hasPageBadge)
                      Flexible(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: PdfPageNumber(
                            controller: controller,
                            builder: (context, loading, page, pages) {
                              if (loading == PdfLoadingState.loading ||
                                  pages == null ||
                                  pages <= 1) {
                                return const SizedBox.shrink();
                              }
                              return HeaderFloatingSurface(
                                followBarGlass: true,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                child: Center(
                                  widthFactor: 1,
                                  child: Text(
                                    '$page / $pages',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.5,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (hasPageBadge && widget.bottomRightSwitcher != null)
                      const SizedBox(width: 8),
                    ?widget.bottomRightSwitcher,
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _TextBlockBoundary extends SingleChildRenderObjectWidget {
  const _TextBlockBoundary({required this.textLength, required super.child});

  final int textLength;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _TextBlockBoundaryBox(textLength);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _TextBlockBoundaryBox renderObject,
  ) {
    renderObject.textLength = textLength;
  }
}

class _TextBlockBoundaryBox extends RenderProxyBox {
  _TextBlockBoundaryBox(this._textLength);

  int _textLength;
  int get textLength => _textLength;
  set textLength(int value) {
    if (_textLength == value) return;
    _textLength = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    super.performLayout();
    RenderBox text = child!;
    // Selectable Text adds a MouseRegion above its paragraph.
    while (text is RenderProxyBox) {
      text = text.child!;
    }
    final paragraph = text as RenderParagraph;
    // Keep the newline in selection/copy, but reuse the paragraph's completed
    // layout to omit its empty last line. The next block supplies that line.
    final end = paragraph.getOffsetForCaret(
      TextPosition(offset: _textLength),
      Rect.zero,
    );
    size = constraints.constrain(Size(size.width, end.dy));
  }
}
