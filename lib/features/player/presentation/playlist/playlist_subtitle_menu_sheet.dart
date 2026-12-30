import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/widgets/app_buttons.dart';
import 'package:path/path.dart' as path;

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/state/subtitle_settings_provider.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/app_language.dart';
import '../../../../core/logging/app_log_service.dart';
import '../../../../core/media/music_track.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/subtitle_parser.dart';
import '../../../../core/translation/translation_service_settings.dart';
import '../../../../core/widgets/app_bottom_sheet.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/confirm_action_dialog.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../../library/application/work_text_service.dart';
import '../../../library/presentation/library_providers.dart';
import '../../application/playback_session_snapshot.dart';
import '../../application/playback_subtitle_service.dart';
import '../../application/subtitle_model_store.dart';
import '../../application/subtitle_generation.dart';
import '../playback_providers.dart';
import 'subtitle_editor_page.dart';
import 'subtitle_model_download_dialog.dart';
import 'subtitle_generation_dialog.dart';

Future<void> showSubtitleMenuBottomSheet({
  required BuildContext context,
  required PlaybackSessionSnapshot session,
  required VoidCallback? onToggleGlobalSubtitle,
}) {
  return AppBottomSheet.show<void>(
    context: context,
    builder: (sheetContext) => ClipRect(
      child: SubtitleMenuSheet(
        session: session,
        onToggleGlobalSubtitle: onToggleGlobalSubtitle,
        showBatchWorkAction: true,
      ),
    ),
  );
}

class SubtitleMenuSheet extends ConsumerStatefulWidget {
  const SubtitleMenuSheet({
    super.key,
    required this.session,
    this.onToggleGlobalSubtitle,
    this.generationUnavailableReason,
    this.showBatchWorkAction = false,
  });

  final PlaybackSessionSnapshot session;
  final VoidCallback? onToggleGlobalSubtitle;
  final String? Function()? generationUnavailableReason;
  final bool showBatchWorkAction;

  @override
  ConsumerState<SubtitleMenuSheet> createState() => _SubtitleMenuSheetState();
}

class _SubtitleMenuSheetState extends ConsumerState<SubtitleMenuSheet> {
  final GlobalKey _menuKey = GlobalKey();
  bool _importing = false;
  bool _importingSubtitleFile = false;
  bool _transcribingEntry = false;
  String? _checkingModelKey;
  List<WorkTextFile>? _scriptFiles;
  List<({String sourcePath, String name})>? _subtitleFiles;
  bool _subtitleBusy = false;
  double? _selectionMenuHeight;
  late PlaybackSubtitleService _subtitles;
  int _availableSubtitleCount = 0;
  int _subtitleCountRequestId = 0;
  String? _observedTrackPath;
  Duration? _observedOffset;
  (String, String?, String?)? _availableSubtitleCountKey;

  PlaybackSessionSnapshot get _liveSession {
    final asyncSession = ref.read(
      playbackSessionStateProvider(widget.session.id),
    );
    if (asyncSession.hasValue && asyncSession.value != null) {
      return asyncSession.value!;
    }
    if (!asyncSession.hasError) {
      return ref
              .read(playbackFacadeProvider)
              .sessionSnapshotById(widget.session.id) ??
          widget.session;
    }
    return widget.session;
  }

  String get _currentTrackPath => _liveSession.currentTrackPath;

  @override
  void initState() {
    super.initState();
    _subtitles = ref.read(playbackSubtitleServiceProvider)
      ..addListener(_handleSubtitleServiceChanged);
    final trackPath = _currentTrackPath;
    _observedTrackPath = trackPath;
    _observedOffset = trackPath.isEmpty
        ? Duration.zero
        : _subtitles.getOffset(trackPath);
    if (trackPath.isNotEmpty) {
      if (!_subtitles.hasResult(trackPath)) {
        unawaited(_subtitles.load(trackPath));
      }
      _updateAvailableSubtitleCount();
    }
  }

  @override
  void didUpdateWidget(SubtitleMenuSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextPath = _currentTrackPath;
    if (_observedTrackPath != nextPath) {
      _handleTrackChanged(nextPath);
    }
  }

  void _handleTrackChanged(String trackPath) {
    _observedTrackPath = trackPath;
    _subtitleFiles = null;
    _scriptFiles = null;
    _availableSubtitleCount = 0;
    if (trackPath.isNotEmpty && !_subtitles.hasResult(trackPath)) {
      unawaited(_subtitles.load(trackPath));
    }
    _updateAvailableSubtitleCount();
  }

  @override
  void dispose() {
    _subtitles.removeListener(_handleSubtitleServiceChanged);
    super.dispose();
  }

  (String, String?, String?) _subtitleCountKeyFor(String trackPath) => (
    trackPath,
    trackPath.isEmpty ? null : _subtitles.customPathFor(trackPath),
    trackPath.isEmpty ? null : _subtitles.trackSync(trackPath)?.sourcePath,
  );

  void _handleSubtitleServiceChanged() {
    if (_subtitles.generationJob?.status == SubtitleGenerationStatus.running) {
      return;
    }
    final trackPath = _currentTrackPath;
    final nextOffset = trackPath.isEmpty
        ? Duration.zero
        : _subtitles.getOffset(trackPath);
    final nextKey = _subtitleCountKeyFor(trackPath);
    if (nextOffset != _observedOffset &&
        nextKey == _availableSubtitleCountKey) {
      _observedOffset = nextOffset;
      return;
    }
    _observedOffset = nextOffset;
    _updateAvailableSubtitleCount();
  }

  void _updateAvailableSubtitleCount() {
    final trackPath = _currentTrackPath;
    _availableSubtitleCountKey = _subtitleCountKeyFor(trackPath);
    _observedOffset = trackPath.isEmpty
        ? Duration.zero
        : _subtitles.getOffset(trackPath);
    if (trackPath.isEmpty) {
      if (_availableSubtitleCount != 0) {
        setState(() => _availableSubtitleCount = 0);
      }
      return;
    }
    final requestId = ++_subtitleCountRequestId;
    _subtitles
        .availableSubtitleFiles(trackPath)
        .then((files) {
          if (!mounted || requestId != _subtitleCountRequestId) return;
          if (_currentTrackPath != trackPath) return;
          if (_availableSubtitleCount != files.length) {
            setState(() => _availableSubtitleCount = files.length);
          }
        })
        .catchError((_) {
          if (!mounted || requestId != _subtitleCountRequestId) return;
          if (_currentTrackPath != trackPath) return;
          if (_availableSubtitleCount != 0) {
            setState(() => _availableSubtitleCount = 0);
          }
        });
  }

  String _formatOffset(Duration offset) {
    final seconds = offset.inMilliseconds / 1000.0;
    if (offset == Duration.zero) return '0.0s';
    final sign = seconds > 0 ? '+' : '';
    return '$sign${seconds.toStringAsFixed(1)}s';
  }

  Future<void> _pickExistingSubtitle(PlaybackSubtitleService subtitles) async {
    if (_importing ||
        _subtitleBusy ||
        subtitles.generationJob?.status == SubtitleGenerationStatus.running) {
      return;
    }
    final menuHeight = _menuKey.currentContext?.size?.height;
    final trackPath = _currentTrackPath;
    setState(() => _subtitleBusy = true);
    try {
      final files = await subtitles.availableSubtitleFiles(trackPath);
      if (!mounted || _currentTrackPath != trackPath) return;
      if (files.isEmpty) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr('subtitle_selection_empty'),
          tone: AppFeedbackTone.warning,
          icon: Icons.subtitles_off_rounded,
        );
        return;
      }
      setState(() {
        _subtitleFiles = files;
        _selectionMenuHeight = menuHeight;
        _availableSubtitleCount = files.length;
      });
    } catch (_) {
      if (mounted && _currentTrackPath == trackPath) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr('subtitle_load_failed'),
          tone: AppFeedbackTone.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _subtitleBusy = false);
    }
  }

  Future<void> _selectSubtitleFile(
    PlaybackSubtitleService subtitles,
    String sourcePath,
  ) async {
    if (_subtitleBusy ||
        subtitles.generationJob?.status == SubtitleGenerationStatus.running) {
      return;
    }
    final trackPath = _currentTrackPath;
    final sessionId = widget.session.id;
    setState(() => _subtitleBusy = true);
    try {
      await subtitles.selectSubtitleFile(trackPath, sourcePath);
      if (!mounted ||
          _currentTrackPath != trackPath ||
          widget.session.id != sessionId) {
        return;
      }
      ref
          .read(subtitleSettingsProvider.notifier)
          .ensureSubtitlesEnabled(sessionId);
      setState(() => _subtitleFiles = null);
      showAppSnackBar(
        context,
        ref.read(appLanguageProviderInstanceProvider).tr('subtitle_selected'),
        tone: AppFeedbackTone.success,
        icon: Icons.check_circle_rounded,
      );
    } catch (_) {
      if (mounted &&
          _currentTrackPath == trackPath &&
          widget.session.id == sessionId) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr('subtitle_load_failed'),
          tone: AppFeedbackTone.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _subtitleBusy = false);
    }
  }

  Future<void> _pickSubtitleFile(
    BuildContext context,
    PlaybackSubtitleService subtitles,
  ) async {
    if (_importing ||
        subtitles.generationJob?.status == SubtitleGenerationStatus.running) {
      return;
    }
    setState(() {
      _importing = true;
      _importingSubtitleFile = true;
    });
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final trackPath = _currentTrackPath;

    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'lrc',
          'srt',
          'vtt',
          'webvtt',
          'ass',
          'ssa',
          'txt',
        ],
      );
      if (!mounted) return;
      final selected = result?.files.singleOrNull;
      final identifier = selected?.identifier;
      final selectedPath = identifier?.startsWith('content://') == true
          ? identifier
          : selected?.path;
      if (selectedPath == null || selectedPath.isEmpty) return;
      final overwrite = await _confirmSubtitleOverwrite(subtitles, trackPath);
      if (overwrite == null) return;
      final track = await subtitles.importSubtitle(
        trackPath,
        selectedPath,
        fileName: selected?.name,
        overwrite: overwrite,
      );
      if (!mounted || !context.mounted) return;

      if (track != null) {
        ref
            .read(subtitleSettingsProvider.notifier)
            .ensureSubtitlesEnabled(widget.session.id);
        _updateAvailableSubtitleCount();
        showAppSnackBar(
          context,
          i18n.tr('subtitle_imported'),
          tone: AppFeedbackTone.success,
          icon: Icons.check_circle_rounded,
        );
      } else {
        showAppSnackBar(
          context,
          i18n.tr('subtitle_import_failed'),
          tone: AppFeedbackTone.warning,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (error, stackTrace) {
      AppLogService.warning(
        'subtitle_import_failed',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted && context.mounted) {
        showAppSnackBar(
          context,
          i18n.tr('subtitle_import_failed'),
          tone: AppFeedbackTone.warning,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
          _importingSubtitleFile = false;
        });
      }
    }
  }

  Future<void> _showGeneration(PlaybackSubtitleService subtitles) async {
    if (subtitles.generationJob == null) return;
    await showAppDialog<void>(
      context: context,
      builder: (_) => SubtitleGenerationDialog(service: subtitles),
    );
  }

  void _showTaskFailure() {
    if (mounted) {
      showAppSnackBar(
        context,
        ref
            .read(appLanguageProviderInstanceProvider)
            .tr('subtitle_task_failed'),
        tone: AppFeedbackTone.warning,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  Future<void> _pickScriptFile() async {
    if (_importing) return;
    final menuHeight = _menuKey.currentContext?.size?.height;
    setState(() => _importing = true);
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      if (_subtitles.managesOnline(_currentTrackPath)) {
        setState(() {
          _scriptFiles = [
            ..._subtitles.onlineScripts(_currentTrackPath),
            WorkTextFile(
              name: i18n.tr('subtitle_pick_local_script'),
              relativePath: '',
              path: '',
            ),
          ];
          _selectionMenuHeight = menuHeight;
        });
        return;
      }
      final target = ref
          .read(libraryFacadeProvider)
          .audioDetailTargetForPath(_currentTrackPath);
      final folderPath = target.isLibraryRootFolder
          ? target.targetPath
          : PathMatcher.parentPath(target.targetPath);
      final files = folderPath == null
          ? const <WorkTextFile>[]
          : (await ref
                    .read(workTextServiceProvider)
                    .findWorkTextFiles(folderPath))
                .where((file) {
                  final extension = path.extension(file.name).toLowerCase();
                  return extension == '.txt' || extension == '.md';
                })
                .toList(growable: false);
      if (!mounted) return;
      if (files.isEmpty) {
        showAppSnackBar(
          context,
          i18n.tr('script_text_not_found'),
          tone: AppFeedbackTone.warning,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }
      setState(() {
        _scriptFiles = files;
        _selectionMenuHeight = menuHeight;
      });
    } catch (_) {
      _showTaskFailure();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _selectScriptFile(
    PlaybackSubtitleService subtitles,
    WorkTextFile selected,
  ) async {
    if (_importing || _scriptFiles == null) return;
    setState(() {
      _importing = true;
      _scriptFiles = null;
    });
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final trackPath = _currentTrackPath;
    try {
      if (selected.path.isEmpty) {
        final result = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['txt', 'md'],
        );
        final file = result?.files.singleOrNull;
        if (!mounted || trackPath != _currentTrackPath || file == null) return;
        final source = file.identifier?.startsWith('content://') == true
            ? file.identifier
            : file.path;
        if (source == null || source.isEmpty) return;
        selected = WorkTextFile(
          name: file.name,
          relativePath: '',
          path: source,
        );
      }
      final selectedPath = selected.path;
      if (path.extension(selected.name).toLowerCase() == '.txt' &&
          await subtitles.isTimedSubtitleFile(selectedPath)) {
        if (!mounted) return;
        await _pickTimedScript(
          subtitles,
          selectedPath,
          trackPath: trackPath,
          fileName: selected.name,
        );
        return;
      }
      if (!mounted) return;
      if (_importing) {
        setState(() => _importing = false);
      }
      if (subtitles.hasKnownSubtitle(trackPath)) {
        final confirmed = await showConfirmActionDialog(
          context: context,
          title: i18n.tr('subtitle_script_existing_title'),
          message: i18n.tr('subtitle_script_existing_hint'),
          cancelLabel: i18n.tr('cancel'),
          confirmLabel: i18n.tr('subtitle_script_continue'),
          isDestructive: false,
        );
        if (!mounted || !confirmed) return;
      }
      if (!mounted) return;
      if (!await _confirmModelsDownload(const <SubtitleModelSpec>[
        SubtitleModelStore.japaneseCtc,
      ], checkKey: 'script')) {
        return;
      }
      if (!mounted) return;
      final downloadingInBackground = subtitles.modelStore
          .snapshot(SubtitleModelStore.japaneseCtc)
          .active;
      final settings = ref.read(subtitleSettingsProvider.notifier);
      final sessionId = widget.session.id;
      if (subtitles.startScriptGeneration(
        trackPath,
        selectedPath,
        onApplied: () => settings.ensureSubtitlesEnabled(sessionId),
      )) {
        if (!downloadingInBackground) {
          await _showGeneration(subtitles);
        }
      }
    } catch (_) {
      _showTaskFailure();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _pickTimedScript(
    PlaybackSubtitleService subtitles,
    String selectedPath, {
    required String trackPath,
    required String fileName,
  }) async {
    final overwrite = await _confirmSubtitleOverwrite(subtitles, trackPath);
    if (overwrite == null) return;
    if (mounted) setState(() => _importingSubtitleFile = true);
    final Object? imported;
    try {
      imported = await subtitles.importSubtitle(
        trackPath,
        selectedPath,
        fileName: fileName,
        overwrite: overwrite,
      );
    } finally {
      if (mounted) setState(() => _importingSubtitleFile = false);
    }
    if (!mounted) return;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    if (imported != null) {
      ref
          .read(subtitleSettingsProvider.notifier)
          .ensureSubtitlesEnabled(widget.session.id);
      _updateAvailableSubtitleCount();
    }
    showAppSnackBar(
      context,
      i18n.tr(
        imported == null ? 'subtitle_import_failed' : 'subtitle_imported',
      ),
      tone: imported == null
          ? AppFeedbackTone.warning
          : AppFeedbackTone.success,
    );
  }

  Future<bool?> _confirmSubtitleOverwrite(
    PlaybackSubtitleService subtitles,
    String trackPath, {
    String messageKey = 'subtitle_import_overwrite_hint',
  }) async {
    if (subtitles.managesOnline(trackPath)) return false;
    final exists = await subtitles.hasLocalSubtitleFile(trackPath);
    if (!mounted) return null;
    if (!exists) return false;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final confirmed = await showConfirmActionDialog(
      context: context,
      title: i18n.tr('subtitle_import_overwrite_title'),
      message: i18n.tr(messageKey),
      cancelLabel: i18n.tr('cancel'),
      confirmLabel: i18n.tr('subtitle_import_overwrite'),
      isDestructive: false,
    );
    return confirmed ? true : null;
  }

  Future<String?> _showLanguageOptionDialog({
    required String title,
    required String hint,
    required IconData icon,
    required List<
      ({
        String code,
        String badge,
        Color Function(ColorScheme cs) badgeColor,
        String title,
        String subtitle,
      })
    >
    options,
  }) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return showAppDialog<String>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final cs = theme.colorScheme;
        final tokens = AppDesignTokens.of(dialogContext);
        final cardRadius = BorderRadius.circular(tokens.radiusCard);

        Widget buildOption(
          ({
            String code,
            String badge,
            Color Function(ColorScheme cs) badgeColor,
            String title,
            String subtitle,
          })
          option,
        ) {
          final color = option.badgeColor(cs);
          return Material(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
            shape: RoundedRectangleBorder(
              borderRadius: cardRadius,
              side: BorderSide(
                color: appOverlayBorderColor(cs, tokens),
                width: 0.5,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: AppEntryInkWell(
              borderRadius: cardRadius,
              onTap: () => Navigator.pop(dialogContext, option.code),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 36,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(
                          tokens.radiusControl,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          option.badge,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: color,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            option.title,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            option.subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return AppDialog(
          title: title,
          icon: icon,
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                hint,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              for (var index = 0; index < options.length; index++) ...[
                if (index > 0) const SizedBox(height: AppSpacing.sm),
                buildOption(options[index]),
              ],
            ],
          ),
          actions: AppDialogActions(
            children: [
              AppSecondaryButton(
                onPressed: () => Navigator.pop(dialogContext),
                label: i18n.tr('cancel'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _translateSubtitle() async {
    final trackPath = _currentTrackPath;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final subtitles = ref.read(playbackSubtitleServiceProvider);
    final detectedSource = await subtitles.detectSubtitleSourceLanguageForTrack(
      trackPath,
    );
    if (!mounted || _currentTrackPath != trackPath) return;
    final customTranslation = subtitles.translationService.usesCustomBackendFor(
      TextTranslationScene.subtitle,
    );
    final customModel = subtitles.translationService.settings.model.trim();
    final translateHint = customTranslation
        ? i18n.tr('subtitle_translate_custom_hint', {
            'model': customModel.isEmpty
                ? i18n.tr('translation_provider_custom')
                : customModel,
          })
        : i18n.tr('subtitle_translate_hint');

    final allTargets = [
      (
        code: 'zh',
        badge: 'ZH',
        badgeColor: (ColorScheme cs) => cs.primary,
        title: i18n.tr('subtitle_language_zh'),
        subtitle: i18n.tr('subtitle_language_zh_secondary'),
      ),
      (
        code: 'zh-TW',
        badge: '繁',
        badgeColor: (ColorScheme cs) => cs.tertiary,
        title: i18n.tr('subtitle_language_zh_tw'),
        subtitle: i18n.tr('subtitle_language_zh_tw_secondary'),
      ),
      (
        code: 'en',
        badge: 'EN',
        badgeColor: (ColorScheme cs) => cs.secondary,
        title: i18n.tr('subtitle_language_en'),
        subtitle: i18n.tr('subtitle_language_en_secondary'),
      ),
      (
        code: 'ja',
        badge: 'JA',
        badgeColor: (ColorScheme cs) => cs.primary,
        title: i18n.tr('subtitle_language_ja'),
        subtitle: i18n.tr('subtitle_language_ja_secondary'),
      ),
    ];
    final targetOptions = allTargets
        .where(
          (option) =>
              (detectedSource != 'en' && detectedSource != 'ja') ||
              option.code != detectedSource,
        )
        .toList(growable: false);

    final targetLanguage = await _showLanguageOptionDialog(
      title: i18n.tr('subtitle_choose_language'),
      hint: translateHint,
      icon: Icons.translate_rounded,
      options: targetOptions,
    );
    if (!mounted || targetLanguage == null || _currentTrackPath != trackPath) {
      return;
    }
    final settings = ref.read(subtitleSettingsProvider.notifier);
    final sessionId = widget.session.id;
    if (subtitles.startTranslationGeneration(
      trackPath,
      targetLanguage,
      sourceLanguage: detectedSource,
      onApplied: () => settings.ensureSubtitlesEnabled(sessionId),
    )) {
      await _showGeneration(subtitles);
    }
  }

  Future<String?> _pickAsrLanguage(SubtitleAsrModelOption model) async {
    if (model.supportedLanguages.length <= 1) {
      return model.supportedLanguages.first;
    }
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final options =
        <
          ({
            String code,
            String badge,
            Color Function(ColorScheme cs) badgeColor,
            String title,
            String subtitle,
          })
        >[
          (
            code: 'auto',
            badge: 'AUTO',
            badgeColor: (ColorScheme cs) => cs.tertiary,
            title: i18n.tr('subtitle_asr_language_auto'),
            subtitle: i18n.tr('subtitle_asr_language_auto_secondary'),
          ),
        ];
    for (final lang in model.supportedLanguages) {
      switch (lang) {
        case 'ja':
          options.add((
            code: 'ja',
            badge: 'JA',
            badgeColor: (ColorScheme cs) => cs.primary,
            title: i18n.tr('subtitle_language_ja'),
            subtitle: i18n.tr('subtitle_language_ja_secondary'),
          ));
        case 'zh':
          options.add((
            code: 'zh',
            badge: 'ZH',
            badgeColor: (ColorScheme cs) => cs.secondary,
            title: i18n.tr('subtitle_language_zh'),
            subtitle: i18n.tr('subtitle_language_zh_secondary'),
          ));
        case 'en':
          options.add((
            code: 'en',
            badge: 'EN',
            badgeColor: (ColorScheme cs) => cs.secondary,
            title: i18n.tr('subtitle_language_en'),
            subtitle: i18n.tr('subtitle_language_en_secondary'),
          ));
      }
    }
    return _showLanguageOptionDialog(
      title: i18n.tr('subtitle_asr_choose_language'),
      hint: i18n.tr('subtitle_asr_choose_language_hint'),
      icon: Icons.graphic_eq_rounded,
      options: options,
    );
  }

  Future<void> _transcribeAudio(PlaybackSubtitleService subtitles) async {
    if (_importing ||
        _subtitleBusy ||
        _transcribingEntry ||
        _checkingModelKey != null ||
        subtitles.generationJob?.status == SubtitleGenerationStatus.running) {
      return;
    }
    final trackPath = _currentTrackPath;
    final sessionId = widget.session.id;
    _transcribingEntry = true;
    try {
      final primary = await subtitles.transcriptionSubtitleTarget(trackPath);
      if (!mounted || _currentTrackPath != trackPath) return;
      if (primary.sourcePath != null) {
        final i18n = ref.read(appLanguageProviderInstanceProvider);
        final confirmed = await showConfirmActionDialog(
          context: context,
          title: i18n.tr('subtitle_import_overwrite_title'),
          message: i18n.tr('subtitle_transcribe_overwrite_hint'),
          cancelLabel: i18n.tr('cancel'),
          confirmLabel: i18n.tr('subtitle_import_overwrite'),
          isDestructive: false,
        );
        if (!confirmed || !mounted || _currentTrackPath != trackPath) return;
      }
      final selectedLanguage = await _pickAsrLanguage(subtitles.activeAsrModel);
      if (selectedLanguage == null ||
          !mounted ||
          _currentTrackPath != trackPath) {
        return;
      }
      final asrSpecs = subtitles.activeAsrModel.bundleSpecs;
      if (!await _confirmModelsDownload(
        asrSpecs,
        checkKey: 'transcribe',
        titleKey: 'subtitle_asr_model_download_title',
        messageKey: 'subtitle_asr_model_download_message',
      )) {
        return;
      }
      if (!mounted || _currentTrackPath != trackPath) return;
      final downloadingInBackground = subtitles.modelStore
          .bundleSnapshot(asrSpecs)
          .active;
      final settings = ref.read(subtitleSettingsProvider.notifier);
      if (subtitles.startTranscriptionGeneration(
        trackPath,
        expectedPrimary: primary,
        language: selectedLanguage,
        onApplied: () => settings.ensureSubtitlesEnabled(sessionId),
      )) {
        if (!downloadingInBackground) {
          await _showGeneration(subtitles);
        }
      }
    } catch (error, stackTrace) {
      AppLogService.warning(
        'subtitle_transcribe_entry_failed',
        error: error,
        stackTrace: stackTrace,
      );
      _showTaskFailure();
    } finally {
      _transcribingEntry = false;
    }
  }

  bool _hasMultipleWorkAudioTracks() {
    if (widget.showBatchWorkAction) return true;
    final custom = widget.session.customQueueTracks;
    if (custom != null) {
      return custom.where((t) => !t.isVideo).length > 1;
    }
    final queue = widget.session.playbackQueue;
    if (queue != null) {
      var count = 0;
      for (final entry in queue.entries) {
        for (final track in entry.tracks) {
          if (!track.isVideo && ++count > 1) return true;
        }
      }
    }
    return false;
  }

  Future<void> _startBatchWorkSubtitles(
    PlaybackSubtitleService subtitles,
  ) async {
    if (_importing ||
        _subtitleBusy ||
        _transcribingEntry ||
        _checkingModelKey != null ||
        subtitles.generationJob?.status == SubtitleGenerationStatus.running ||
        subtitles.isBatchRunning) {
      return;
    }
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final playback = ref.read(playbackFacadeProvider);
    final runtimeSession = playback.sessionById(widget.session.id);
    final seen = <String>{};
    final trackPaths = <String>[];
    void addPath(String candidate) {
      if (candidate.isEmpty) return;
      if (seen.add(PathMatcher.equivalenceKey(candidate))) {
        trackPaths.add(candidate);
      }
    }

    final customTracks = runtimeSession?.customQueueTracks;
    MusicTrack? currentCustomTrack;
    if (customTracks != null && _currentTrackPath.isNotEmpty) {
      for (final track in customTracks) {
        if (PathMatcher.equalsNormalized(track.path, _currentTrackPath)) {
          currentCustomTrack = track;
          break;
        }
      }
    }
    if (currentCustomTrack != null && currentCustomTrack.isRemoteMedia) {
      final workKey =
          currentCustomTrack.remoteMetadata?['workKey']?.toString() ??
          currentCustomTrack.remoteSourceId ??
          '';
      for (final track in customTracks!) {
        final candidateKey =
            track.remoteMetadata?['workKey']?.toString() ??
            track.remoteSourceId ??
            '';
        if (!track.isVideo && (workKey.isEmpty || candidateKey == workKey)) {
          addPath(track.path);
        }
      }
    } else if (_currentTrackPath.isNotEmpty) {
      final library = ref.read(libraryFacadeProvider);
      final target = library.audioDetailTargetForPath(_currentTrackPath);
      final folder = target.isLibraryRootFolder
          ? target.targetPath
          : PathMatcher.parentPath(target.targetPath);
      if (customTracks != null && folder != null) {
        for (final track in customTracks) {
          if (!track.isVideo &&
              PathMatcher.isWithinOrEqual(track.path, folder)) {
            addPath(track.path);
          }
        }
      }
      if (trackPaths.isEmpty && folder != null) {
        for (final track in library.library) {
          if (!track.isVideo &&
              PathMatcher.isWithinOrEqual(track.path, folder)) {
            addPath(track.path);
          }
        }
      }
      if (trackPaths.isEmpty) addPath(_currentTrackPath);
    }
    if (trackPaths.isEmpty) return;

    final selectedLanguage = await _pickAsrLanguage(subtitles.activeAsrModel);
    if (selectedLanguage == null || !mounted) return;
    final asrSpecs = subtitles.activeAsrModel.bundleSpecs;
    if (!await _confirmModelsDownload(
      asrSpecs,
      checkKey: 'batch_work',
      titleKey: 'subtitle_asr_model_download_title',
      messageKey: 'subtitle_asr_model_download_message',
    )) {
      return;
    }
    if (!mounted) return;
    final includeTranslation = await showAppDialog<bool?>(
      context: context,
      builder: (dialogContext) => AppDialog(
        title: i18n.tr('subtitle_batch_work_title'),
        icon: Icons.queue_music_rounded,
        content: Text(
          i18n.tr('subtitle_batch_work_confirm', {
            'count': '${trackPaths.length}',
          }),
        ),
        actions: AppDialogActions(
          children: [
            AppSecondaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              label: i18n.tr('cancel'),
            ),
            AppSecondaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              label: i18n.tr('subtitle_batch_asr_only'),
            ),
            AppPrimaryButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              label: i18n.tr('subtitle_batch_asr_and_translate'),
            ),
          ],
        ),
      ),
    );
    if (includeTranslation == null || !mounted) return;
    String? translateTarget;
    if (includeTranslation) {
      translateTarget = switch (i18n.language) {
        AppLanguage.zh => 'zh',
        AppLanguage.en => 'en',
        AppLanguage.ja => 'ja',
      };
    }
    final started = subtitles.startBatchWorkSubtitles(
      trackPaths,
      asrLanguage: selectedLanguage,
      translateTargetLanguage: translateTarget,
    );
    if (started && mounted) {
      showAppSnackBar(
        context,
        i18n.tr('subtitle_batch_started', {'count': '${trackPaths.length}'}),
        tone: AppFeedbackTone.success,
        icon: Icons.queue_music_rounded,
      );
    }
  }

  Future<bool> _confirmModelsDownload(
    List<SubtitleModelSpec> specs, {
    required String checkKey,
    String titleKey = 'subtitle_model_download_title',
    String messageKey = 'subtitle_model_download_message',
  }) async {
    final store = ref.read(playbackSubtitleServiceProvider).modelStore;
    setState(() => _checkingModelKey = checkKey);
    late final SubtitleModelStatus status;
    try {
      status = await store.bundleStatus(specs);
    } finally {
      if (mounted) {
        setState(() => _checkingModelKey = null);
      }
    }
    if (!mounted) return false;
    if (status.ready) return true;
    final downloaded = await showAppDialog<bool>(
      context: context,
      builder: (_) => SubtitleModelDownloadDialog(
        store: store,
        specs: specs,
        status: status,
        titleKey: titleKey,
        messageKey: messageKey,
      ),
    );
    return mounted && downloaded == true;
  }

  void _adjustOffset(PlaybackSubtitleService subtitles, int deltaMs) {
    final trackPath = _currentTrackPath;
    final currentOffset = subtitles.getOffset(trackPath);
    final nextMs = (currentOffset.inMilliseconds + deltaMs).clamp(
      -60000,
      60000,
    );
    if (nextMs == currentOffset.inMilliseconds) return;
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    unawaited(
      subtitles.setTrackOffset(trackPath, Duration(milliseconds: nextMs)),
    );
  }

  void _resetOffset(PlaybackSubtitleService subtitles) {
    final trackPath = _currentTrackPath;
    if (subtitles.getOffset(trackPath) == Duration.zero) return;
    AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection);
    unawaited(subtitles.setTrackOffset(trackPath, Duration.zero));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final subtitles = ref.watch(playbackSubtitleServiceProvider);
    final (showSubtitles, globalSubtitles, displayMode) = ref.watch(
      subtitleSettingsProvider.select(
        (state) => (
          state.isShowEnabled(widget.session.id),
          state.isGlobalEnabled(widget.session.id),
          state.displayMode,
        ),
      ),
    );
    final selectedTrackPath = ref.watch(
      playbackSessionStateProvider(
        widget.session.id,
      ).select((asyncSession) => asyncSession.value?.currentTrackPath),
    );
    final trackPath =
        selectedTrackPath ??
        (ref.read(playbackSessionStateProvider(widget.session.id)).hasError
            ? widget.session.currentTrackPath
            : ref
                      .read(playbackFacadeProvider)
                      .sessionSnapshotById(widget.session.id)
                      ?.currentTrackPath ??
                  widget.session.currentTrackPath);
    if (_observedTrackPath != trackPath) {
      _observedTrackPath = trackPath;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _currentTrackPath != trackPath) return;
        setState(() {
          _subtitleFiles = null;
          _scriptFiles = null;
          _availableSubtitleCount = 0;
        });
        if (trackPath.isNotEmpty && !_subtitles.hasResult(trackPath)) {
          unawaited(_subtitles.load(trackPath));
        }
        _updateAvailableSubtitleCount();
      });
    }

    return ListenableBuilder(
      listenable: subtitles,
      builder: (context, _) {
        final activeOffset = subtitles.getOffset(trackPath);
        final activeTrack = subtitles.trackSync(trackPath);
        final canEditSubtitle =
            activeTrack?.cues.isNotEmpty == true &&
            subtitles.canEditSubtitle(trackPath);
        final generationJob = subtitles.generationJob;
        final generationBusy =
            generationJob?.status == SubtitleGenerationStatus.running;
        final generationUnavailableKey =
            widget.generationUnavailableReason == null
            ? subtitleGenerationUnavailableReason
            : widget.generationUnavailableReason!();
        final hasSubtitle =
            trackPath.isNotEmpty &&
            (activeTrack?.cues.isNotEmpty == true ||
                subtitles.hasKnownSubtitle(trackPath));
        final availableDisplayModes =
            activeTrack?.availableDisplayModes ?? const <SubtitleDisplayMode>{};
        final selectedModes = availableDisplayModes.length <= 1
            ? availableDisplayModes
            : {displayMode};
        final online = subtitles.managesOnline(trackPath);
        final importEnabled =
            trackPath.isNotEmpty &&
            (online || subtitles.canEditSubtitle(trackPath)) &&
            !_importing &&
            !_subtitleBusy &&
            !(generationBusy && generationJob?.trackPath == trackPath);
        final selectionEnabled =
            trackPath.isNotEmpty &&
            (!PathMatcher.isRemoteUri(trackPath) || online) &&
            !_importing &&
            !_subtitleBusy &&
            !generationBusy &&
            (_availableSubtitleCount > 1 ||
                (online && activeTrack == null && _availableSubtitleCount > 0));
        final generateEnabled =
            importEnabled &&
            !generationBusy &&
            _checkingModelKey == null &&
            generationUnavailableKey == null;
        final translateEnabled =
            importEnabled &&
            !generationBusy &&
            _checkingModelKey == null &&
            activeTrack?.cues.isNotEmpty == true;
        final isOffsetZero = activeOffset == Duration.zero;
        final scriptFiles = _scriptFiles;
        final subtitleFiles = _subtitleFiles;
        final selectingFiles = scriptFiles != null || subtitleFiles != null;
        final selectionFiles =
            subtitleFiles ??
            scriptFiles
                ?.map(
                  (file) => (
                    sourcePath: file.path,
                    name: file.relativePath.isEmpty
                        ? file.name
                        : file.relativePath,
                  ),
                )
                .toList(growable: false) ??
            const <({String sourcePath, String name})>[];
        final selectionBusy = _subtitleBusy || generationBusy;
        final selectedSource = online && subtitleFiles != null
            ? subtitles.selectedOnlineSource(trackPath)
            : activeTrack?.sourcePath;
        String choiceLabel(int index) {
          final item = selectionFiles[index];
          if (subtitleFiles == null || !subtitles.managesOnline(trackPath)) {
            return item.name;
          }
          final id = path.basename(item.sourcePath);
          final label = switch (id.split('-').first) {
            'transcription' => i18n.tr('subtitle_transcribe_generate'),
            'script' => i18n.tr('subtitle_script_generate'),
            'edited' => i18n.tr('subtitle_edit'),
            'translation' => () {
              final lower = item.name.toLowerCase();
              if (lower.endsWith('.srt')) {
                final stem = lower.substring(0, lower.length - 4);
                final dot = stem.lastIndexOf('.');
                final langTag = dot >= 0 ? stem.substring(dot + 1) : '';
                final normalized = normalizeSubtitleTargetLanguage(langTag);
                if (normalized != null) {
                  return i18n.tr(switch (normalized) {
                    'en' => 'subtitle_language_en',
                    'ja' => 'subtitle_language_ja',
                    'zh-TW' => 'subtitle_language_zh_tw',
                    _ => 'subtitle_language_zh',
                  });
                }
              }
              return item.name;
            }(),
            _ => item.name,
          };
          return '${index + 1}. $label';
        }

        Widget buildMenu({
          Key? key,
          required Widget header,
          required Widget body,
          FlexFit bodyFit = FlexFit.loose,
        }) => Padding(
          padding: AppBottomSheet.bottomPadding,
          child: Column(
            key: key,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(padding: AppBottomSheet.headerPadding, child: header),
              Flexible(fit: bodyFit, child: body),
            ],
          ),
        );

        Widget buildHeader({
          required bool selectingScript,
          bool selectingSubtitle = false,
        }) => AppBottomSheetHeader(
          key: ValueKey(
            selectingSubtitle
                ? 'subtitle_selection_header'
                : selectingScript
                ? 'subtitle_script_header'
                : 'subtitle_menu_header',
          ),
          icon: selectingScript
              ? Icons.text_snippet_rounded
              : Icons.subtitles_rounded,
          title: i18n.tr(
            selectingSubtitle
                ? 'subtitle_select'
                : selectingScript
                ? 'subtitle_script_selection_title'
                : 'subtitles',
          ),
          trailing: selectingScript || selectingSubtitle
              ? IconButton(
                  key: ValueKey(
                    selectingSubtitle
                        ? 'subtitle_selection_back'
                        : 'subtitle_script_back',
                  ),
                  style: appCompactIconButtonStyle(
                    iconSize: 24,
                    foregroundColor: cs.primary,
                    platform: Theme.of(context).platform,
                  ),
                  icon: const Icon(Icons.arrow_back_rounded),
                  tooltip: i18n.tr('back'),
                  onPressed: _subtitleBusy
                      ? null
                      : () => setState(() {
                          _scriptFiles = null;
                          _subtitleFiles = null;
                        }),
                )
              : null,
        );
        final tokens = AppDesignTokens.of(context);
        final cardRadius = tokens.radiusSection;
        final cardBorderColor = appOverlayBorderColor(cs, tokens);
        final cardDecoration = BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(cardRadius),
          border: Border.all(color: cardBorderColor, width: 0.5),
        );
        final disabledColor = cs.onSurface.withValues(alpha: 0.38);
        Widget cardDivider() => Divider(
          height: 1,
          thickness: 0.5,
          indent: 16,
          endIndent: 16,
          color: cardBorderColor,
        );
        Widget switchTile({
          required BorderRadius borderRadius,
          required IconData icon,
          required String title,
          required bool value,
          required VoidCallback onToggle,
        }) => SwitchListTile(
          shape: RoundedRectangleBorder(borderRadius: borderRadius),
          secondary: Icon(
            icon,
            color: !hasSubtitle
                ? disabledColor
                : (value ? cs.primary : cs.onSurfaceVariant),
          ),
          title: Text(
            title,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontWeight: FontWeight.w600,
              color: !hasSubtitle ? disabledColor : null,
            ),
          ),
          value: value,
          onChanged: !hasSubtitle
              ? null
              : (_) {
                  AppInteractionFeedback.trigger(
                    AppInteractionFeedbackType.selection,
                  );
                  onToggle();
                },
        );
        const busyIndicator = SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
        Widget actionTile({
          required Key key,
          required bool enabled,
          required IconData icon,
          required String title,
          required VoidCallback? onTap,
          Widget? subtitle,
          Widget? trailingOverride,
        }) => ListTile(
          key: key,
          enabled: enabled,
          subtitle: subtitle,
          leading: Icon(icon, color: enabled ? cs.primary : disabledColor),
          title: Text(
            title,
            style: theme.textTheme.bodyLarge?.copyWith(
              fontWeight: FontWeight.w600,
              color: enabled ? null : disabledColor,
            ),
          ),
          trailing:
              trailingOverride ??
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: enabled ? null : disabledColor,
              ),
          onTap: enabled ? onTap : null,
        );
        final selectionContent = !selectingFiles
            ? null
            : ColoredBox(
                color:
                    theme.bottomSheetTheme.modalBackgroundColor ??
                    theme.bottomSheetTheme.backgroundColor ??
                    (theme.platform == TargetPlatform.windows
                        ? appFloatingSurfaceColor(cs)
                        : cs.surfaceContainerLow),
                child: SafeArea(
                  top: false,
                  child: buildMenu(
                    key: ValueKey(
                      subtitleFiles != null
                          ? 'subtitle_file_selection'
                          : 'subtitle_script_selection',
                    ),
                    header: buildHeader(
                      selectingScript: scriptFiles != null,
                      selectingSubtitle: subtitleFiles != null,
                    ),
                    bodyFit: FlexFit.tight,
                    body: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(
                        context,
                      ).copyWith(scrollbars: false),
                      child: SingleChildScrollView(
                        padding: AppBottomSheet.horizontalPadding,
                        key: ValueKey(
                          subtitleFiles != null
                              ? 'subtitle_files'
                              : 'subtitle_script_files',
                        ),
                        // Keep tile backgrounds and feedback inside the scroll viewport.
                        child: Theme(
                          data: AppEntryInkWell.entryTheme(context),
                          child: Container(
                            decoration: cardDecoration,
                            clipBehavior: Clip.antiAlias,
                            child: Material(
                              type: MaterialType.transparency,
                              borderRadius: BorderRadius.circular(cardRadius),
                              clipBehavior: Clip.antiAlias,
                              child: ListTileTheme.merge(
                                shape: const RoundedRectangleBorder(),
                                child: Column(
                                  children: [
                                    for (
                                      var index = 0;
                                      index < selectionFiles.length;
                                      index++
                                    ) ...[
                                      if (index > 0) cardDivider(),
                                      ListTile(
                                        key: subtitleFiles == null
                                            ? null
                                            : ValueKey(
                                                selectionFiles[index]
                                                    .sourcePath,
                                              ),
                                        enabled:
                                            subtitleFiles == null ||
                                            !selectionBusy,
                                        titleAlignment:
                                            ListTileTitleAlignment.top,
                                        leading: Icon(
                                          subtitleFiles != null
                                              ? Icons.subtitles_rounded
                                              : Icons.text_snippet_rounded,
                                          color: cs.primary,
                                        ),
                                        title: Text(
                                          choiceLabel(index),
                                          style: theme.textTheme.bodyLarge
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        trailing:
                                            subtitleFiles != null &&
                                                selectionFiles[index]
                                                        .sourcePath ==
                                                    selectedSource
                                            ? Icon(
                                                Icons.check_rounded,
                                                color: cs.primary,
                                              )
                                            : null,
                                        onTap: selectionBusy
                                            ? null
                                            : subtitleFiles != null
                                            ? () => _selectSubtitleFile(
                                                subtitles,
                                                selectionFiles[index]
                                                    .sourcePath,
                                              )
                                            : () => _selectScriptFile(
                                                subtitles,
                                                scriptFiles![index],
                                              ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ).withWindowsSmoothScroll(),
                    ),
                  ),
                ),
              );

        Widget menuCard(Widget child) => Container(
          clipBehavior: Clip.antiAlias,
          decoration: cardDecoration,
          child: Material(
            type: MaterialType.transparency,
            borderRadius: BorderRadius.circular(cardRadius),
            clipBehavior: Clip.antiAlias,
            child: child,
          ),
        );

        Widget offsetButton(String label, int milliseconds) => Expanded(
          flex: 4,
          child: _SyncControlButton(
            label: label,
            onPressed: hasSubtitle
                ? () => _adjustOffset(subtitles, milliseconds)
                : null,
          ),
        );

        final importCard = menuCard(
          ListTileTheme.merge(
            shape: const RoundedRectangleBorder(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                actionTile(
                  key: const ValueKey('subtitle_select_tile'),
                  enabled: selectionEnabled,
                  icon: Icons.subtitles_rounded,
                  title: i18n.tr('subtitle_select'),
                  trailingOverride: _subtitleBusy ? busyIndicator : null,
                  onTap: () => _pickExistingSubtitle(subtitles),
                ),
                cardDivider(),
                actionTile(
                  key: const ValueKey('subtitle_import_tile'),
                  enabled: importEnabled,
                  icon: Icons.upload_file_rounded,
                  title: i18n.tr('import_subtitle'),
                  trailingOverride: _importingSubtitleFile
                      ? busyIndicator
                      : null,
                  onTap: () => _pickSubtitleFile(context, subtitles),
                ),
                cardDivider(),
                actionTile(
                  key: const ValueKey('subtitle_transcribe_tile'),
                  enabled: generateEnabled,
                  icon: Icons.graphic_eq_rounded,
                  title: i18n.tr('subtitle_transcribe_generate'),
                  trailingOverride: _checkingModelKey == 'transcribe'
                      ? busyIndicator
                      : null,
                  onTap: () => _transcribeAudio(subtitles),
                ),
                cardDivider(),
                actionTile(
                  key: const ValueKey('subtitle_script_tile'),
                  enabled: generateEnabled,
                  icon: Icons.auto_awesome_rounded,
                  title: i18n.tr('subtitle_script_generate'),
                  trailingOverride: _checkingModelKey == 'script'
                      ? busyIndicator
                      : null,
                  onTap: _pickScriptFile,
                ),
                cardDivider(),
                actionTile(
                  key: const ValueKey('subtitle_translate_tile'),
                  enabled: translateEnabled,
                  icon: Icons.translate_rounded,
                  title: i18n.tr('subtitle_translate'),
                  onTap: _translateSubtitle,
                ),
                if (subtitles.batchProgress != null ||
                    _hasMultipleWorkAudioTracks()) ...[
                  cardDivider(),
                  actionTile(
                    key: const ValueKey('subtitle_batch_work_tile'),
                    enabled: generateEnabled && !subtitles.isBatchRunning,
                    icon: Icons.queue_music_rounded,
                    title: i18n.tr('subtitle_batch_work_title'),
                    subtitle: subtitles.batchProgress == null
                        ? null
                        : Text(
                            subtitles.batchProgress!.active
                                ? i18n.tr('subtitle_batch_progress', {
                                    'done':
                                        '${subtitles.batchProgress!.completed}',
                                    'total':
                                        '${subtitles.batchProgress!.total}',
                                  })
                                : i18n.tr('subtitle_batch_done', {
                                    'ok':
                                        '${subtitles.batchProgress!.succeeded}',
                                    'skip':
                                        '${subtitles.batchProgress!.skipped}',
                                    'fail':
                                        '${subtitles.batchProgress!.failed}',
                                  }),
                          ),
                    trailingOverride: subtitles.isBatchRunning
                        ? IconButton(
                            style: appCompactIconButtonStyle(
                              size: AppControlMetrics.compactIconButtonSize,
                              platform: theme.platform,
                            ),
                            tooltip: i18n.tr('subtitle_cancel_task'),
                            icon: const Icon(Icons.stop_circle_outlined),
                            onPressed: subtitles.cancelBatchGeneration,
                          )
                        : (_checkingModelKey == 'batch_work'
                              ? busyIndicator
                              : null),
                    onTap: () => _startBatchWorkSubtitles(subtitles),
                  ),
                ],
                if (generationJob != null) ...[
                  cardDivider(),
                  actionTile(
                    enabled: true,
                    key: const ValueKey('subtitle_generation_status_tile'),
                    icon: Icons.pending_actions_rounded,
                    title: i18n.tr('subtitle_generation_status'),
                    subtitle: Text(switch (generationJob.status) {
                      SubtitleGenerationStatus.completed => i18n.tr(
                        'subtitle_generation_ready',
                      ),
                      SubtitleGenerationStatus.noMatch => i18n.tr(
                        generationJob.kind == SubtitleDraftKind.transcription
                            ? 'subtitle_no_speech_detected'
                            : 'subtitle_no_reliable_match',
                      ),
                      SubtitleGenerationStatus.cancelled => i18n.tr(
                        'subtitle_task_cancelled',
                      ),
                      SubtitleGenerationStatus.failed => i18n.tr(
                        'subtitle_task_failed',
                      ),
                      SubtitleGenerationStatus.running =>
                        generationJob.progress?.message.isNotEmpty == true
                            ? generationJob.progress!.message
                            : i18n.tr('subtitle_generating'),
                    }),
                    trailingOverride:
                        generationJob.status == SubtitleGenerationStatus.running
                        ? busyIndicator
                        : null,
                    onTap: () => _showGeneration(subtitles),
                  ),
                ],
              ],
            ),
          ),
        );
        final menu = SafeArea(
          top: false,
          child: buildMenu(
            header: buildHeader(selectingScript: false),
            body: SingleChildScrollView(
              padding: AppBottomSheet.horizontalPadding,
              // Keep tile backgrounds and feedback inside the scroll viewport.
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Switches Card
                    Theme(
                      data: AppEntryInkWell.entryTheme(context),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          menuCard(
                            Column(
                              children: [
                                switchTile(
                                  borderRadius: BorderRadius.vertical(
                                    top: Radius.circular(cardRadius),
                                  ),
                                  icon: showSubtitles
                                      ? Icons.subtitles_rounded
                                      : Icons.subtitles_off_rounded,
                                  title: i18n.tr('turn_on_subtitle'),
                                  value: showSubtitles,
                                  onToggle: () => ref
                                      .read(subtitleSettingsProvider.notifier)
                                      .toggleShowSubtitles(widget.session.id),
                                ),
                                cardDivider(),
                                switchTile(
                                  borderRadius: BorderRadius.vertical(
                                    bottom: Radius.circular(cardRadius),
                                  ),
                                  icon: globalSubtitles
                                      ? Icons.layers_rounded
                                      : Icons.layers_clear_rounded,
                                  title: i18n.tr('subtitle_global_display'),
                                  value: globalSubtitles,
                                  onToggle: () =>
                                      widget.onToggleGlobalSubtitle?.call(),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),

                          SegmentedButton<SubtitleDisplayMode>(
                            key: const ValueKey(
                              'subtitle_display_mode_segmented',
                            ),
                            showSelectedIcon: false,
                            emptySelectionAllowed:
                                availableDisplayModes.isEmpty,
                            style: appSegmentedButtonStyle(
                              tokens: AppDesignTokens.of(context),
                              colorScheme: cs,
                              platform: theme.platform,
                              style: ButtonStyle(
                                foregroundColor:
                                    WidgetStateProperty.resolveWith(
                                      (states) =>
                                          states.contains(WidgetState.disabled)
                                          ? disabledColor
                                          : null,
                                    ),
                                shape: WidgetStatePropertyAll(
                                  RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      cardRadius,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            segments: [
                              for (final mode in SubtitleDisplayMode.values)
                                ButtonSegment(
                                  value: mode,
                                  enabled: availableDisplayModes.contains(mode),
                                  label: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      i18n.tr(switch (mode) {
                                        SubtitleDisplayMode.bilingual =>
                                          'subtitle_mode_bilingual',
                                        SubtitleDisplayMode.originalOnly =>
                                          'subtitle_mode_original',
                                        SubtitleDisplayMode.translationOnly =>
                                          'subtitle_mode_translation',
                                      }),
                                    ),
                                  ),
                                ),
                            ],
                            selected: selectedModes,
                            onSelectionChanged: availableDisplayModes.isEmpty
                                ? null
                                : (modes) {
                                    if (availableDisplayModes.length == 1) {
                                      return;
                                    }
                                    ref
                                        .read(subtitleSettingsProvider.notifier)
                                        .setDisplayMode(modes.single);
                                  },
                          ),
                          const SizedBox(height: 12),
                          importCard,
                          const SizedBox(height: 12),

                          menuCard(
                            ListTileTheme.merge(
                              shape: const RoundedRectangleBorder(),
                              child: actionTile(
                                key: const ValueKey('subtitle_edit_tile'),
                                enabled: canEditSubtitle,
                                icon: Icons.edit_note_rounded,
                                title: i18n.tr('subtitle_edit'),
                                onTap: () => Navigator.of(context).push(
                                  buildAppPageRoute<void>(
                                    context: context,
                                    child: SubtitleEditorPage(
                                      trackPath: trackPath,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Subtitle Sync Controls Card
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      decoration: cardDecoration,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.more_time_rounded,
                                    size: 20,
                                    color: !hasSubtitle
                                        ? cs.onSurface.withValues(alpha: 0.38)
                                        : cs.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      i18n.tr('subtitle_sync'),
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                            color: !hasSubtitle
                                                ? cs.onSurface.withValues(
                                                    alpha: 0.38,
                                                  )
                                                : null,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.xs,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: (!hasSubtitle || isOffsetZero)
                                      ? cs.surfaceContainerHighest
                                      : cs.primaryContainer,
                                  borderRadius: BorderRadius.circular(
                                    tokens.badgeRadius,
                                  ),
                                ),
                                child: Text(
                                  i18n.tr('subtitle_offset_current', {
                                    'offset': _formatOffset(activeOffset),
                                  }),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                    color: !hasSubtitle
                                        ? cs.onSurface.withValues(alpha: 0.38)
                                        : (isOffsetZero
                                              ? cs.onSurfaceVariant
                                              : cs.onPrimaryContainer),
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: AppSpacing.sm),

                          Row(
                            children: [
                              offsetButton('-0.5s', -500),
                              const SizedBox(width: AppSpacing.tight),
                              offsetButton('-0.1s', -100),
                              const SizedBox(width: AppSpacing.tight),
                              Expanded(
                                flex: 5,
                                child: _SyncControlButton(
                                  label: i18n.tr('subtitle_reset'),
                                  isReset: true,
                                  onPressed: (!hasSubtitle || isOffsetZero)
                                      ? null
                                      : () => _resetOffset(subtitles),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.tight),
                              offsetButton('+0.1s', 100),
                              const SizedBox(width: AppSpacing.tight),
                              offsetButton('+0.5s', 500),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ).withWindowsSmoothScroll(),
          ),
        );
        final screenHeight = MediaQuery.sizeOf(context).height;
        final availableHeight =
            (screenHeight - MediaQuery.viewPaddingOf(context).vertical).clamp(
              0.0,
              screenHeight,
            );
        final effectiveSelectionHeight =
            !selectingFiles || _selectionMenuHeight == null
            ? null
            : availableHeight > 0
            ? _selectionMenuHeight!.clamp(0.0, availableHeight).toDouble()
            : _selectionMenuHeight;
        return PopScope(
          canPop: !selectingFiles,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && selectingFiles && !_subtitleBusy) {
              setState(() {
                _scriptFiles = null;
                _subtitleFiles = null;
              });
            }
          },
          child: SizedBox(
            key: _menuKey,
            height: effectiveSelectionHeight,
            child: AppMenuContentTransition(
              primary: menu,
              secondary: selectionContent,
            ),
          ),
        );
      },
    );
  }
}

class _SyncControlButton extends StatelessWidget {
  const _SyncControlButton({
    required this.label,
    required this.onPressed,
    this.isReset = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool isReset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final enabled = onPressed != null;
    final isAndroid = theme.platform == TargetPlatform.android;
    final tokens = AppDesignTokens.of(context);
    final style = appCompactOutlinedButtonStyle(
      context,
      minHeight: isAndroid ? 44 : AppControlMetrics.buttonHeight,
      padding: const EdgeInsets.all(AppSpacing.xs),
      tapTargetSize: isAndroid
          ? MaterialTapTargetSize.padded
          : MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.radiusSmall),
      ),
      side: BorderSide(
        color: enabled
            ? (isReset
                  ? cs.primary.withValues(
                      alpha: tokens.highContrast ? 1.0 : 0.6,
                    )
                  : appOverlayBorderColor(cs, tokens))
            : cs.outlineVariant.withValues(alpha: 0.2),
        width: isReset && enabled ? 1.0 : 0.8,
      ),
      backgroundColor: isReset && enabled
          ? cs.primaryContainer.withValues(
              alpha: tokens.highContrast ? 1.0 : 0.72,
            )
          : Colors.transparent,
      foregroundColor: enabled
          ? (isReset ? cs.onPrimaryContainer : cs.onSurface)
          : cs.onSurface.withValues(alpha: 0.38),
    );

    return AppPillButton.outlined(
      style: style,
      onPressed: onPressed,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          style: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 12,
            leadingDistribution: TextLeadingDistribution.even,
            fontWeight: isReset ? FontWeight.bold : FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
