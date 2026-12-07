import 'dart:async';
import 'dart:ui';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/immutable_collections.dart';
import '../../core/persistence/persisted_state_reloader.dart';
import '../../core/persistence/app_preferences.dart';
import '../../core/widgets/subtitle_window_visual.dart';

final subtitleSettingsProvider =
    NotifierProvider<SubtitleSettingsNotifier, SubtitleSettingsState>(
      SubtitleSettingsNotifier.new,
    );

class SubtitleSettingsState implements SubtitleWindowVisualStyle {
  final Map<String, bool> showSubtitlesMap;
  final Map<String, bool> globalSubtitlesMap;
  final Map<String, double> positions;

  @override
  final String fontFamily;
  @override
  final Color? fontColor;
  @override
  final double backgroundOpacity;
  @override
  final Color? backgroundColor;
  @override
  final double borderDepth;
  @override
  final double fontSize;
  final bool appearanceSaveFailed;

  SubtitleSettingsState({
    Map<String, bool> showSubtitlesMap = const {},
    Map<String, bool> globalSubtitlesMap = const {},
    Map<String, double> positions = const {},
    this.fontFamily = '',
    this.fontColor,
    double backgroundOpacity = 0.2,
    this.backgroundColor,
    double borderDepth = 0.5,
    double fontSize = 16,
    this.appearanceSaveFailed = false,
  }) : backgroundOpacity = backgroundOpacity.isFinite
           ? backgroundOpacity.clamp(0.0, 1.0)
           : 0.2,
       borderDepth = borderDepth.isFinite ? borderDepth.clamp(0.0, 1.0) : 0.5,
       fontSize = fontSize.isFinite ? fontSize.clamp(12.0, 32.0) : 16,
       showSubtitlesMap = immutableMap(showSubtitlesMap),
       globalSubtitlesMap = immutableMap(globalSubtitlesMap),
       positions = immutableMap(positions);

  bool isShowEnabled(String sessionId) => showSubtitlesMap[sessionId] ?? true;
  bool isGlobalEnabled(String sessionId) =>
      globalSubtitlesMap[sessionId] ?? false;

  SubtitleSettingsState copyWith({
    Map<String, bool>? showSubtitlesMap,
    Map<String, bool>? globalSubtitlesMap,
    Map<String, double>? positions,
    String? fontFamily,
    Color? fontColor,
    double? backgroundOpacity,
    Color? backgroundColor,
    double? borderDepth,
    double? fontSize,
    bool? appearanceSaveFailed,
    bool clearFontColor = false,
    bool clearBackgroundColor = false,
  }) {
    return SubtitleSettingsState(
      showSubtitlesMap: showSubtitlesMap ?? this.showSubtitlesMap,
      globalSubtitlesMap: globalSubtitlesMap ?? this.globalSubtitlesMap,
      positions: positions ?? this.positions,
      fontFamily: fontFamily ?? this.fontFamily,
      fontColor: clearFontColor ? null : (fontColor ?? this.fontColor),
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
      backgroundColor: clearBackgroundColor
          ? null
          : (backgroundColor ?? this.backgroundColor),
      borderDepth: borderDepth ?? this.borderDepth,
      fontSize: fontSize ?? this.fontSize,
      appearanceSaveFailed: appearanceSaveFailed ?? this.appearanceSaveFailed,
    );
  }
}

class SubtitleSettingsNotifier extends Notifier<SubtitleSettingsState>
    implements PersistedStateReloader {
  SubtitleSettingsNotifier({
    Future<SubtitleSettingsState> Function()? loadState,
  }) {
    _loadState = loadState ?? _loadPersistedState;
    unawaited(_load());
  }

  late final Future<SubtitleSettingsState> Function() _loadState;
  int _loadRevision = 0;
  int _persistenceGeneration = 0;
  bool _disposed = false;
  bool _editingAppearance = false;
  final Map<String, String?> _pendingAppearanceWrites = {};
  Future<void>? _appearancePersistence;
  Future<void>? _listPersistence;
  SubtitleSettingsState? _standaloneState;
  final StreamController<SubtitleSettingsState> _streamController =
      StreamController<SubtitleSettingsState>.broadcast();

  Stream<SubtitleSettingsState> get stream => _streamController.stream;

  @override
  SubtitleSettingsState get state {
    try {
      return super.state;
    } on StateError {
      return _standaloneState ??= SubtitleSettingsState();
    }
  }

  @override
  set state(SubtitleSettingsState value) {
    _standaloneState = value;
    try {
      super.state = value;
    } on StateError {
      _standaloneState = value;
    }
    if (!_streamController.isClosed) {
      _streamController.add(value);
    }
  }

  void dispose() {
    unawaited(endAppearanceEdit());
    _disposed = true;
    _loadRevision++;
    _streamController.close();
  }

  @override
  SubtitleSettingsState build() {
    _disposed = false;
    ref.onDispose(dispose);
    final initial = _standaloneState ?? SubtitleSettingsState();
    _standaloneState = initial;
    return initial;
  }

  Future<void> _load({int? revision}) async {
    final targetRevision = revision ?? _loadRevision;
    final loaded = await _loadState();
    if (_disposed || targetRevision != _loadRevision) return;
    state = loaded;
  }

  Future<SubtitleSettingsState> _loadPersistedState() async {
    final showList =
        await AppPreferences.getStringList('subtitle_show_map') ?? [];
    final Map<String, bool> showMap = {};
    for (var s in showList) {
      final parts = s.split('|');
      if (parts.length == 2) showMap[parts[0]] = parts[1] == 'true';
    }

    final globalList =
        await AppPreferences.getStringList('subtitle_global_map') ?? [];
    final Map<String, bool> globalMap = {};
    for (var s in globalList) {
      final parts = s.split('|');
      if (parts.length == 2) globalMap[parts[0]] = parts[1] == 'true';
    }

    final positionsList =
        await AppPreferences.getStringList('subtitle_positions') ?? [];
    final Map<String, double> positions = {};
    for (var p in positionsList) {
      final parts = p.split('|');
      if (parts.length == 2) {
        positions[parts[0]] = double.tryParse(parts[1]) ?? -1.0;
      }
    }

    final opacityStr = await AppPreferences.getString(
      'subtitle_background_opacity',
    );
    final backgroundOpacity = double.tryParse(opacityStr ?? '') ?? 0.2;

    final fontFamily =
        await AppPreferences.getString('subtitle_font_family') ?? '';

    Color? fontColor;
    final fontColorStr = await AppPreferences.getString('subtitle_font_color');
    if (fontColorStr != null && fontColorStr.isNotEmpty) {
      final c = int.tryParse(fontColorStr, radix: 16);
      if (c != null) fontColor = Color(c);
    }

    Color? backgroundColor;
    final bgColorStr = await AppPreferences.getString(
      'subtitle_background_color',
    );
    if (bgColorStr != null && bgColorStr.isNotEmpty) {
      final c = int.tryParse(bgColorStr, radix: 16);
      if (c != null) backgroundColor = Color(c);
    }

    final borderDepthStr = await AppPreferences.getString(
      'subtitle_border_depth',
    );
    final borderDepth = double.tryParse(borderDepthStr ?? '') ?? 0.5;

    final fontSizeStr = await AppPreferences.getString('subtitle_font_size');
    final fontSize = double.tryParse(fontSizeStr ?? '') ?? 16;

    return SubtitleSettingsState(
      showSubtitlesMap: showMap,
      globalSubtitlesMap: globalMap,
      positions: positions,
      fontFamily: fontFamily,
      fontColor: fontColor,
      backgroundOpacity: backgroundOpacity,
      backgroundColor: backgroundColor,
      borderDepth: borderDepth,
      fontSize: fontSize,
    );
  }

  @override
  Future<void> reloadPersistedState() {
    _persistenceGeneration++;
    _pendingAppearanceWrites.clear();
    _editingAppearance = false;
    final revision = ++_loadRevision;
    final pendingAppearance = _appearancePersistence;
    final pendingList = _listPersistence;
    if (pendingAppearance == null && pendingList == null) {
      return _load(revision: revision);
    }
    return () async {
      await Future.wait<void>([?pendingAppearance, ?pendingList]);
      if (_disposed || revision != _loadRevision) return;
      await _load(revision: revision);
    }();
  }

  bool get isEditingAppearance => _editingAppearance;

  void beginAppearanceEdit() => _editingAppearance = true;

  Future<void> endAppearanceEdit() {
    _editingAppearance = false;
    return flushAppearancePersistence();
  }

  Future<void> flushPendingWrites() async {
    final appearance = flushAppearancePersistence();
    final lists = _listPersistence;
    await Future.wait<void>([appearance, ?lists]);
  }

  Future<void> flushAppearancePersistence() {
    if (_pendingAppearanceWrites.isEmpty) {
      return _appearancePersistence ?? Future<void>.value();
    }
    final generation = _persistenceGeneration;
    final previous = _appearancePersistence ?? Future<void>.value();
    // Keep failed values for retry, without overwriting newer live edits.
    late final Future<void> next;
    next = previous
        .then((_) async {
          if (generation != _persistenceGeneration) return;
          final pending = Map<String, String?>.of(_pendingAppearanceWrites);
          var failed = false;
          for (final entry in pending.entries) {
            if (generation != _persistenceGeneration) return;
            final value = entry.value;
            final saved = value == null
                ? await AppPreferences.remove(entry.key)
                : await AppPreferences.setString(entry.key, value);
            if (generation != _persistenceGeneration) return;
            failed = failed || !saved;
            if (saved &&
                _pendingAppearanceWrites.containsKey(entry.key) &&
                _pendingAppearanceWrites[entry.key] == value) {
              _pendingAppearanceWrites.remove(entry.key);
            }
          }
          if (!_disposed &&
              generation == _persistenceGeneration &&
              state.appearanceSaveFailed != failed) {
            state = state.copyWith(appearanceSaveFailed: failed);
          }
        })
        .whenComplete(() {
          if (identical(_appearancePersistence, next)) {
            _appearancePersistence = null;
          }
        });
    return _appearancePersistence = next;
  }

  void _persistAppearance(String key, String? value) {
    _pendingAppearanceWrites[key] = value;
    if (!_editingAppearance) unawaited(flushAppearancePersistence());
  }

  void _persistStringList(String key, List<String> value) {
    final generation = _persistenceGeneration;
    final snapshot = List<String>.unmodifiable(value);
    final previous = _listPersistence ?? Future<void>.value();
    late final Future<void> next;
    next = previous
        .then((_) async {
          if (generation != _persistenceGeneration) return;
          await AppPreferences.setStringList(key, snapshot);
        })
        .whenComplete(() {
          if (identical(_listPersistence, next)) {
            _listPersistence = null;
          }
        });
    _listPersistence = next;
  }

  void _invalidatePendingLoad() {
    _loadRevision++;
  }

  void toggleShowSubtitles(String sessionId) {
    final next = !state.isShowEnabled(sessionId);
    final newShowMap = Map<String, bool>.from(state.showSubtitlesMap);
    newShowMap[sessionId] = next;

    // When disabling subtitles, also turn off global display so the overlay
    // is hidden immediately without requiring a separate tap.
    Map<String, bool>? newGlobalMap;
    if (!next && state.isGlobalEnabled(sessionId)) {
      newGlobalMap = Map<String, bool>.from(state.globalSubtitlesMap);
      newGlobalMap[sessionId] = false;
    }

    var newPositions = state.positions;
    if (next) {
      newPositions = Map<String, double>.from(state.positions);
      newPositions.remove(sessionId);
    }

    _invalidatePendingLoad();
    state = state.copyWith(
      showSubtitlesMap: newShowMap,
      globalSubtitlesMap: newGlobalMap,
      positions: newPositions,
    );

    final strList = newShowMap.entries
        .map((e) => '${e.key}|${e.value}')
        .toList();
    _persistStringList('subtitle_show_map', strList);

    if (newGlobalMap != null) {
      final globalList = newGlobalMap.entries
          .map((e) => '${e.key}|${e.value}')
          .toList();
      _persistStringList('subtitle_global_map', globalList);
    }

    if (next) {
      final posList = newPositions.entries
          .map((e) => '${e.key}|${e.value}')
          .toList();
      _persistStringList('subtitle_positions', posList);
    }
  }

  void ensureSubtitlesEnabled(String sessionId) {
    if (!state.isShowEnabled(sessionId)) {
      toggleShowSubtitles(sessionId);
    }
  }

  void toggleGlobalSubtitles(String sessionId) {
    setGlobalEnabled(sessionId, !state.isGlobalEnabled(sessionId));
  }

  void setGlobalEnabled(String sessionId, bool enabled) {
    if (state.isGlobalEnabled(sessionId) == enabled) return;
    final newMap = Map<String, bool>.from(state.globalSubtitlesMap);
    newMap[sessionId] = enabled;
    _invalidatePendingLoad();
    state = state.copyWith(globalSubtitlesMap: newMap);

    final strList = newMap.entries.map((e) => '${e.key}|${e.value}').toList();
    _persistStringList('subtitle_global_map', strList);
  }

  void resetForSession(String sessionId) {
    final newShowMap = Map<String, bool>.from(state.showSubtitlesMap);
    final newGlobalMap = Map<String, bool>.from(state.globalSubtitlesMap);
    newShowMap.remove(sessionId);
    newGlobalMap.remove(sessionId);
    _invalidatePendingLoad();
    state = state.copyWith(
      showSubtitlesMap: newShowMap,
      globalSubtitlesMap: newGlobalMap,
    );

    final showList = newShowMap.entries
        .map((e) => '${e.key}|${e.value}')
        .toList();
    _persistStringList('subtitle_show_map', showList);

    final globalList = newGlobalMap.entries
        .map((e) => '${e.key}|${e.value}')
        .toList();
    _persistStringList('subtitle_global_map', globalList);
  }

  void turnOffAllSubtitles(Iterable<String> activeSessionIds) {
    final sessionIds = <String>{
      ...activeSessionIds.where((id) => id.isNotEmpty),
      ...state.showSubtitlesMap.keys,
      ...state.globalSubtitlesMap.keys,
    };
    final showSubtitlesMap = <String, bool>{
      for (final sessionId in sessionIds) sessionId: false,
    };
    _invalidatePendingLoad();
    state = state.copyWith(
      showSubtitlesMap: showSubtitlesMap,
      globalSubtitlesMap: const <String, bool>{},
    );
    _persistStringList(
      'subtitle_show_map',
      showSubtitlesMap.entries
          .map((entry) => '${entry.key}|${entry.value}')
          .toList(),
    );
    _persistStringList('subtitle_global_map', const <String>[]);
  }

  void updatePosition(String sessionId, double y) {
    final newPos = Map<String, double>.from(state.positions);
    newPos[sessionId] = y;
    _invalidatePendingLoad();
    state = state.copyWith(positions: newPos);

    final strList = newPos.entries.map((e) => '${e.key}|${e.value}').toList();
    _persistStringList('subtitle_positions', strList);
  }

  void setFontFamily(String fontFamily) {
    _invalidatePendingLoad();
    state = state.copyWith(fontFamily: fontFamily);
    _persistAppearance('subtitle_font_family', fontFamily);
  }

  void setFontColor(Color? color) {
    _invalidatePendingLoad();
    if (color == null) {
      state = state.copyWith(clearFontColor: true);
      _persistAppearance('subtitle_font_color', null);
    } else {
      state = state.copyWith(fontColor: color);
      _persistAppearance(
        'subtitle_font_color',
        color.toARGB32().toRadixString(16).padLeft(8, '0'),
      );
    }
  }

  void setBackgroundOpacity(double opacity) {
    if (!opacity.isFinite || opacity < 0 || opacity > 1) {
      throw ArgumentError.value(
        opacity,
        'opacity',
        'Must be finite and in [0, 1]',
      );
    }
    _invalidatePendingLoad();
    state = state.copyWith(backgroundOpacity: opacity);
    _persistAppearance('subtitle_background_opacity', opacity.toString());
  }

  void setFontSize(double fontSize) {
    if (!fontSize.isFinite || fontSize < 12 || fontSize > 32) {
      throw ArgumentError.value(
        fontSize,
        'fontSize',
        'Must be finite and in [12, 32]',
      );
    }
    _invalidatePendingLoad();
    state = state.copyWith(fontSize: fontSize);
    _persistAppearance('subtitle_font_size', fontSize.toString());
  }

  void setBorderDepth(double depth) {
    if (!depth.isFinite || depth < 0 || depth > 1) {
      throw ArgumentError.value(depth, 'depth', 'Must be finite and in [0, 1]');
    }
    _invalidatePendingLoad();
    state = state.copyWith(borderDepth: depth);
    _persistAppearance('subtitle_border_depth', depth.toString());
  }

  void setBackgroundColor(Color? color) {
    _invalidatePendingLoad();
    if (color == null) {
      state = state.copyWith(clearBackgroundColor: true);
      _persistAppearance('subtitle_background_color', null);
    } else {
      state = state.copyWith(backgroundColor: color);
      _persistAppearance(
        'subtitle_background_color',
        color.toARGB32().toRadixString(16).padLeft(8, '0'),
      );
    }
  }
}
