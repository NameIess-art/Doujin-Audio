import '../../../core/widgets/interaction_effects.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../library/presentation/library_providers.dart';
import 'playback_providers.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart'
    show OverflowBoxFit, RenderTransform, PipelineOwner;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../../app/localization/app_language_provider.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/app_dock_panel.dart';
import '../../../app/presentation/audio_ui_controllers.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/theme_provider.dart';
import '../../../core/media/cover_image_resolution.dart';
import '../../../core/media/music_track.dart';
import '../../../core/ui/visual_settings_providers.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/app_entry_ink_well.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/scroll_activity_gate.dart';
import '../../../core/widgets/library_like_cards.dart';
import '../../../core/widgets/marquee_text.dart';
import '../../../core/widgets/unified_popup_menu.dart';
import '../application/playback_session_snapshot.dart';
import 'playlist/playlist_subtitle_panel.dart';
import 'playlist/session_track_switcher_sheet.dart';
import 'playlist_tab.dart';
import 'playlist/session_cover_transition.dart';
import 'playlist/session_detail_background.dart';
import 'playlist/session_detail_theme.dart';
import 'playback_error_text.dart';

part 'active_session_carousel_widgets.dart';
part 'active_session_dock_hover.dart';

const double kLandscapePlaybackHeight = 68;
double get landscapePlaybackHeight =>
    defaultTargetPlatform == TargetPlatform.windows ? 60 : kLandscapePlaybackHeight;

const double _landscapeCompactWidth = 340;
const double _windowsBarInset = 12;
const double _windowsControlsWidth = 180;

Rect landscapePlaybackCoverRect(Rect dock) {
  final tight = dock.width < _landscapeCompactWidth;
  final windows = defaultTargetPlatform == TargetPlatform.windows;
  final dimension = tight ? 40.0 : (windows ? 48.0 : 52.0);
  final inset = (dock.height - dimension) / 2;
  return Rect.fromLTWH(dock.left + inset, dock.top + inset, dimension, dimension);
}

const double kActiveSessionCarouselCapsuleHeight = 56;
const double kActiveSessionCarouselDockHeight = 56;
const double kActiveSessionCarouselClassicBarHeight = 52;
const double kMobileDockBottomMargin = 12;
const double _expandedDockThreshold = 160;

enum ActiveSessionCarouselPresentation {
  card,
  compact,
  embedded,
  circularCover,
  landscapeBar,
  classicBar,
}

class ActiveSessionCarousel extends ConsumerStatefulWidget {
  const ActiveSessionCarousel({
    super.key,
    this.sessions,
    this.i18n,
    this.onOpenSession,
    this.onVisibleSessionChanged,
    this.presentation = ActiveSessionCarouselPresentation.card,
    this.viewportFraction,
    this.expandedDockWidth,
    this.retainDockPages = false,
    this.isPlaybackRaised = false,
    this.isRoutedDock = false,
  });

  final List<PlaybackSessionSnapshot>? sessions;
  final AppLanguageProvider? i18n;
  final void Function(String sessionId, BuildContext coverOrigin)?
  onOpenSession;
  final ValueChanged<String>? onVisibleSessionChanged;
  final ActiveSessionCarouselPresentation presentation;
  final double? viewportFraction;

  /// Final dock width, so animated clipping does not relayout its text.
  final double? expandedDockWidth;

  /// Retains the portrait dock's pages as the visible capsule narrows.
  final bool retainDockPages;

  final bool isPlaybackRaised;
  final bool isRoutedDock;

  @override
  ConsumerState<ActiveSessionCarousel> createState() =>
      _ActiveSessionCarouselState();
}

class _ActiveSessionCarouselState extends ConsumerState<ActiveSessionCarousel> {
  static const int _loopPageSeed = 100000;

  late PageController _pageController;
  late final PlaylistUiController _playlistUiController;
  ValueListenable<String?> get _carouselSnapListenable =>
      _playlistUiController.carouselSnap;
  Duration get _snapDuration => _playlistUiController.carouselSnapImmediately
      ? Duration.zero
      : const Duration(milliseconds: 420);
  late final ActiveVisibleSessionCardIdNotifier _visibleSessionNotifier;
  final ValueNotifier<double> _pageNotifier = ValueNotifier<double>(
    _loopPageSeed.toDouble(),
  );
  final ValueNotifier<int> _currentPageNotifier = ValueNotifier<int>(
    _loopPageSeed,
  );
  final ValueNotifier<int> _indicatorIndex = ValueNotifier<int>(0);
  List<PlaybackSessionSnapshot> _currentSessions = const [];
  List<PlaybackSessionSnapshot> _incomingSessions = const [];
  int _pageIndexOffset = 0;
  bool _removingFocusedSession = false;
  bool _isNarrowDock = false;
  String? _lastCarouselSnapSessionId;
  String? _lastVisibleSessionId;
  final List<PageController> _pendingDisposedControllers = <PageController>[];
  bool _visibleSessionSyncScheduled = false;
  int? _wheelTargetPage;
  int _wheelAnimationGen = 0;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(
      initialPage: _loopPageSeed,
      viewportFraction: widget.viewportFraction ?? 0.90,
      keepPage: false,
      onAttach: (_) => _pageController.jumpToPage(_pageNotifier.value.round()),
    );
    _pageController.addListener(_handlePageTick);
    _playlistUiController = ref.read(playlistUiControllerProvider);
    _visibleSessionNotifier = ref.read(
      activeVisibleSessionCardIdProvider.notifier,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _carouselSnapListenable.addListener(_handleCarouselSnap);
        _notifyVisibleSessionChanged();
      }
    });
  }

  @override
  void didUpdateWidget(covariant ActiveSessionCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pageController.viewportFraction != _viewportFraction) {
      _replacePageController(_viewportFraction);
    }
  }

  void _replacePageController(double viewportFraction) {
    final oldController = _pageController;
    oldController.removeListener(_handlePageTick);
    _pendingDisposedControllers.add(oldController);
    _pageController = PageController(
      initialPage: _pageNotifier.value.round(),
      viewportFraction: viewportFraction,
      keepPage: false,
      onAttach: (_) => _pageController.jumpToPage(_pageNotifier.value.round()),
    )..addListener(_handlePageTick);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pendingDisposedControllers.remove(oldController)) {
        oldController.dispose();
      }
    });
  }

  @override
  void dispose() {
    _carouselSnapListenable.removeListener(_handleCarouselSnap);
    _pageController
      ..removeListener(_handlePageTick)
      ..dispose();
    for (final controller in _pendingDisposedControllers) {
      controller.dispose();
    }
    _pendingDisposedControllers.clear();
    _pageNotifier.dispose();
    _currentPageNotifier.dispose();
    _indicatorIndex.dispose();
    if (widget.presentation == ActiveSessionCarouselPresentation.card) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _visibleSessionNotifier.setVisible(null);
      });
    }
    super.dispose();
  }

  void _handlePageTick() {
    final current = _pageNotifier.value;
    double nextPage = current;
    if (_pageController.positions.length == 1) {
      nextPage = _pageController.page ?? current;
    }
    if ((nextPage - current).abs() < 0.001) return;
    _pageNotifier.value = nextPage;
    final rounded = nextPage.round();
    if (_currentPageNotifier.value != rounded) {
      _currentPageNotifier.value = rounded;
    }
    _notifyVisibleSessionChanged();
  }

  void _scheduleVisibleSessionSync() {
    if (_visibleSessionSyncScheduled) return;
    _visibleSessionSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibleSessionSyncScheduled = false;
      if (!mounted) return;
      _notifyVisibleSessionChanged(postFrame: true);
    });
  }

  void _notifyVisibleSessionChanged({bool postFrame = false}) {
    final sessions = _currentSessions;
    if (sessions.isEmpty) return;
    if (!postFrame &&
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      _scheduleVisibleSessionSync();
      return;
    }
    final index = _sessionIndexForPage(
      _pageNotifier.value.round(),
      sessions.length,
    );
    _indicatorIndex.value = index;
    final sessionId = sessions[index].id;
    if (_lastVisibleSessionId == sessionId) return;
    _lastVisibleSessionId = sessionId;
    void notifyObservers() {
      if (!mounted || _lastVisibleSessionId != sessionId) return;
      if (widget.presentation == ActiveSessionCarouselPresentation.card) {
        ref
            .read(activeVisibleSessionCardIdProvider.notifier)
            .setVisible(sessionId);
      }
      ref.read(notificationFacadeProvider).setFocusedSession(sessionId);
      widget.onVisibleSessionChanged?.call(sessionId);
    }

    if (postFrame) {
      notifyObservers();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => notifyObservers());
    }
  }

  void _handleCarouselSnap() {
    if (!mounted) return;
    final sessionId = _carouselSnapListenable.value;
    if (sessionId == null) return;
    final sessions = _currentSessions;
    final targetIndex = sessions.indexWhere((s) => s.id == sessionId);
    if (targetIndex < 0) return;
    _lastCarouselSnapSessionId = sessionId;
    if (_lastVisibleSessionId == sessionId && _snapDuration != Duration.zero) {
      return;
    }
    _moveToPage(
      _pageForSessionIndex(targetIndex, sessions.length),
      duration: _snapDuration,
    );
  }

  int _sessionIndexForPage(int page, int length) {
    if (length <= 0) return 0;
    final remainder = (page + _pageIndexOffset) % length;
    return remainder < 0 ? remainder + length : remainder;
  }

  void _alignPageWithSession(
    String sessionId,
    List<PlaybackSessionSnapshot> sessions,
  ) {
    final index = sessions.indexWhere((session) => session.id == sessionId);
    if (index < 0) return;
    _pageIndexOffset = (index - _pageNotifier.value.round()) % sessions.length;
  }

  bool _sameSessionOrder(List<PlaybackSessionSnapshot> sessions) {
    if (sessions.length != _currentSessions.length) return false;
    for (var index = 0; index < sessions.length; index++) {
      if (sessions[index].id != _currentSessions[index].id) return false;
    }
    return true;
  }

  Future<void> _slideToLeftSession(String leftSessionId) async {
    if (!mounted) {
      _removingFocusedSession = false;
      return;
    }
    final targetPage = _pageNotifier.value.round() - 1;
    await _moveToPage(targetPage, duration: const Duration(milliseconds: 420));
    if (!mounted) return;
    // If a user drag took over animateToPage, align with the session actually
    // settled under the user's finger instead of snapping to leftSessionId.
    final settledPage = _pageController.hasClients
        ? (_pageController.page ?? _pageNotifier.value).round()
        : _pageNotifier.value.round();
    final settledSessionId =
        _currentSessions.isNotEmpty && settledPage != targetPage
        ? _currentSessions[_sessionIndexForPage(
            settledPage,
            _currentSessions.length,
          )].id
        : leftSessionId;
    setState(() {
      _currentSessions = _incomingSessions;
      if (_currentSessions.isNotEmpty) {
        final targetSessionId =
            _currentSessions.any((session) => session.id == settledSessionId)
            ? settledSessionId
            : _currentSessions.any((session) => session.id == leftSessionId)
            ? leftSessionId
            : _currentSessions.first.id;
        _alignPageWithSession(targetSessionId, _currentSessions);
      }
      _removingFocusedSession = false;
    });
  }

  int _pageForSessionIndex(int targetIndex, int length) {
    if (length <= 1) return _pageNotifier.value.round();
    final currentPage = _pageNotifier.value.round();
    final currentIndex = _sessionIndexForPage(currentPage, length);
    var delta = targetIndex - currentIndex;
    if (delta > length / 2) {
      delta -= length;
    } else if (delta < -length / 2) {
      delta += length;
    }
    return currentPage + delta;
  }

  Future<void> _moveToPage(
    int page, {
    required Duration duration,
    bool fromWheel = false,
  }) async {
    if (!fromWheel) {
      _wheelTargetPage = null;
      _wheelAnimationGen++;
    }
    if (!_pageController.hasClients) {
      _pageNotifier.value = page.toDouble();
      if (_currentPageNotifier.value != page) {
        _currentPageNotifier.value = page;
      }
      _notifyVisibleSessionChanged();
      return;
    }
    if (_isNarrowDock ||
        duration == Duration.zero ||
        MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(page);
      return;
    }
    await _pageController.animateToPage(
      page,
      duration: duration,
      curve: Curves.easeOutCubic,
    );
  }

  void _openSessionDetail(
    BuildContext context,
    PlaybackSessionSnapshot session,
  ) {
    if (_removingFocusedSession &&
        !_incomingSessions.any((item) => item.id == session.id)) {
      return;
    }
    final onOpenSession = widget.onOpenSession;
    if (onOpenSession != null) {
      onOpenSession(session.id, context);
      return;
    }
    Navigator.of(context, rootNavigator: true).push(
      buildSessionDetailRoute(sessionId: session.id, coverOrigin: context),
    );
  }

  double get _viewportFraction => widget.viewportFraction ?? 0.90;

  @override
  Widget build(BuildContext context) {
    final List<PlaybackSessionSnapshot> sessions;
    final providedSessions = widget.sessions;
    if (providedSessions != null) {
      sessions = providedSessions;
    } else {
      sessions = ref.watch(
        mainOverlayUiProvider.select((state) => state.overlaySessions),
      );
    }
    if (sessions.isEmpty) {
      _currentSessions = const [];
      _incomingSessions = const [];
      _removingFocusedSession = false;
      if (_lastVisibleSessionId != null) {
        _lastVisibleSessionId = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ref
                .read(activeVisibleSessionCardIdProvider.notifier)
                .setVisible(null);
          }
        });
      }
      return const SizedBox.shrink();
    }
    _incomingSessions = sessions;
    if (_currentSessions.isEmpty) {
      _currentSessions = sessions;
      var latestIndex = 0;
      for (var index = 1; index < sessions.length; index++) {
        final candidate = sessions[index];
        final latest = sessions[latestIndex];
        if (candidate.playbackRequested != latest.playbackRequested) {
          if (candidate.playbackRequested) latestIndex = index;
          continue;
        }
        final playedAt = candidate.lastPlayedAt;
        final latestPlayedAt = latest.lastPlayedAt;
        if (playedAt != null &&
            (latestPlayedAt == null || playedAt.isAfter(latestPlayedAt))) {
          latestIndex = index;
        }
      }
      _alignPageWithSession(sessions[latestIndex].id, sessions);
    } else if (!_removingFocusedSession && !_sameSessionOrder(sessions)) {
      final visibleId =
          _currentSessions[_sessionIndexForPage(
                _pageNotifier.value.round(),
                _currentSessions.length,
              )]
              .id;
      if (sessions.any((session) => session.id == visibleId)) {
        _currentSessions = sessions;
        _alignPageWithSession(visibleId, sessions);
      } else {
        final leftSessionId =
            _currentSessions[_sessionIndexForPage(
                  _pageNotifier.value.round() - 1,
                  _currentSessions.length,
                )]
                .id;
        _removingFocusedSession = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _slideToLeftSession(leftSessionId);
        });
      }
    } else if (!_removingFocusedSession) {
      _currentSessions = sessions;
    }
    final visibleSessions = _currentSessions;
    _scheduleVisibleSessionSync();

    final snapSessionId = _carouselSnapListenable.value;
    if (snapSessionId != null && snapSessionId != _lastCarouselSnapSessionId) {
      final targetIndex = visibleSessions.indexWhere(
        (s) => s.id == snapSessionId,
      );
      if (targetIndex >= 0) {
        _lastCarouselSnapSessionId = snapSessionId;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _moveToPage(
            _pageForSessionIndex(targetIndex, visibleSessions.length),
            duration: _snapDuration,
          );
        });
      }
    }

    final landscapeBar =
        widget.presentation == ActiveSessionCarouselPresentation.landscapeBar;
    final classicBar =
        widget.presentation == ActiveSessionCarouselPresentation.classicBar;
    final requestsCircularCover =
        widget.presentation == ActiveSessionCarouselPresentation.circularCover;
    final compact =
        widget.presentation == ActiveSessionCarouselPresentation.compact;
    final embedded =
        widget.presentation == ActiveSessionCarouselPresentation.embedded;
    final dockPresentation = requestsCircularCover || embedded || classicBar;

    Widget buildSessionCard(int sessionIndex, {bool dockCollapsed = false}) {
      final session = visibleSessions[sessionIndex];
      return RepaintBoundary(
        child: _ActiveSessionCard(
          session: session,
          position: sessionIndex,
          count: visibleSessions.length,
          landscapeBar: landscapeBar,
          classicBar: classicBar,
          compact: compact,
          embedded: embedded,
          expandedDockWidth: embedded ? widget.expandedDockWidth : null,
          retainDockPages: widget.retainDockPages,
          dockCollapsed: dockCollapsed,
          circularCover: requestsCircularCover,
          isPlaybackRaised: widget.isPlaybackRaised,
          isRoutedDock: widget.isRoutedDock,
          onOpen: (coverOrigin) => _openSessionDetail(coverOrigin, session),
        ),
      );
    }

    // Width animation changes layout, not session data or the paging delegate.
    final roundCard = ValueListenableBuilder<int>(
      valueListenable: _indicatorIndex,
      builder: (context, index, _) => buildSessionCard(
        index % visibleSessions.length,
        dockCollapsed: embedded,
      ),
    );
    final pageChildren = SliverChildBuilderDelegate((context, index) {
      final card = buildSessionCard(
        _sessionIndexForPage(index, visibleSessions.length),
      );
      if (embedded || landscapeBar || classicBar) return card;
      return _ActiveSessionPageTransform(
        pageListenable: _pageNotifier,
        index: index,
        enabled: visibleSessions.length > 1,
        child: ValueListenableBuilder<int>(
          valueListenable: _currentPageNotifier,
          child: card,
          builder: (context, currentPage, child) => MarqueePauseScope(
            isPaused: index != currentPage,
            child: child!,
          ),
        ),
      );
    });
    Widget buildPages({required bool canPage}) => Listener(
      onPointerDown: (_) {
        _wheelTargetPage = null;
        _wheelAnimationGen++;
      },
      onPointerSignal: (signal) {
        if (!canPage ||
            signal is! PointerScrollEvent ||
            visibleSessions.length <= 1) {
          return;
        }
        final scrollDelta = signal.scrollDelta.dy != 0
            ? signal.scrollDelta.dy
            : signal.scrollDelta.dx;
        final delta = scrollDelta > 0
            ? 1
            : scrollDelta < 0
            ? -1
            : 0;
        if (delta == 0) return;
        GestureBinding.instance.pointerSignalResolver.register(signal, (_) {
          if (!mounted) return;
          final basePage = _wheelTargetPage ?? _pageNotifier.value.round();
          final nextPage = basePage + delta;
          _wheelTargetPage = nextPage;
          final gen = ++_wheelAnimationGen;
          unawaited(
            _moveToPage(
              nextPage,
              duration: const Duration(milliseconds: 320),
              fromWheel: true,
            ).whenComplete(() {
              if (_wheelAnimationGen == gen) {
                _wheelTargetPage = null;
              }
            }),
          );
        });
      },
      child: ScrollActivityGate(
        axis: Axis.horizontal,
        child: PageView.custom(
          controller: _pageController,
          scrollBehavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
            },
          ),
          physics: !canPage || visibleSessions.length == 1
              ? const NeverScrollableScrollPhysics()
              : const BouncingScrollPhysics(),
          childrenDelegate: pageChildren,
        ),
      ),
    );
    // A single-session dock has no paging interaction. An infinite delegate
    // can mount the same session at two adjacent positions during a resize.
    final singlePage = widget.retainDockPages && visibleSessions.length == 1
        ? buildSessionCard(0)
        : null;
    final pages = singlePage ?? buildPages(canPage: true);
    Widget buildPositionIndicator({double opacity = 1.0}) => IgnorePointer(
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: _ActiveSessionIndicator(
            sessions: visibleSessions,
            indexListenable: _indicatorIndex,
            opacity: opacity,
          ),
        ),
      ),
    );
    if (landscapeBar) {
      final theme = Theme.of(context);
      final windows = theme.platform == TargetPlatform.windows;
      final outline = theme.colorScheme.outlineVariant;
      final soften =
          windows &&
          !MediaQuery.highContrastOf(context) &&
          !AppDesignTokens.of(context).highContrast;
      return DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: soften ? outline.withValues(alpha: 0.42) : outline,
            ),
          ),
        ),
        child: SizedBox(
          height: landscapePlaybackHeight,
          child: !windows || visibleSessions.length < 2
              ? pages
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    pages,
                    Positioned(
                      right: _windowsBarInset,
                      bottom: 3,
                      width: _windowsControlsWidth,
                      child: buildPositionIndicator(),
                    ),
                  ],
                ),
        ),
      );
    }
    if (classicBar) {
      return SizedBox(
        height: kActiveSessionCarouselClassicBarHeight,
        child: visibleSessions.length < 2
            ? pages
            : Stack(
                fit: StackFit.expand,
                children: [
                  pages,
                  PositionedDirectional(
                    start: 12,
                    end: 12,
                    bottom: 2,
                    child: buildPositionIndicator(),
                  ),
                ],
              ),
      );
    }
    final narrowPages = widget.retainDockPages
        ? singlePage ?? buildPages(canPage: false)
        : null;
    final carousel = SizedBox(
      height: dockPresentation
          ? kActiveSessionCarouselDockHeight
          : kActiveSessionCarouselCapsuleHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final totalWidth = constraints.maxWidth;
          _isNarrowDock = embedded && totalWidth < _expandedDockThreshold;
          // Other round docks can render just their focused cover.
          if (requestsCircularCover || (_isNarrowDock && narrowPages == null)) {
            return roundCard;
          }
          final indicatorOpacity =
              ((totalWidth - _expandedDockThreshold) /
                      kActiveSessionCarouselDockHeight)
                  .clamp(0.0, 1.0);
          return Stack(
            fit: StackFit.expand,
            children: [
              _isNarrowDock ? narrowPages! : pages,
              if (!_isNarrowDock &&
                  !compact &&
                  visibleSessions.length > 1 &&
                  (!widget.retainDockPages || indicatorOpacity > 0))
                PositionedDirectional(
                  start: 12,
                  end: 12,
                  bottom: 7,
                  child: buildPositionIndicator(
                    opacity: widget.retainDockPages && indicatorOpacity < 1
                        ? indicatorOpacity
                        : 1.0,
                  ),
                ),
            ],
          );
        },
      ),
    );
    if (!embedded || Theme.of(context).platform != TargetPlatform.windows) {
      return carousel;
    }
    return _DockHover(
      sessions: visibleSessions,
      index: _indicatorIndex,
      child: carousel,
    );
  }
}

class _ActiveSessionPageTransform extends StatelessWidget {
  const _ActiveSessionPageTransform({
    required this.pageListenable,
    required this.index,
    required this.child,
    required this.enabled,
  });

  final ValueListenable<double> pageListenable;
  final int index;
  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final animateScale = AppInteractionEffects.of(context).animateDecorativeScale;
    final padding = enabled
        ? const EdgeInsets.symmetric(horizontal: 2)
        : EdgeInsets.zero;
    if (!animateScale) return Padding(padding: padding, child: child);
    return Padding(
      padding: padding,
      child: _SessionCardTransform(
        page: enabled ? pageListenable : null,
        index: index,
        child: child,
      ),
    );
  }
}

class _SessionCardTransform extends SingleChildRenderObjectWidget {
  const _SessionCardTransform({
    required this.page,
    required this.index,
    required super.child,
  });

  final ValueListenable<double>? page;
  final int index;

  @override
  _RenderSessionCardTransform createRenderObject(BuildContext context) =>
      _RenderSessionCardTransform(page, index);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSessionCardTransform renderObject,
  ) {
    renderObject.update(page, index);
  }
}

class _RenderSessionCardTransform extends RenderTransform {
  _RenderSessionCardTransform(this._page, this._index)
    : super(transform: Matrix4.identity(), alignment: Alignment.center);

  ValueListenable<double>? _page;
  int _index;
  double _distance = 0;

  void update(ValueListenable<double>? page, int index) {
    if (!identical(page, _page)) {
      if (attached) _page?.removeListener(_sync);
      _page = page;
      if (attached) _page?.addListener(_sync);
    }
    _index = index;
    _sync();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _page?.addListener(_sync);
    _sync();
  }

  @override
  void detach() {
    _page?.removeListener(_sync);
    super.detach();
  }

  void _sync() {
    final page = _page;
    final distance = page == null
        ? 0.0
        : (_index - page.value).abs().clamp(0.0, 1.0);
    if (distance == _distance) return;
    _distance = distance;
    final scale = 1 - 0.028 * distance;
    transform = Matrix4.diagonal3Values(scale, scale, 1)
      ..setTranslationRaw(0, 2.5 * distance, 0);
  }
}
