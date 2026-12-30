import '../../../../app/presentation/item_actions.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/widgets/app_buttons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/theme/app_design_tokens.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/media/path_matcher.dart';
import '../../../../core/media/subtitle_parser.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_edit_panel.dart';
import '../../../../core/widgets/app_entry_ink_well.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/mobile_overlay_inset.dart';
import '../../../../core/widgets/page_header_inset.dart';
import '../../../../core/widgets/swipe_reveal_card.dart';
import '../../../../core/widgets/top_page_header.dart';
import '../../../../core/widgets/windows_smooth_scroll_controller.dart';
import '../../application/playback_session.dart';
import '../../application/playback_subtitle_service.dart';
import '../playback_providers.dart';
import '../../../../core/widgets/unified_popup_menu.dart';

typedef _SubtitleHistoryEntry = ({
  List<SubtitleCue> cues,
  bool dirty,
  bool resetOffset,
});

class SubtitleEditorPage extends ConsumerStatefulWidget {
  const SubtitleEditorPage({super.key, required String this.trackPath})
    : subtitlePath = null,
      subtitleFileName = null,
      subtitleFallbackUrls = const [],
      subtitleGroupKey = null,
      title = null,
      readOnly = false,
      onSaved = null;

  const SubtitleEditorPage.forFile({
    super.key,
    required String this.subtitlePath,
    this.subtitleFileName,
    this.subtitleFallbackUrls = const [],
    this.subtitleGroupKey,
    this.title,
    this.readOnly = false,
    this.onSaved,
  }) : trackPath = null;

  final String? trackPath;
  final String? subtitlePath;
  final String? subtitleFileName;
  final List<String> subtitleFallbackUrls;
  final String? subtitleGroupKey;
  final String? title;
  final bool readOnly;
  final VoidCallback? onSaved;

  bool get isFileMode => subtitlePath != null;

  @override
  ConsumerState<SubtitleEditorPage> createState() => _SubtitleEditorPageState();
}

class _InlineCueEdit {
  _InlineCueEdit(this.index, this.initial, {this.focusSource = false}) {
    final original = initial.originalText;
    if (original != null &&
        (initial.text == original || initial.text.startsWith('$original\n'))) {
      source = original;
      text = initial.text == original
          ? ''
          : initial.text.substring(original.length + 1);
    } else {
      text = initial.text;
    }
  }

  final int index;
  final SubtitleCue initial;
  final bool focusSource;
  String? source;
  late String text;
  bool recorded = false;
}

class _SubtitleEditorPageState extends ConsumerState<SubtitleEditorPage> {
  static final RegExp _lineBreakPattern = RegExp(r'\r?\n');
  static final RegExp _fullTimePattern = RegExp(
    r'^(\d+):(\d{1,2}):(\d{2})(?:[.,](\d{1,3}))?$',
  );
  static final RegExp _shortTimePattern = RegExp(
    r'^(\d+):(\d{2})(?:[.,](\d{1,3}))?$',
  );

  static const int _maxHistoryDepth = 30;

  final _inlineFocus = FocusNode();
  final ScrollController _scrollController = WindowsSmoothScrollController();
  final List<_SubtitleHistoryEntry> _undoStack = <_SubtitleHistoryEntry>[];
  final List<_SubtitleHistoryEntry> _redoStack = <_SubtitleHistoryEntry>[];
  final GlobalKey _scrollTargetKey = GlobalKey();
  int? _scrollTargetIndex;
  int _scrollSearchGeneration = 0;
  SubtitleTrack? _sourceTrack;
  List<SubtitleCue>? _cues;
  _InlineCueEdit? _editing;
  bool _saving = false;
  bool _dirty = false;
  bool _pendingResetOffset = false;
  bool _cuesValid = false;
  bool _hasSameTiming = false;
  bool _confirmingExit = false;
  bool _highlightInvalid = false;
  // Ignore dialogs opened before a save, including results after it completes.
  int _saveGeneration = 0;
  int _editGeneration = 0;
  int _undoGeneration = 0;
  String? _errorKey;

  bool get _isEditable => !widget.readOnly;
  bool get _canSave => _isEditable && _dirty && !_saving && _cuesValid;
  bool get _canUndo =>
      _isEditable && !_saving && _cues != null && _undoStack.isNotEmpty;
  bool get _canRedo =>
      _isEditable && !_saving && _cues != null && _redoStack.isNotEmpty;

  int? _firstInvalidCueIndex() {
    final cues = _cues;
    if (cues == null) return null;
    for (var index = 0; index < cues.length; index++) {
      if (_isCueInvalidAt(cues, index)) {
        return index;
      }
    }
    return null;
  }

  bool _isCueInvalidAt(List<SubtitleCue> cues, int index) {
    final cue = cues[index];
    return _needsText(cue) ||
        cue.start < Duration.zero ||
        cue.end <= cue.start ||
        (!_hasSameTiming && index > 0 && cue.start < cues[index - 1].end);
  }

  void _recomputeCuesValid() {
    final cues = _cues;
    if (cues == null) {
      _hasSameTiming = false;
      _cuesValid = false;
      return;
    }
    _hasSameTiming = _sourceTrack?.hasSameCueTimings(cues) ?? false;
    _cuesValid = _firstInvalidCueIndex() == null;
    if (_cuesValid) {
      _highlightInvalid = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _inlineFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final subtitles = ref.read(playbackSubtitleServiceProvider);
      final SubtitleTrack? track;
      if (widget.isFileMode) {
        track = await subtitles.loadSubtitleFileForEditing(
          widget.subtitlePath!,
          fileName: widget.subtitleFileName,
          fallbackUrls: widget.subtitleFallbackUrls,
        );
      } else {
        track = await subtitles.loadForEditing(widget.trackPath!);
      }
      if (!mounted) return;
      if (widget.isFileMode && track == null) {
        setState(() => _errorKey = 'subtitle_load_failed');
        return;
      }
      setState(() => _setSourceTrack(track));
    } catch (_) {
      if (mounted) setState(() => _errorKey = 'subtitle_load_failed');
    }
  }

  void _setSourceTrack(SubtitleTrack? track) {
    _editing = null;
    _sourceTrack = track;
    _cues = track?.cues ?? <SubtitleCue>[];
    _hasSameTiming = track != null;
    // A pristine draft cannot be saved. Validate once it is edited.
    _cuesValid = false;
    _highlightInvalid = false;
    _pendingResetOffset = false;
    _undoStack.clear();
    _redoStack.clear();
  }

  void _pushUndoSnapshot() {
    final cues = _cues;
    if (cues == null) return;
    _undoStack.add((
      cues: List<SubtitleCue>.unmodifiable(cues),
      dirty: _dirty,
      resetOffset: _pendingResetOffset,
    ));
    if (_undoStack.length > _maxHistoryDepth) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
  }

  void _undo() {
    if (!_canUndo) return;
    final currentCues = _cues!;
    final previous = _undoStack.removeLast();
    _redoStack.add((
      cues: List<SubtitleCue>.unmodifiable(currentCues),
      dirty: _dirty,
      resetOffset: _pendingResetOffset,
    ));
    if (_redoStack.length > _maxHistoryDepth) {
      _redoStack.removeAt(0);
    }
    setState(() {
      _editing = null;
      _cues = List<SubtitleCue>.of(previous.cues);
      _dirty = previous.dirty;
      _pendingResetOffset = previous.resetOffset;
      _editGeneration++;
      _undoGeneration++;
      _recomputeCuesValid();
    });
  }

  void _redo() {
    if (!_canRedo) return;
    final currentCues = _cues!;
    final next = _redoStack.removeLast();
    _undoStack.add((
      cues: List<SubtitleCue>.unmodifiable(currentCues),
      dirty: _dirty,
      resetOffset: _pendingResetOffset,
    ));
    if (_undoStack.length > _maxHistoryDepth) {
      _undoStack.removeAt(0);
    }
    setState(() {
      _editing = null;
      _cues = List<SubtitleCue>.of(next.cues);
      _dirty = next.dirty;
      _pendingResetOffset = next.resetOffset;
      _editGeneration++;
      _recomputeCuesValid();
    });
  }

  Duration? _currentTrackPlaybackPosition() {
    final trackPath = widget.trackPath;
    if (trackPath == null) return null;
    try {
      final playback = ref.read(playbackFacadeProvider);
      PlaybackSession? matched;
      for (final session in playback.sessions.values) {
        if (PathMatcher.equalsNormalized(
          session.currentTrackPath,
          trackPath,
        )) {
          if (session.effectivePlaying) return session.position;
          matched ??= session;
        }
      }
      return matched?.position;
    } catch (_) {
      // Standalone tests may mount SubtitleEditorPage without PlaybackFacade.
      return null;
    }
  }

  void _applyPermanentOffset(Duration delta, {bool resetOffsetOnSave = false}) {
    if (_saving || delta == Duration.zero) return;
    final cues = _cues;
    if (cues == null || cues.isEmpty) return;
    _editCues((list) {
      if (resetOffsetOnSave) {
        _pendingResetOffset = true;
      }
      var minStart = Duration.zero;
      for (var i = 0; i < list.length; i++) {
        final cue = list[i];
        var nextStart = cue.start + delta;
        var nextEnd = cue.end + delta;
        if (nextStart < minStart) nextStart = minStart;
        if (nextEnd <= nextStart) {
          nextEnd = nextStart + const Duration(milliseconds: 200);
        }
        minStart = nextEnd;
        list[i] = SubtitleCue(
          start: nextStart,
          end: nextEnd,
          text: cue.text,
          originalText: cue.originalText,
          assSourceLine: cue.assSourceLine,
        );
      }
    });
  }

  Future<void> _bakeCurrentTrackOffset() async {
    final trackPath = widget.trackPath;
    if (_saving || !_isEditable || trackPath == null) return;
    final subtitles = ref.read(playbackSubtitleServiceProvider);
    final currentOffset = subtitles.getOffset(trackPath);
    if (currentOffset == Duration.zero) return;
    _applyPermanentOffset(currentOffset, resetOffsetOnSave: true);
    if (!mounted) return;
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr('subtitle_offset_baked'),
      tone: AppFeedbackTone.success,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  void _mergeCueWithNext(int index, SubtitleCue cue) {
    if (_saving) return;
    final currentIndex = _resolveCueIndex(index, cue);
    if (currentIndex < 0 ||
        _cues == null ||
        currentIndex + 1 >= _cues!.length) {
      return;
    }
    _editCues((list) {
      final first = list[currentIndex];
      final second = list[currentIndex + 1];
      final firstLines = first.displayLines;
      final secondLines = second.displayLines;
      final isBilingual =
          first.originalText != null || second.originalText != null;
      final String mergedText;
      final String? mergedOriginal;
      if (isBilingual) {
        final orig = [
          (first.originalText ?? first.text).trim(),
          (second.originalText ?? second.text).trim(),
        ].where((s) => s.isNotEmpty).join(' ');
        final trans = [
          firstLines.primary.trim(),
          secondLines.primary.trim(),
        ].where((s) => s.isNotEmpty).join(' ');
        mergedOriginal = orig;
        mergedText = trans.isEmpty || trans == orig ? orig : '$orig\n$trans';
      } else {
        mergedOriginal = null;
        mergedText = [
          first.text.trim(),
          second.text.trim(),
        ].where((s) => s.isNotEmpty).join(' ');
      }
      list[currentIndex] = SubtitleCue(
        start: first.start,
        end: second.end > first.end ? second.end : first.end,
        text: mergedText,
        originalText: mergedOriginal,
      );
      list.removeAt(currentIndex + 1);
    });
  }

  void _splitCue(int index, SubtitleCue cue) {
    if (_saving) return;
    final currentIndex = _resolveCueIndex(index, cue);
    if (currentIndex < 0 || _cues == null) return;
    final current = _cues![currentIndex];
    final durationMs =
        current.end.inMilliseconds - current.start.inMilliseconds;
    if (durationMs < 200) return;
    final mid = Duration(
      milliseconds: current.start.inMilliseconds + durationMs ~/ 2,
    );
    (String, String)? splitText(String raw) {
      final chars = raw.trim().characters;
      if (chars.length < 2) return null;
      final half = chars.length ~/ 2;
      final first = chars.take(half).string.trim();
      final second = chars.skip(half).string.trim();
      if (first.isEmpty || second.isEmpty) return null;
      return (first, second);
    }

    final isBilingual = current.originalText != null;
    if (isBilingual) {
      final origSplit = splitText(current.originalText!);
      final transSplit = splitText(current.displayLines.primary);
      if (origSplit == null && transSplit == null) return;
      final (origA, origB) =
          origSplit ??
          (current.originalText!.trim(), current.originalText!.trim());
      final (transA, transB) =
          transSplit ??
          (
            current.displayLines.primary.trim(),
            current.displayLines.primary.trim(),
          );
      _editCues((list) {
        list[currentIndex] = SubtitleCue(
          start: current.start,
          end: mid,
          text: '$origA\n$transA',
          originalText: origA,
        );
        list.insert(
          currentIndex + 1,
          SubtitleCue(
            start: mid,
            end: current.end,
            text: '$origB\n$transB',
            originalText: origB,
          ),
        );
      });
    } else {
      final split = splitText(current.text);
      if (split == null) return;
      final (a, b) = split;
      _editCues((list) {
        list[currentIndex] = SubtitleCue(
          start: current.start,
          end: mid,
          text: a,
        );
        list.insert(
          currentIndex + 1,
          SubtitleCue(start: mid, end: current.end, text: b),
        );
      });
    }
  }

  Future<void> _auditionCue(SubtitleCue cue) async {
    final trackPath = widget.trackPath;
    if (trackPath == null) return;
    try {
      final playback = ref.read(playbackFacadeProvider);
      for (final session in playback.sessions.values) {
        if (PathMatcher.equalsNormalized(
          session.currentTrackPath,
          trackPath,
        )) {
          await playback.seekSession(session.id, cue.start);
          if (!session.effectivePlaying) {
            await playback.resumeSession(session.id);
          }
          return;
        }
      }
    } catch (_) {
      // Standalone tests may mount without PlaybackFacade.
    }
  }

  Future<void> _copyCueText(SubtitleCue cue) async {
    final text = cue.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    showAppSnackBar(
      context,
      ref.read(appLanguageProviderInstanceProvider).tr('copied'),
      icon: Icons.content_copy_rounded,
    );
  }

  List<SubtitleCue> _mutableCues() {
    final cues = _cues!;
    return identical(cues, _sourceTrack?.cues) ? _cues = cues.toList() : cues;
  }

  int _resolveCueIndex(int index, SubtitleCue cue) {
    final cues = _cues;
    if (cues == null) return -1;
    if (index >= 0 && index < cues.length && identical(cues[index], cue)) {
      return index;
    }
    return cues.indexOf(cue);
  }

  void _editCues(void Function(List<SubtitleCue>) edit) {
    setState(() {
      _editing = null;
      _pushUndoSnapshot();
      edit(_mutableCues());
      _editGeneration++;
      _dirty = true;
      _recomputeCuesValid();
    });
  }

  bool _needsText(SubtitleCue cue) =>
      cue.text.trim().isEmpty || cue.originalText == '';

  void _updateText(_InlineCueEdit edit) {
    if (!identical(edit, _editing) || _saving) return;
    String normalizeLines(String value) => value
        .split(_lineBreakPattern)
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');

    final source = edit.source == null ? null : normalizeLines(edit.source!);
    final translation = source == null
        ? edit.text.trim()
        : normalizeLines(edit.text);
    final text = source == null
        ? translation
        : translation.isEmpty
        ? source
        : '$source\n$translation';
    final cue = _cues![edit.index];
    if (cue.text == text && cue.originalText == source) return;
    setState(() {
      if (edit.recorded &&
          text == edit.initial.text &&
          source == edit.initial.originalText) {
        _mutableCues()[edit.index] = edit.initial;
        _dirty = _undoStack.removeLast().dirty;
        edit.recorded = false;
        _editGeneration++;
        _recomputeCuesValid();
        return;
      }
      final firstChange = !edit.recorded;
      if (firstChange) {
        _pushUndoSnapshot();
        edit.recorded = true;
      }
      final next = SubtitleCue(
        start: cue.start,
        end: cue.end,
        text: text,
        originalText: source,
        assSourceLine: cue.assSourceLine,
      );
      _mutableCues()[edit.index] = next;
      _editGeneration++;
      _dirty = true;
      if (firstChange || _needsText(next) != _needsText(cue)) {
        _recomputeCuesValid();
      }
    });
  }

  Widget _inlineText(_InlineCueEdit edit) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final bilingual = edit.source != null;
    Widget field({required bool original}) {
      final label = original
          ? 'subtitle_original_text'
          : 'subtitle_translated_text';
      return TextFormField(
        key: bilingual ? ValueKey(label) : null,
        initialValue: original ? edit.source : edit.text,
        focusNode: original == (bilingual && edit.focusSource) ? _inlineFocus : null,
        contextMenuBuilder: buildAppEditableTextMenu,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        style: Theme.of(context).textTheme.bodyMedium,
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          contentPadding: EdgeInsets.zero,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          labelText: bilingual ? i18n.tr(label) : null,
          hintText: bilingual ? null : i18n.tr('subtitle_new_text'),
        ),
        onChanged: (value) {
          if (original) {
            edit.source = value;
          } else {
            edit.text = value;
          }
          _updateText(edit);
        },
      );
    }

    return TextFieldTapRegion(
      key: ValueKey('subtitle_text_${edit.index}'),
      onTapUpOutside: (_) {
        if (mounted && identical(_editing, edit)) {
          setState(() => _editing = null);
        }
      },
      child: Padding(
        padding: AppControlMetrics.cardContentPadding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            field(original: false),
            if (bilingual) ...[
              const SizedBox(height: AppSpacing.sm),
              field(original: true),
            ],
          ],
        ),
      ),
    );
  }

  (Duration, Duration) _suggestedRangeForIndex(int index) {
    final cues = _cues!;
    final previousEnd = index == 0 ? Duration.zero : cues[index - 1].end;
    final nextCue = index + 1 < cues.length ? cues[index + 1] : null;
    final start = previousEnd < Duration.zero ? Duration.zero : previousEnd;
    var end = start + const Duration(seconds: 2);
    if (nextCue != null && nextCue.start > start && nextCue.start < end) {
      end = nextCue.start;
    } else if (nextCue != null && nextCue.end > start && nextCue.end <= end) {
      final clampedMs = nextCue.end.inMilliseconds - 1;
      if (clampedMs > start.inMilliseconds) {
        end = Duration(milliseconds: clampedMs);
      }
    }
    return (start, end);
  }

  Future<void> _editTime(int index, SubtitleCue cue) async {
    if (_saving) return;
    final resolvedIndex = _resolveCueIndex(index, cue);
    if (resolvedIndex < 0) return;
    if (_editing != null) setState(() => _editing = null);
    final generation = _saveGeneration;
    final (startTime, endTime) = cue.end > cue.start
        ? (cue.start, cue.end)
        : _suggestedRangeForIndex(resolvedIndex);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final header = AppEditPanelHeader(
      title: i18n.tr('subtitle_edit_time'),
      icon: Icons.schedule_rounded,
    );
    final next = await showAppInputPanel<(Duration, Duration)>(
      context: context,
      header: header,
      builder: (panelContext, height) => _SubtitleTimeEditForm(
        height: height,
        header: header,
        initialStart: startTime,
        initialEnd: endTime,
        startLabel: i18n.tr('subtitle_start_time'),
        endLabel: i18n.tr('subtitle_end_time'),
        formatHint: i18n.tr('subtitle_time_format_hint'),
        useCurrentTimeLabel: i18n.tr('subtitle_use_current_time'),
        invalidFormatError: i18n.tr('subtitle_invalid_format'),
        overlapError: i18n.tr('subtitle_overlap_error'),
        cancelLabel: i18n.tr('cancel'),
        submitLabel: i18n.tr('save'),
        readCurrentPosition: _currentTrackPlaybackPosition,
        validateRange: (start, end) {
          final activeIndex = _resolveCueIndex(resolvedIndex, cue);
          if (_saving ||
              generation != _saveGeneration ||
              activeIndex != resolvedIndex) {
            return (
              startError: null,
              endError: null,
              valid: false,
              stale: true,
            );
          }
          final previousEnd = activeIndex == 0
              ? Duration.zero
              : _cues![activeIndex - 1].end;
          final nextCue = activeIndex + 1 < _cues!.length
              ? _cues![activeIndex + 1]
              : null;
          final nextEnd = nextCue != null && nextCue.end > nextCue.start
              ? nextCue.end
              : null;
          String? startErr;
          String? endErr;
          if (start < previousEnd) {
            startErr = i18n.tr('subtitle_overlap_error');
          }
          if (end <= start || (nextEnd != null && end >= nextEnd)) {
            endErr = i18n.tr('subtitle_overlap_error');
          }
          return (
            startError: startErr,
            endError: endErr,
            valid: startErr == null && endErr == null,
            stale: false,
          );
        },
        onCancel: () => Navigator.pop(panelContext),
        onSubmit: (start, end) => Navigator.pop(panelContext, (start, end)),
      ),
    );
    if (!mounted ||
        _saving ||
        generation != _saveGeneration ||
        next == null ||
        (next.$1 == cue.start && next.$2 == cue.end)) {
      return;
    }
    final currentIndex = _resolveCueIndex(resolvedIndex, cue);
    if (currentIndex < 0) return;
    _editCues((cues) {
      cues[currentIndex] = SubtitleCue(
        start: next.$1,
        end: next.$2,
        text: cue.text,
        originalText: cue.originalText,
        assSourceLine: cue.assSourceLine,
      );
      if (currentIndex + 1 < cues.length) {
        final nextCue = cues[currentIndex + 1];
        if (nextCue.start < next.$2 && nextCue.end > next.$2) {
          cues[currentIndex + 1] = SubtitleCue(
            start: next.$2,
            end: nextCue.end,
            text: nextCue.text,
            originalText: nextCue.originalText,
            assSourceLine: nextCue.assSourceLine,
          );
        }
      }
    });
  }

  void _insertCueAt(int insertIndex) {
    if (_saving || _cues == null) return;
    final clampedIndex = insertIndex.clamp(0, _cues!.length);
    final anchor = clampedIndex == 0
        ? Duration.zero
        : _cues![clampedIndex - 1].end;
    _editCues((cues) {
      cues.insert(
        clampedIndex,
        SubtitleCue(start: anchor, end: anchor, text: ''),
      );
    });
  }

  void _insertRelative(int index, SubtitleCue cue, {required bool after}) {
    if (_saving) return;
    final resolvedIndex = _resolveCueIndex(index, cue);
    if (resolvedIndex < 0) return;
    _insertCueAt(after ? resolvedIndex + 1 : resolvedIndex);
  }

  void _appendCue() {
    if (_saving || _cues == null) return;
    final targetIndex = _cues!.length;
    _insertCueAt(targetIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollToOffset(_scrollController.position.maxScrollExtent);
    });
  }

  void _scrollToOffset(double offset) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(offset);
    } else {
      _scrollController.animateTo(
        offset,
        duration: kAppMotionFast,
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _deleteCue(int index, SubtitleCue cue) {
    if (_saving) return;
    final resolvedIndex = _resolveCueIndex(index, cue);
    if (resolvedIndex < 0) return;
    final deleteSaveGen = _saveGeneration;
    final deleteUndoGen = _undoGeneration;
    late final int deleteEditGen;
    setState(() {
      _editing = null;
      _pushUndoSnapshot();
      if (_cues!.length == 1) {
        // The outgoing list can still build its final row while fading.
        _cues = [];
      } else {
        _mutableCues().removeAt(resolvedIndex);
      }
      deleteEditGen = ++_editGeneration;
      _dirty = true;
      _recomputeCuesValid();
    });
    var undoHandled = false;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('subtitle_cue_deleted'),
      isUndoAction: true,
      actionLabel: i18n.tr('undo'),
      onAction: () {
        if (undoHandled || !mounted || _saving || _cues == null) return;
        undoHandled = true;
        if (_saveGeneration != deleteSaveGen ||
            _undoGeneration != deleteUndoGen) {
          return;
        }
        if (_editGeneration == deleteEditGen && _canUndo) {
          _undo();
          return;
        }
        // If the deleted cue instance was already restored, do not duplicate it.
        if (_cues!.any((existing) => identical(existing, cue))) return;
        _editCues((cues) {
          final restoreIndex = resolvedIndex.clamp(0, cues.length);
          cues.insert(
            restoreIndex,
            SubtitleCue(
              start: cue.start,
              end: cue.end,
              text: cue.text,
              originalText: cue.originalText,
              assSourceLine: cue.assSourceLine,
            ),
          );
        });
      },
    );
  }

  double _estimateCueHeight(List<SubtitleCue> cues, int index) {
    final (:primary, :original) = cues[index].displayLines;
    final textLines = math.max(
      1,
      primary
          .split(_lineBreakPattern)
          .fold<int>(
            0,
            (sum, line) => sum + math.max(1, (line.length / 26).ceil()),
          ),
    );
    var height = 44.0 + textLines * 20.0;
    if (original != null) {
      final originalLines = math.max(
        1,
        original
            .split(_lineBreakPattern)
            .fold<int>(
              0,
              (sum, line) => sum + math.max(1, (line.length / 28).ceil()),
            ),
      );
      height += 4.0 + originalLines * 18.0;
    }
    if (_isCueInvalidAt(cues, index)) {
      height += 26.0;
    }
    return height + 8.0;
  }

  void _scrollToFirstInvalidCue() {
    final invalidIndex = _firstInvalidCueIndex();
    if (invalidIndex == null) return;
    final searchGen = ++_scrollSearchGeneration;
    setState(() {
      _highlightInvalid = true;
      _scrollTargetIndex = invalidIndex;
    });
    final cues = _cues;
    if (_scrollController.hasClients && cues != null && cues.isNotEmpty) {
      final targetContext = _scrollTargetKey.currentContext;
      if (targetContext != null) {
        Scrollable.ensureVisible(
          targetContext,
          alignment: 0.35,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppMotionFast,
          curve: Curves.easeOutCubic,
        );
      } else {
        var prefixHeight = 0.0;
        var totalHeight = 0.0;
        for (var i = 0; i < cues.length; i++) {
          final h = _estimateCueHeight(cues, i);
          if (i < invalidIndex) prefixHeight += h;
          totalHeight += h;
        }
        final position = _scrollController.position;
        final maxExtent = position.maxScrollExtent;
        final estimatedOffset = totalHeight <= 0
            ? 0.0
            : ((prefixHeight / totalHeight) *
                          (maxExtent + position.viewportDimension) -
                      position.viewportDimension * 0.35)
                  .clamp(0.0, maxExtent);
        _scrollToOffset(estimatedOffset);
        _refineScrollToTarget(invalidIndex, searchGen, attemptsLeft: 3);
      }
    }
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    showAppSnackBar(
      context,
      i18n.tr('subtitle_complete_cue'),
      tone: AppFeedbackTone.warning,
      icon: Icons.error_outline_rounded,
    );
  }

  void _refineScrollToTarget(
    int targetIndex,
    int generation, {
    required int attemptsLeft,
  }) {
    if (attemptsLeft <= 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _scrollSearchGeneration ||
          _scrollTargetIndex != targetIndex ||
          !_scrollController.hasClients) {
        return;
      }
      final targetContext = _scrollTargetKey.currentContext;
      if (targetContext != null) {
        Scrollable.ensureVisible(
          targetContext,
          alignment: 0.35,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : kAppMotionFast,
          curve: Curves.easeOutCubic,
        );
        return;
      }
      final cues = _cues;
      if (cues == null || targetIndex >= cues.length) return;
      final position = _scrollController.position;
      final step = position.viewportDimension * 0.65;
      final targetRatio = cues.length <= 1
          ? 0.0
          : targetIndex / (cues.length - 1);
      final currentRatio = position.maxScrollExtent <= 0
          ? 0.0
          : position.pixels / position.maxScrollExtent;
      final delta = targetRatio >= currentRatio ? step : -step;
      final nextOffset = (position.pixels + delta).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if ((nextOffset - position.pixels).abs() < 1.0) return;
      _scrollController.jumpTo(nextOffset);
      _refineScrollToTarget(
        targetIndex,
        generation,
        attemptsLeft: attemptsLeft - 1,
      );
    });
  }

  Future<bool> _save() async {
    if (!_canSave) return false;
    setState(() {
      _editing = null;
      _saving = true;
      _saveGeneration++;
    });
    try {
      final shouldResetOffset = _pendingResetOffset;
      final subtitles = ref.read(playbackSubtitleServiceProvider);
      final SubtitleTrack saved;
      if (widget.isFileMode) {
        final source = _sourceTrack;
        if (source == null) throw StateError('No subtitle file to edit');
        saved = await subtitles.saveEditedSubtitleFile(
          widget.subtitlePath!,
          List.of(_cues!),
          source: source,
          fileName: widget.subtitleFileName,
          groupKey: widget.subtitleGroupKey,
        );
      } else {
        final trackPath = widget.trackPath!;
        saved = await subtitles.saveEditedSubtitle(
          trackPath,
          List.of(_cues!),
          source: _sourceTrack,
        );
        if (shouldResetOffset) {
          await subtitles.setTrackOffset(trackPath, Duration.zero);
        }
      }
      widget.onSaved?.call();
      if (!mounted) return false;
      setState(() {
        _setSourceTrack(saved);
        _dirty = false;
        _editGeneration++;
      });
      showAppSnackBar(
        context,
        ref.read(appLanguageProviderInstanceProvider).tr('subtitle_saved'),
        tone: AppFeedbackTone.success,
        icon: Icons.check_circle_rounded,
      );
      return true;
    } catch (error) {
      if (mounted) {
        showAppSnackBar(
          context,
          ref
              .read(appLanguageProviderInstanceProvider)
              .tr(
                error is SubtitleSourceChanged
                    ? 'subtitle_source_changed'
                    : 'subtitle_save_failed',
              ),
          tone: AppFeedbackTone.warning,
          icon: Icons.error_outline_rounded,
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _requestExit() async {
    if (_saving || _confirmingExit) return;
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    _confirmingExit = true;
    try {
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      final save = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final theme = Theme.of(dialogContext);
          final cs = theme.colorScheme;
          return AppDialog(
            title: i18n.tr('subtitle_unsaved_title'),
            icon: Icons.warning_amber_rounded,
            scrollable: true,
            content: Text(
              i18n.tr('subtitle_unsaved_message'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
                height: 1.25,
              ),
            ),
            actions: AppDialogActions(
              children: [
                AppSecondaryButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  label: i18n.tr('cancel'),
                ),
                AppSecondaryButton(
                  isDestructive: true,
                  onPressed: () => Navigator.pop(dialogContext, false),
                  label: i18n.tr('discard_changes'),
                ),
                AppPrimaryButton(
                  onPressed: _canSave
                      ? () => Navigator.pop(dialogContext, true)
                      : null,
                  label: i18n.tr('save'),
                ),
              ],
            ),
          );
        },
      );
      if (!mounted || save == null) return;
      if (save && !await _save()) return;
      if (!mounted) return;
      setState(() => _dirty = false);
      // Let PopScope observe the clean draft before completing navigation.
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) Navigator.of(context).pop();
    } finally {
      _confirmingExit = false;
    }
  }

  static String _formatTime(Duration value) {
    final ms = value.inMilliseconds;
    return '${(ms ~/ 3600000).toString().padLeft(2, '0')}:${((ms ~/ 60000) % 60).toString().padLeft(2, '0')}:${((ms ~/ 1000) % 60).toString().padLeft(2, '0')}.${(ms % 1000).toString().padLeft(3, '0')}';
  }

  static int _parseFractionMillis(String? raw) {
    if (raw == null || raw.isEmpty) return 0;
    return int.parse(raw.padRight(3, '0'));
  }

  static Duration? _parseTime(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;
    final fullMatch = _fullTimePattern.firstMatch(trimmed);
    if (fullMatch != null) {
      final hours = int.parse(fullMatch[1]!);
      final minutes = int.parse(fullMatch[2]!);
      final seconds = int.parse(fullMatch[3]!);
      if (minutes > 59 || seconds > 59) return null;
      return Duration(
        hours: hours,
        minutes: minutes,
        seconds: seconds,
        milliseconds: _parseFractionMillis(fullMatch[4]),
      );
    }
    final shortMatch = _shortTimePattern.firstMatch(trimmed);
    if (shortMatch != null) {
      final minutes = int.parse(shortMatch[1]!);
      final seconds = int.parse(shortMatch[2]!);
      if (seconds > 59) return null;
      return Duration(
        minutes: minutes,
        seconds: seconds,
        milliseconds: _parseFractionMillis(shortMatch[3]),
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final cs = Theme.of(context).colorScheme;
    final tokens = AppDesignTokens.of(context);
    final locateInvalid = _dirty && !_cuesValid && !_saving;
    final safePadding = MediaQuery.paddingOf(context);
    final contentTopInset = AppPageHeaderMetrics.contentTopInset(context);
    final bottomInset = safePadding.bottom + MobileOverlayInset.of(context);
    final cues = _cues;
    final trackPath = widget.trackPath;
    final hasOffset =
        _isEditable &&
        trackPath != null &&
        cues != null &&
        cues.isNotEmpty &&
        ref.watch(playbackSubtitleServiceProvider).getOffset(trackPath) !=
            Duration.zero;
    Widget transitionChild(Widget child, {required bool interactive}) {
      return ExcludeFocus(
        key: child.key,
        excluding: !interactive,
        child: ExcludeSemantics(
          excluding: !interactive,
          child: IgnorePointer(ignoring: !interactive, child: child),
        ),
      );
    }

    Widget buildCue(BuildContext context, List<SubtitleCue> cues, int index) {
      final cue = cues[index];
      final lines = cue.displayLines;
      final needsText = _needsText(cue);
      final edit = _editing?.index == index ? _editing : null;
      void beginEditing({bool source = false}) {
        if (!_isEditable || _saving) return;
        final next = _InlineCueEdit(
          index,
          cue,
          focusSource: source || lines.original == null,
        );
        setState(() => _editing = next);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_editing, next)) _inlineFocus.requestFocus();
        });
      }

      final needsTime = cue.end <= cue.start;
      final hasOverlap =
          !_hasSameTiming && index > 0 && cue.start < cues[index - 1].end;
      final isInvalid =
          needsText || needsTime || cue.start < Duration.zero || hasOverlap;
      final showErrorHighlight = isInvalid && (_highlightInvalid || hasOverlap);
      void insertBelow() => _insertRelative(index, cue, after: true);
      void insertAbove() => _insertRelative(index, cue, after: false);
      void remove() => _deleteCue(index, cue);
      final radius = BorderRadius.circular(tokens.radiusCard);
      final timeRadius = BorderRadius.circular(tokens.radiusSmall);
      final textTheme = Theme.of(context).textTheme;
      final errorStyle = TextStyle(color: cs.error);
      final hintColor = showErrorHighlight ? cs.error : cs.onSurfaceVariant;
      final deleteLabel = i18n.tr('subtitle_delete_cue');
      final belowLabel = i18n.tr('subtitle_add_below');
      final aboveLabel = i18n.tr('subtitle_add_above');
      final surface = edit == null
          ? cs.surfaceContainerLow
          : Color.alphaBlend(appChipSelectedFill(cs), cs.surfaceContainerLow);
      final cardSurface = Material(
        key: ValueKey('subtitle_card_$index'),
        color: surface,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: showErrorHighlight
              ? BorderSide(color: cs.error.withValues(alpha: 0.75), width: 1.5)
              : BorderSide(
                  color: edit != null
                      ? cs.primary
                      : appOverlayBorderColor(cs, tokens),
                ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: edit != null
                      ? _inlineText(edit)
                      : AppEntryInkWell(
                          key: ValueKey('subtitle_text_$index'),
                          borderRadius: radius,
                          onTap: !_isEditable || _saving ? null : beginEditing,
                          child: Padding(
                            padding: AppControlMetrics.cardContentPadding,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  needsText
                                      ? i18n.tr('subtitle_new_text')
                                      : lines.primary,
                                  style: needsText
                                      ? TextStyle(color: hintColor)
                                      : null,
                                ),
                                if (lines.original case final original?) ...[
                                  const SizedBox(height: 4),
                                  AppEntryInkWell(
                                    borderRadius: radius,
                                    onTap: !_isEditable || _saving
                                        ? null
                                        : () => beginEditing(source: true),
                                    child: Text(
                                      original,
                                      style: textTheme.bodyMedium?.copyWith(
                                        fontSize:
                                            (textTheme.bodyMedium?.fontSize ??
                                                14) -
                                            1.5,
                                        color: cs.onSurface.withValues(
                                          alpha: 0.78,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.tight),
                  child: Material(
                    color: cs.surfaceContainerHighest,
                    shape: RoundedRectangleBorder(borderRadius: timeRadius),
                    clipBehavior: Clip.antiAlias,
                    child: AppEntryInkWell(
                      key: ValueKey('subtitle_time_$index'),
                      borderRadius: timeRadius,
                      onTap: (!_isEditable || _saving)
                          ? null
                          : () => _editTime(index, cue),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                          vertical: 8,
                        ),
                        child: DefaultTextStyle.merge(
                          style: textTheme.bodySmall!.copyWith(
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                          ),
                          child: needsTime
                              ? Text(
                                  i18n.tr('subtitle_new_time'),
                                  style: showErrorHighlight ? errorStyle : null,
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      _formatTime(cue.start),
                                      style: hasOverlap ? errorStyle : null,
                                    ),
                                    Text(_formatTime(cue.end)),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (needsText || needsTime || hasOverlap)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  0,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Text(
                  i18n.tr(
                    hasOverlap
                        ? 'subtitle_overlap_error'
                        : 'subtitle_complete_cue',
                  ),
                  style: textTheme.bodySmall?.copyWith(color: hintColor),
                ),
              ),
          ],
        ),
      );
      final Widget card = _isEditable
          ? SwipeRevealCard(
              key: ObjectKey(edit?.initial ?? cue),
              buildMenu: () => [
                if (trackPath != null)
                  UnifiedMenuEntry<VoidCallback>.action(
                    value: () => _auditionCue(cue),
                    icon: Icons.play_arrow_rounded,
                    label: i18n.tr('subtitle_audition_cue'),
                  ),
                if (index + 1 < cues.length)
                  UnifiedMenuEntry<VoidCallback>.action(
                    value: () => _mergeCueWithNext(index, cue),
                    icon: Icons.merge_type_rounded,
                    label: i18n.tr('subtitle_merge_next'),
                  ),
                if (cue.end.inMilliseconds - cue.start.inMilliseconds >= 200)
                  UnifiedMenuEntry<VoidCallback>.action(
                    value: () => _splitCue(index, cue),
                    icon: Icons.call_split_rounded,
                    label: i18n.tr('subtitle_split_cue'),
                  ),
                ...resolveItemActions(i18n, {
                  ItemAction.insertBelow: insertBelow,
                  ItemAction.insertAbove: insertAbove,
                  ItemAction.deleteCue: remove,
                }),
              ],
              enabled: !_saving,
              shape: RoundedRectangleBorder(borderRadius: radius),
              closedColor: surface,
              onRemove: remove,
              actionLabel: deleteLabel,
              removeTooltip: deleteLabel,
              onLeadingAction: insertBelow,
              leadingActionLabel: belowLabel,
              leadingActionTooltip: belowLabel,
              leadingActionIcon: Icons.add_rounded,
              onSecondaryLeadingAction: insertAbove,
              secondaryLeadingActionLabel: aboveLabel,
              secondaryLeadingActionTooltip: aboveLabel,
              secondaryLeadingActionIcon: Icons.playlist_add_rounded,
              child: cardSurface,
            )
          : UnifiedContextMenuRegion(
              key: ObjectKey(cue),
              enabled: cue.text.trim().isNotEmpty,
              shape: RoundedRectangleBorder(borderRadius: radius),
              openOnAndroidLongPress: true,
              buildEntries: () => [
                UnifiedMenuEntry<VoidCallback>.action(
                  value: () => _copyCueText(cue),
                  icon: Icons.content_copy_rounded,
                  label: i18n.tr('copy'),
                ),
              ],
              child: cardSurface,
            );
      return _scrollTargetIndex == index
          ? KeyedSubtree(key: _scrollTargetKey, child: card)
          : card;
    }

    final page = Scaffold(
      body: PageHeaderInset(
        topInset: contentTopInset,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final safeWidth = math.max(
              0.0,
              constraints.maxWidth - safePadding.left - safePadding.right,
            );
            final compactActions = safeWidth < (hasOffset ? 440 : 396);
            final extraGutter = math.max(
              0.0,
              (safeWidth - tokens.readableContentMaxWidth) / 2,
            );
            final contentLeft = safePadding.left + extraGutter + 16;
            final contentRight = safePadding.right + extraGutter + 16;
            final messagePadding = EdgeInsets.fromLTRB(
              contentLeft + 8,
              0,
              contentRight + 8,
              0,
            );
            return Stack(
              children: [
                Positioned.fill(
                  child: AppPageContentTransition.deferred(
                    backgroundColor: cs.surface,
                    isReady: _errorKey != null || cues != null,
                    placeholder: const SizedBox.shrink(),
                    builder: (context) => AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : kPlaceholderContentTransitionDuration,
                      switchInCurve: kAppFadeCurve,
                      switchOutCurve: kAppFadeCurve,
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.center,
                        children: [
                          for (final child in previous)
                            transitionChild(child, interactive: false),
                          if (current != null)
                            transitionChild(current, interactive: true),
                        ],
                      ),
                      child: _errorKey != null
                          ? Center(
                              key: ValueKey('error_$_errorKey'),
                              child: Padding(
                                padding: messagePadding,
                                child: Text(i18n.tr(_errorKey!)),
                              ),
                            )
                          : cues!.isEmpty
                          ? Center(
                              key: ValueKey('cues_empty_$_dirty'),
                              child: Padding(
                                padding: messagePadding,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      i18n.tr(
                                        _dirty
                                            ? 'subtitle_all_removed'
                                            : 'subtitle_no_content',
                                      ),
                                      textAlign: TextAlign.center,
                                    ),
                                    if (_isEditable) ...[
                                      const SizedBox(height: 16),
                                      AppPrimaryButton(
                                        expanded: false,
                                        key: const ValueKey(
                                          'subtitle_empty_add_button',
                                        ),
                                        onPressed: _saving ? null : _appendCue,
                                        icon: Icons.add_rounded,
                                        label: i18n.tr('subtitle_add_cue'),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            )
                          : KeyedSubtree(
                              key: const ValueKey('cues_list'),
                              child: ListView.separated(
                                controller: _scrollController,
                                padding: EdgeInsets.fromLTRB(
                                  contentLeft,
                                  contentTopInset,
                                  contentRight,
                                  (_isEditable ? 78 : 16) + bottomInset,
                                ),
                                itemCount: cues.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (context, index) =>
                                    buildCue(context, cues, index),
                              ),
                            ),
                    ),
                  ),
                ),
                if (_isEditable)
                  Positioned(
                    right: contentRight,
                    bottom: 16 + bottomInset,
                    child: AppPageContentTransition(
                      child: HeaderFloatingActionPill(
                        key: const ValueKey('subtitle_save_button'),
                        icon: locateInvalid
                            ? Icons.error_outline_rounded
                            : Icons.check_rounded,
                        foregroundColor: locateInvalid
                            ? tokens.onWarningContainer
                            : null,
                        backgroundColor: locateInvalid
                            ? tokens.warningContainer
                            : null,
                        label: i18n.tr(
                          locateInvalid ? 'subtitle_locate_invalid' : 'save',
                        ),
                        loading: _saving,
                        onTap: locateInvalid
                            ? _scrollToFirstInvalidCue
                            : _canSave
                            ? _save
                            : null,
                      ),
                    ),
                  ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: TopPageHeader(
                    icon: _isEditable
                        ? Icons.edit_note_rounded
                        : Icons.subtitles_rounded,
                    title: widget.title ?? i18n.tr('subtitle_edit'),
                    titleSuffix: _errorKey == null && cues == null
                        ? const SizedBox.square(
                            key: ValueKey('cues_loading'),
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2.2),
                          )
                        : null,
                    leading: AppHeaderBackButton(
                      enabled: !_saving,
                      onPressed: _requestExit,
                    ),
                    trailing: !_isEditable
                        ? null
                        : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (compactActions)
                          HeaderFloatingButton(
                            child: UnifiedPopupMenuButton<VoidCallback>(
                              icon: Icons.more_vert_rounded,
                              tooltip: i18n.tr('more_actions'),
                              enabled:
                                  !_saving &&
                                  (_canUndo || _canRedo || hasOffset),
                              entries: [
                                UnifiedMenuEntry.action(
                                  value: _undo,
                                  enabled: _canUndo,
                                  icon: Icons.undo_rounded,
                                  label: i18n.tr('undo'),
                                ),
                                UnifiedMenuEntry.action(
                                  value: _redo,
                                  enabled: _canRedo,
                                  icon: Icons.redo_rounded,
                                  label: i18n.tr('redo'),
                                ),
                                if (hasOffset)
                                  UnifiedMenuEntry.action(
                                    value: _bakeCurrentTrackOffset,
                                    icon: Icons.more_time_rounded,
                                    label: i18n.tr('subtitle_bake_offset'),
                                  ),
                              ],
                              onSelected: (action) => action(),
                            ),
                          )
                        else ...[
                          if (hasOffset) ...[
                            HeaderFloatingButton(
                              child: IconButton(
                                key: const ValueKey(
                                  'subtitle_bake_offset_button',
                                ),
                                tooltip: i18n.tr('subtitle_bake_offset'),
                                onPressed: _saving
                                    ? null
                                    : _bakeCurrentTrackOffset,
                                icon: const Icon(Icons.more_time_rounded),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.tight),
                          ],
                          HeaderFloatingButton(
                            child: IconButton(
                              key: const ValueKey('subtitle_undo_button'),
                              tooltip: i18n.tr('undo'),
                              onPressed: _canUndo ? _undo : null,
                              icon: const Icon(Icons.undo_rounded),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.tight),
                          HeaderFloatingButton(
                            child: IconButton(
                              key: const ValueKey('subtitle_redo_button'),
                              tooltip: i18n.tr('redo'),
                              onPressed: _canRedo ? _redo : null,
                              icon: const Icon(Icons.redo_rounded),
                            ),
                          ),
                        ],
                        TopPageHeader.buttonGap,
                        HeaderFloatingButton(
                          child: IconButton(
                            key: const ValueKey('subtitle_add_button'),
                            tooltip: i18n.tr('subtitle_add_cue'),
                            onPressed: (_saving || cues == null)
                                ? null
                                : _appendCue,
                            icon: const Icon(Icons.add_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    bool canInvokeShortcut() =>
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>() ==
        null;

    return PopScope<void>(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _requestExit();
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
            if (canInvokeShortcut()) _undo();
          },
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
            if (canInvokeShortcut()) _redo();
          },
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: true,
            shift: true,
          ): () {
            if (canInvokeShortcut()) _redo();
          },
        },
        child: Focus(autofocus: true, child: page),
      ),
    );
  }
}

class _SubtitleTimeEditForm extends StatefulWidget {
  const _SubtitleTimeEditForm({
    required this.height,
    required this.header,
    required this.initialStart,
    required this.initialEnd,
    required this.startLabel,
    required this.endLabel,
    required this.formatHint,
    required this.useCurrentTimeLabel,
    required this.invalidFormatError,
    required this.overlapError,
    required this.cancelLabel,
    required this.submitLabel,
    required this.readCurrentPosition,
    required this.validateRange,
    required this.onCancel,
    required this.onSubmit,
  });

  final double? height;
  final AppEditPanelHeader header;
  final Duration initialStart;
  final Duration initialEnd;
  final String startLabel;
  final String endLabel;
  final String formatHint;
  final String useCurrentTimeLabel;
  final String invalidFormatError;
  final String overlapError;
  final String cancelLabel;
  final String submitLabel;
  final Duration? Function() readCurrentPosition;
  final ({String? startError, String? endError, bool valid, bool stale})
  Function(Duration start, Duration end)
  validateRange;
  final VoidCallback onCancel;
  final void Function(Duration start, Duration end) onSubmit;

  @override
  State<_SubtitleTimeEditForm> createState() => _SubtitleTimeEditFormState();
}

class _SubtitleTimeEditFormState extends State<_SubtitleTimeEditForm> {
  static const List<(String label, Duration delta)> _nudges = [
    ('-0.5s', Duration(milliseconds: -500)),
    ('-0.1s', Duration(milliseconds: -100)),
    ('+0.1s', Duration(milliseconds: 100)),
    ('+0.5s', Duration(milliseconds: 500)),
  ];

  late final TextEditingController _startController = TextEditingController(
    text: _SubtitleEditorPageState._formatTime(widget.initialStart),
  );
  late final TextEditingController _endController = TextEditingController(
    text: _SubtitleEditorPageState._formatTime(widget.initialEnd),
  );
  String? _startError;
  String? _endError;

  @override
  void dispose() {
    _startController.dispose();
    _endController.dispose();
    super.dispose();
  }

  void _applyDelta({required bool isStart, required Duration delta}) {
    final controller = isStart ? _startController : _endController;
    final fallback = isStart ? widget.initialStart : widget.initialEnd;
    final parsed =
        _SubtitleEditorPageState._parseTime(controller.text) ?? fallback;
    final next = parsed + delta;
    final clamped = next < Duration.zero ? Duration.zero : next;
    _setControllerValue(
      controller,
      _SubtitleEditorPageState._formatTime(clamped),
    );
    setState(() {
      if (isStart) {
        _startError = null;
      } else {
        _endError = null;
      }
    });
  }

  void _applyCurrentTime({required bool isStart}) {
    final pos = widget.readCurrentPosition();
    if (pos == null) return;
    final clamped = pos < Duration.zero ? Duration.zero : pos;
    final controller = isStart ? _startController : _endController;
    _setControllerValue(
      controller,
      _SubtitleEditorPageState._formatTime(clamped),
    );
    setState(() {
      if (isStart) {
        _startError = null;
      } else {
        _endError = null;
      }
    });
  }

  void _setControllerValue(TextEditingController controller, String text) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _handleSubmit() {
    final start = _SubtitleEditorPageState._parseTime(_startController.text);
    final end = _SubtitleEditorPageState._parseTime(_endController.text);
    if (start == null || end == null) {
      setState(() {
        _startError = start == null ? widget.invalidFormatError : null;
        _endError = end == null ? widget.invalidFormatError : null;
      });
      return;
    }
    final result = widget.validateRange(start, end);
    if (result.stale) return;
    if (!result.valid) {
      setState(() {
        _startError = result.startError;
        _endError = result.endError;
      });
      return;
    }
    widget.onSubmit(start, end);
  }

  Widget _buildQuickRow({required bool isStart}) {
    final cs = Theme.of(context).colorScheme;
    final hasCurrentPos = widget.readCurrentPosition() != null;
    final prefix = isStart ? 'start' : 'end';
    final chipStyle = appCompactOutlinedButtonStyle(
      context,
      minHeight: AppControlMetrics.chipMinHeight,
      padding: AppControlMetrics.chipPadding,
      side: BorderSide(color: cs.outlineVariant),
      textStyle: Theme.of(context).textTheme.labelSmall?.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
        fontWeight: FontWeight.w600,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.tight),
      child: Wrap(
        spacing: AppSpacing.tight,
        runSpacing: AppSpacing.tight,
        children: [
          for (final (label, delta) in _nudges)
            OutlinedButton(
              key: ValueKey('subtitle_time_${prefix}_$label'),
              style: chipStyle,
              onPressed: () => _applyDelta(isStart: isStart, delta: delta),
              child: Text(label),
            ),
          OutlinedButton(
            key: ValueKey('subtitle_time_${prefix}_current'),
            style: chipStyle.copyWith(
              foregroundColor: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.disabled)) {
                  return cs.onSurface.withValues(alpha: 0.38);
                }
                return cs.primary;
              }),
            ),
            onPressed: hasCurrentPos
                ? () => _applyCurrentTime(isStart: isStart)
                : null,
            child: Text(widget.useCurrentTimeLabel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppEditPanelForm(
      height: widget.height,
      header: widget.header,
      fields: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            key: const ValueKey('subtitle_time_start_field'),
            contextMenuBuilder: buildAppEditableTextMenu,
            controller: _startController,
            onChanged: (_) {
              if (_startError != null) setState(() => _startError = null);
            },
            keyboardType: TextInputType.datetime,
            decoration: InputDecoration(
              labelText: widget.startLabel,
              hintText: widget.formatHint,
              errorText: _startError,
            ),
          ),
          _buildQuickRow(isStart: true),
          const SizedBox(height: AppSpacing.sm),
          TextFormField(
            key: const ValueKey('subtitle_time_end_field'),
            contextMenuBuilder: buildAppEditableTextMenu,
            controller: _endController,
            onChanged: (_) {
              if (_endError != null) setState(() => _endError = null);
            },
            keyboardType: TextInputType.datetime,
            decoration: InputDecoration(
              labelText: widget.endLabel,
              hintText: widget.formatHint,
              errorText: _endError,
            ),
          ),
          _buildQuickRow(isStart: false),
        ],
      ),
      cancelLabel: widget.cancelLabel,
      submitLabel: widget.submitLabel,
      onCancel: widget.onCancel,
      onSubmit: _handleSubmit,
    );
  }
}
