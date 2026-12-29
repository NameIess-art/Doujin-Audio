import '../ui/page_translation_language.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app_language.dart';
import 'app_feedback.dart';
import 'app_buttons.dart';
import 'top_page_header.dart';
import '../translation/text_translation_service.dart';
import '../ui/ui_interaction_coordinator.dart';

class PageTranslationScope extends StatefulWidget {
  const PageTranslationScope({
    super.key,
    required this.child,
    required this.translator,
    required this.language,
    required this.scene,
  });

  final Widget child;
  final TextTranslationScene scene;
  final PageTranslationLanguage language;
  final TextTranslationService translator;

  @override
  State<PageTranslationScope> createState() =>
      _PageTranslationScopeState();
}

class _PageTranslationScopeState
    extends State<PageTranslationScope>
    with WidgetsBindingObserver {
  final _listeners = <String, Set<VoidCallback>>{};
  final _translations = <String, String>{};
  final _status = ValueNotifier(0);
  final _enabled = ValueNotifier(false);
  final _pendingTranslations = <String, String>{};
  late final _textCommitKey = 'page_translation_${identityHashCode(this)}';
  PageTranslationLanguage get _i18n => widget.language;
  late String _target;
  String? _backendSignature;
  Timer? _timer;
  TextTranslationRequest? _request;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _busy = false;
  bool _failed = false;
  bool _routeVisible = true;
  bool _foreground = true;
  bool _statusUpdateScheduled = false;

  bool get _active =>
      _enabled.value &&
      _routeVisible &&
      _foreground &&
      (_tickerModeNotifier?.value.enabled ?? true);
  int get _segmentLimit => widget.translator.maxCharactersFor(widget.scene);
  bool get _loading => _busy || _timer != null;

  String get _languageTarget => switch (_i18n.language) {
    AppLanguage.zh => 'zh-CN',
    AppLanguage.en => 'en',
    AppLanguage.ja => 'ja',
  };

  @override
  void initState() {
    super.initState();
    _target = _languageTarget;
    _i18n.addListener(_languageChanged);
    _backendSignature = widget.translator.backendSignatureFor(widget.scene);
    widget.translator.requestRevision.addListener(_serviceConfigurationChanged);
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = TickerMode.getValuesNotifier(context);
    if (!identical(notifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_handleActivityChanged);
      _tickerModeNotifier = notifier;
      notifier.addListener(_handleActivityChanged);
    }
    _routeVisible = ModalRoute.isCurrentOf(context) ?? true;
    _updateActivity(deferStatusNotification: true);
  }

  @override
  void didUpdateWidget(PageTranslationScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      oldWidget.language.removeListener(_languageChanged);
      _i18n.addListener(_languageChanged);
      _languageChanged();
    }
    if (oldWidget.translator != widget.translator) {
      oldWidget.translator.requestRevision.removeListener(_serviceConfigurationChanged);
      widget.translator.requestRevision.addListener(_serviceConfigurationChanged);
      _backendSignature = null;
    }
    if (oldWidget.scene != widget.scene || oldWidget.translator != widget.translator) {
      _serviceConfigurationChanged();
    }
  }

  void _serviceConfigurationChanged() {
    if (!mounted) return;
    final signature = widget.translator.backendSignatureFor(widget.scene);
    final reset = signature != _backendSignature || _request?.cancelled == true;
    _stop();
    _failed = false;
    if (reset) {
      _backendSignature = signature;
      _pendingTranslations.clear();
      _translations.clear();
      _notifyTexts();
    }
    _updateActivity();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateActivity();
  }

  void _languageChanged() {
    final target = _languageTarget;
    if (_target == target) return;
    _stop();
    _target = target;
    _failed = false;
    _pendingTranslations.clear();
    _translations.clear();
    _notifyTexts();
    _updateActivity();
  }

  void _toggle() {
    _stop();
    _pendingTranslations.clear();
    setState(() {
      _enabled.value = !_enabled.value;
    });
    _failed = false;
    _updateActivity();
  }

  void _handleActivityChanged() => _updateActivity();

  void _updateActivity({bool deferStatusNotification = false}) {
    if (_active && !_failed) {
      _request ??= widget.translator.newRequest();
      _schedule();
    } else {
      _stop();
    }
    _scheduleTextNotification();
    _publishStatus(defer: deferStatusNotification);
  }

  void _publishStatus({bool defer = false}) {
    if (!defer &&
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
      _status.value++;
      return;
    }
    if (_statusUpdateScheduled) return;
    _statusUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _statusUpdateScheduled = false;
      if (mounted) _status.value++;
    });
  }

  void _stop() {
    UiInteractionCoordinator.instance.cancelCommit(_textCommitKey);
    _timer?.cancel();
    _timer = null;
    _request?.cancel();
    _request = null;
    _busy = false;
  }

  void _register(String text, VoidCallback listener) {
    if (!canTranslateText(text)) return;
    _listeners.putIfAbsent(text, () => {}).add(listener);
    _schedule();
  }

  void _unregister(String text, VoidCallback listener) {
    final listeners = _listeners[text];
    listeners?.remove(listener);
    if (listeners?.isEmpty == true) {
      _listeners.remove(text);
      _translations.remove(text);
      _pendingTranslations.remove(text);
    }
  }

  void _notifyTexts([Iterable<String>? texts]) {
    final listeners = <VoidCallback>{};
    for (final text in (texts ?? _listeners.keys).toList()) {
      listeners.addAll(_listeners[text] ?? {});
    }
    for (final listener in listeners) {
      listener();
    }
  }

  void _queueTranslations(Map<String, String> translations) {
    _pendingTranslations.addEntries(
      translations.entries.where((entry) => _listeners.containsKey(entry.key)),
    );
    _scheduleTextNotification();
  }

  void _scheduleTextNotification() {
    if (!_active || _pendingTranslations.isEmpty) return;
    // Batch translated cards after scrolling, rather than rebuilding them in
    // the frame where a network or cache result happens to arrive.
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _textCommitKey,
      structural: true,
      commit: () {
        if (!mounted || !_active) return;
        final texts = _pendingTranslations.keys.toList(growable: false);
        _translations.addAll(_pendingTranslations);
        _pendingTranslations.clear();
        _notifyTexts(texts);
      },
    );
  }

  void _schedule() {
    if (!_active || _failed || _busy || _timer != null) return;
    if (!_listeners.keys.any(
      (text) =>
          !_translations.containsKey(text) &&
          !_pendingTranslations.containsKey(text),
    )) {
      return;
    }
    _timer = Timer(const Duration(milliseconds: 180), () {
      _timer = null;
      unawaited(_translate());
    });
    // Texts register during build; publish button progress after that frame.
    _publishStatus(defer: true);
  }

  Future<void> _translate() async {
    final request = _request;
    if (!_active || _failed || request == null || request.cancelled) return;
    final service = widget.translator;
    final missing = <String>[];
    final cached = <String, String>{};
    for (final text in _listeners.keys) {
      if (_translations.containsKey(text) ||
          _pendingTranslations.containsKey(text)) {
        continue;
      }
      final value = service.cachedInScene(text, _target, scene: widget.scene);
      if (value == null) {
        missing.add(text);
      } else {
        cached[text] = value;
      }
    }
    _queueTranslations(cached);
    if (missing.isEmpty) {
      _status.value++;
      return;
    }
    _busy = true;
    _status.value++;
    final contextBefore = widget.scene == TextTranslationScene.script
        ? _translations.keys.toList(growable: false).reversed.take(4).toList().reversed.toList(growable: false)
        : const <String>[];
    final TextTranslationResult result;
    try {
      result = await service.translateInScene(
        missing,
        target: _target,
        scene: widget.scene,
        contextBefore: contextBefore,
        request: request,
      );
    } finally {
      if (mounted && request == _request && !request.cancelled) {
        _busy = false;
        _status.value++;
      }
    }
    if (!mounted || request != _request || request.cancelled) return;
    _queueTranslations(result.translations);
    final failure = result.failure;
    if (failure != null) {
      _failed = true;
      final key = switch (failure) {
        TextTranslationFailure.unavailable => 'work_translation_unavailable',
        TextTranslationFailure.invalidResponse =>
          'work_translation_invalid_response',
        TextTranslationFailure.rateLimited => 'work_translation_rate_limited',
        TextTranslationFailure.unusualTraffic =>
          'work_translation_unusual_traffic',
        TextTranslationFailure.unauthorized => 'work_translation_unauthorized',
        TextTranslationFailure.misconfigured =>
          'work_translation_misconfigured',
      };
      showAppSnackBar(
        context,
        _i18n.tr(key),
        tone: AppFeedbackTone.warning,
        actionLabel: _i18n.tr('retry'),
        onAction: () {
          if (!mounted || !_active) return;
          _failed = false;
          _status.value++;
          _schedule();
        },
      );
    }
    _status.value++;
    _schedule();
  }

  @override
  void dispose() {
    _stop();
    widget.translator.requestRevision.removeListener(_serviceConfigurationChanged);
    _tickerModeNotifier?.removeListener(_handleActivityChanged);
    WidgetsBinding.instance.removeObserver(this);
    _i18n.removeListener(_languageChanged);
    _status.dispose();
    _enabled.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _WorkTranslationScope(
    state: this,
    enabled: _enabled.value,
    child: widget.child,
  );
}

class _WorkTranslationScope extends InheritedWidget {
  const _WorkTranslationScope({
    required this.state,
    required this.enabled,
    required super.child,
  });

  final _PageTranslationScopeState state;
  final bool enabled;

  @override
  bool updateShouldNotify(_WorkTranslationScope oldWidget) =>
      enabled != oldWidget.enabled || state != oldWidget.state;
}

class WorkPageTranslationButton extends StatelessWidget {
  const WorkPageTranslationButton({
    super.key,
    this.buttonKey = 'work_detail_translation',
    this.enabled = true,
    this.compact = false,
    this.overlay = false,
    this.grouped = false,
  });

  final String buttonKey;
  final bool enabled;
  final bool compact;
  final bool overlay;
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    final state = context
        .dependOnInheritedWidgetOfExactType<_WorkTranslationScope>()!
        .state;
    return ValueListenableBuilder<int>(
      valueListenable: state._status,
      builder: (context, _, _) {
        final key = ValueKey(buttonKey);
        final onPressed = enabled ? state._toggle : null;
        final tooltip = state._i18n.tr(
          state._loading
              ? 'work_translation_loading'
              : state._enabled.value
              ? 'work_translation_original'
              : 'work_translation_translate',
        );
        final icon = state._loading
            ? SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  key: ValueKey('${buttonKey}_loading'),
                  strokeWidth: 2,
                ),
              )
            : Icon(
                state._enabled.value ? Icons.restore_rounded : Icons.translate_rounded,
                size: overlay ? 20 : null,
              );
        if (overlay) {
          return AppOverlayIconButton(
            buttonKey: key,
            onPressed: onPressed,
            tooltip: tooltip,
            icon: icon,
          );
        }
        final button = IconButton(
          key: key,
          onPressed: onPressed,
          iconSize: compact || grouped ? 20 : null,
          padding: compact || grouped ? EdgeInsets.zero : null,
          constraints: grouped
              ? HeaderActionPill.buttonConstraints
              : compact
              ? const BoxConstraints.tightFor(width: 38, height: 38)
              : null,
          tooltip: tooltip,
          icon: icon,
        );
        if (grouped) return button;
        return HeaderFloatingButton(child: button);
      },
    );
  }
}

class WorkPageTranslationText extends StatelessWidget {
  const WorkPageTranslationText(
    this.text, {
    super.key,
    this.fileName = false,
    this.prefix = '',
    this.style,
    this.maxLines,
    this.overflow,
  });

  final String text;
  final bool fileName;
  final String prefix;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final parts = textTranslationText(text, fileName: fileName);
    return WorkPageTranslationBuilder(
      texts: [parts.source],
      builder: (context, translate, _) => Text(
        '$prefix${translate(parts.source)}${parts.suffix}',
        style: style,
        maxLines: maxLines,
        overflow: overflow,
      ),
    );
  }
}

String _identityTranslate(String text) => text;

class WorkPageTranslationBuilder extends StatelessWidget {
  const WorkPageTranslationBuilder({
    super.key,
    required this.texts,
    required this.builder,
  });

  final List<String> texts;
  final Widget Function(BuildContext, String Function(String), bool) builder;

  /// Checks whether page translation is active and registers a dependency on
  /// the enclosing translation scope so cards can skip text segmentation and
  /// list allocations while translation is disabled.
  static bool isEnabledOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_WorkTranslationScope>()
          ?.enabled ??
      false;

  @override
  Widget build(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_WorkTranslationScope>();
    if (scope == null || !scope.enabled) {
      return builder(context, _identityTranslate, false);
    }
    return _ActiveWorkPageTranslationBuilder(
      host: scope.state,
      texts: texts,
      builder: builder,
    );
  }
}

class _ActiveWorkPageTranslationBuilder extends StatefulWidget {
  const _ActiveWorkPageTranslationBuilder({
    required this.host,
    required this.texts,
    required this.builder,
  });

  final _PageTranslationScopeState host;
  final List<String> texts;
  final Widget Function(BuildContext, String Function(String), bool) builder;

  @override
  State<_ActiveWorkPageTranslationBuilder> createState() =>
      _ActiveWorkPageTranslationBuilderState();
}

class _ActiveWorkPageTranslationBuilderState
    extends State<_ActiveWorkPageTranslationBuilder> {
  _PageTranslationScopeState? _host;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  Map<String, List<String>>? _parts;
  int? _segmentLimit;
  Set<String>? _sources;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  void _activityChanged() {
    _bind();
    if (_host?._enabled.value == true) _changed();
  }

  @override
  void didUpdateWidget(_ActiveWorkPageTranslationBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host ||
        !listEquals(widget.texts, oldWidget.texts)) {
      _bind();
    }
  }

  void _bind() {
    final host = widget.host;
    final notifier = TickerMode.getValuesNotifier(context);
    if (!identical(notifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_activityChanged);
      _tickerModeNotifier = notifier;
      notifier.addListener(_activityChanged);
    }
    final active = host._enabled.value && notifier.value.enabled;
    if (!active) {
      _parts = null;
      final previousSources = _sources;
      if (previousSources != null) {
        for (final source in previousSources) {
          _host?._unregister(source, _changed);
        }
        _sources = null;
      }
      _host = host;
      return;
    }
    final limit = host._segmentLimit;
    if (_segmentLimit != limit) {
      _segmentLimit = limit;
      _parts = null;
    }
    final parts = _parts ??= <String, List<String>>{};
    parts.removeWhere((text, _) => !widget.texts.contains(text));
    for (final text in widget.texts) {
      parts.putIfAbsent(
        text,
        () => textTranslationSegments(text, maxCharacters: limit),
      );
    }
    // Retained categories stay mounted, so only their active text may enqueue
    // translation. Re-entering a category reuses the service cache.
    final sources = parts.values
        .expand((segments) => segments)
        .where(canTranslateText)
        .toSet();
    final previousSources = _sources;
    if (previousSources != null) {
      for (final source in previousSources) {
        if (host != _host || !sources.contains(source)) {
          _host?._unregister(source, _changed);
        }
      }
    }
    for (final source in sources) {
      if (host != _host ||
          previousSources == null ||
          !previousSources.contains(source)) {
        host._register(source, _changed);
      }
    }
    _host = host;
    _sources = sources;
  }

  void _changed() {
    if (!mounted) return;
    final host = widget.host;
    if (_segmentLimit != host._segmentLimit) {
      _bind();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _tickerModeNotifier?.removeListener(_activityChanged);
    final sources = _sources;
    if (sources != null) {
      for (final source in sources) {
        _host?._unregister(source, _changed);
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _host?._enabled.value == true;
    String translate(String text) => !enabled
        ? text
        : (_parts?[text] ?? [text])
              .map((part) => _host?._translations[part] ?? part)
              .join();
    return widget.builder(context, translate, enabled);
  }
}
