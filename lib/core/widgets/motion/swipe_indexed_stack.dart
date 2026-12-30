part of '../app_transitions.dart';

class AppFadeThroughIndexedStack extends StatefulWidget {
  const AppFadeThroughIndexedStack.lazy({
    super.key,
    required this.indexListenable,
    required this.itemCount,
    required this.itemBuilder,
    this.wrapItem,
    this.itemIds,
    this.contentRevision,
    this.separateHeader = false,
    this.prepareAdjacentPages = false,
    this.prepareUnvisitedPages = false,
    this.duration = kAppFadeDuration,
    this.onIndexSelected,
    this.onDragPositionChanged,
    this.onTransitionCompleted,
  });

  final ValueListenable<int> indexListenable;
  int get index => indexListenable.value;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Receives true for items that are visible or preparing to become visible.
  final Widget Function(Widget child, bool visible)? wrapItem;

  /// Stable identities for items that can move when the destination list changes.
  final List<Object>? itemIds;

  /// Changed builder inputs are applied when retained pages become visible.
  /// Leave null to keep the initial widgets across parent rebuilds.
  final Object? contentRevision;
  final bool separateHeader;

  /// Prepares adjacent swipe destinations one at a time during UI idle.
  final bool prepareAdjacentPages;

  /// Prepares unvisited destinations after the neighboring ones during UI idle.
  final bool prepareUnvisitedPages;

  final Duration duration;
  final ValueChanged<int>? onIndexSelected;
  final ValueChanged<double?>? onDragPositionChanged;
  final ValueChanged<int>? onTransitionCompleted;

  @override
  State<AppFadeThroughIndexedStack> createState() =>
      _AppFadeThroughIndexedStackState();
}

class _AppFadeThroughIndexedStackState extends State<AppFadeThroughIndexedStack>
    with SingleTickerProviderStateMixin {
  static final SpringDescription _swipeSpring =
      SpringDescription.withDampingRatio(mass: 1.0, stiffness: 520.0);

  late final AnimationController _controller;
  final ProxyAnimation _progress = ProxyAnimation();
  late Animation<double> _headerProgress;
  late Animation<double> _reverseProgress;
  final ValueNotifier<int> _classicHeaderTick = ValueNotifier<int>(0);
  late final Animation<double> _classicIncomingHeaderOpacity;
  late final Animation<double> _classicOutgoingHeaderOpacity;
  late final List<Animation<Offset>> _incomingPositions;
  late final List<Animation<Offset>> _outgoingPositions;
  late int _currentIndex;
  late int _targetIndex;
  int _transitionDirection = 1;
  bool _isAnimating = false;
  bool _isDragging = false;
  double _dragDeltaPx = 0.0;
  final ValueNotifier<Offset> _rubberBandOffset = ValueNotifier(Offset.zero);
  late final Animation<Offset> _rubberBandAnimation =
      Animation.fromValueListenable(_rubberBandOffset);
  double _rubberBandStart = 0.0;
  int? _completingSwipeTarget;
  double? _lastNotifiedDragPosition;
  late List<Widget?> _lazyChildren;
  final Set<int> _dirtyChildren = {};
  late List<GlobalKey> _pageKeys;
  final Object _transitionInteraction = Object();
  final _headerViewport = GlobalKey();
  Listenable? _cachedParentHeaderAnimation;
  Listenable? _cachedMergedHeaderAnimation;
  final Set<int> _preparedPages = {};
  BoxConstraints? _preparedConstraints;
  int? _pendingIndex;
  int? _warmingIndex;
  late final String _pageWarmupKey = 'swipe_prepare_${identityHashCode(this)}';

  int get _itemCount => widget.itemCount;

  @override
  void initState() {
    super.initState();
    _currentIndex = _safeIndex(widget.indexListenable.value);
    _targetIndex = _currentIndex;
    _lazyChildren = List<Widget?>.filled(_itemCount, null);
    _pageKeys = List<GlobalKey>.generate(_itemCount, (_) => GlobalKey());
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      reverseDuration: widget.duration,
    )..addStatusListener(_handleStatusChanged);
    _controller.value = 1;
    _usePageSwitchCurve();
    _classicIncomingHeaderOpacity = _ClassicHeaderStepAnimation(
      parent: _controller,
      listenable: _classicHeaderTick,
      evaluate: () => _showClassicIncomingHeader ? 1.0 : 0.0,
    );
    _classicOutgoingHeaderOpacity = _ClassicHeaderStepAnimation(
      parent: _controller,
      listenable: _classicHeaderTick,
      evaluate: () => _showClassicIncomingHeader ? 0.0 : 1.0,
    );
    _incomingPositions = [
      for (final direction in [-1.0, 1.0])
        _progress.drive(Tween(begin: Offset(direction, 0), end: Offset.zero)),
    ];
    _outgoingPositions = [
      for (final direction in [-1.0, 1.0])
        _progress.drive(Tween(begin: Offset.zero, end: Offset(-direction, 0))),
    ];
    widget.indexListenable.addListener(_handleIndexChanged);
  }

  @override
  void didUpdateWidget(covariant AppFadeThroughIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
      _controller.reverseDuration = widget.duration;
    }
    if (!identical(oldWidget.indexListenable, widget.indexListenable)) {
      oldWidget.indexListenable.removeListener(_handleIndexChanged);
      widget.indexListenable.addListener(_handleIndexChanged);
    }
    final itemsChanged =
        _itemCount != oldWidget.itemCount ||
        !listEquals(widget.itemIds, oldWidget.itemIds);
    if (itemsChanged) {
      _resetLazyChildren(oldWidget);
    } else if (widget.contentRevision != oldWidget.contentRevision) {
      for (var index = 0; index < _itemCount; index++) {
        if (_lazyChildren[index] != null) {
          _dirtyChildren.add(index);
          _preparedPages.remove(index);
        }
      }
    }
    if (!itemsChanged &&
        !identical(oldWidget.indexListenable, widget.indexListenable)) {
      _syncIndexChanged(inBuild: true);
    }
    if (widget.duration == Duration.zero &&
        (_isAnimating || _pendingIndex != null)) {
      _switchImmediately(
        _safeIndex(widget.indexListenable.value),
        inBuild: true,
      );
    }
    if (!widget.prepareAdjacentPages) _warmingIndex = null;
    _scheduleIdlePagePreparation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Hidden stacks have muted tickers. Finish immediately so a restore or
    // enclosing navigation cannot leave the global navigation lock held.
    if ((!TickerMode.valuesOf(context).enabled ||
            MediaQuery.disableAnimationsOf(context)) &&
        (_isAnimating || _isDragging || _pendingIndex != null)) {
      _switchImmediately(
        _safeIndex(widget.indexListenable.value),
        inBuild: true,
      );
    }
    if (!_animateSwipeEnabled) _warmingIndex = null;
    _scheduleIdlePagePreparation();
  }

  bool get _isInBuildPhase =>
      SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks;

  void _notifyDragPosition(double? value, {bool deferIfBuilding = false}) {
    if (_lastNotifiedDragPosition == value) return;
    _lastNotifiedDragPosition = value;
    if (deferIfBuilding || _isInBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _lastNotifiedDragPosition != value) return;
        widget.onDragPositionChanged?.call(value);
      });
      return;
    }
    widget.onDragPositionChanged?.call(value);
  }

  void _notifyTransitionCompleted(int index, {bool deferIfBuilding = false}) {
    if (deferIfBuilding || _isInBuildPhase) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _isAnimating ||
            _pendingIndex != null ||
            _currentIndex != index) {
          return;
        }
        widget.onTransitionCompleted?.call(index);
      });
      return;
    }
    widget.onTransitionCompleted?.call(index);
  }

  void _clearSwipeState({bool deferNotifications = false}) {
    _isDragging = false;
    _dragDeltaPx = 0.0;
    _rubberBandStart = 0.0;
    _completingSwipeTarget = null;
    if (deferNotifications || _isInBuildPhase) {
      if (_rubberBandOffset.value != Offset.zero) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _isDragging || _rubberBandStart != 0.0) return;
          _rubberBandOffset.value = Offset.zero;
        });
      }
      _notifyDragPosition(null, deferIfBuilding: true);
      return;
    }
    _rubberBandOffset.value = Offset.zero;
    _notifyDragPosition(null);
  }

  bool get _showClassicIncomingHeader {
    if (_isDragging) {
      return _headerProgress.value >= 0.5;
    }
    if (_completingSwipeTarget != null) {
      if (_completingSwipeTarget == _currentIndex) return false;
      return _preparedPages.contains(_targetIndex) || _controller.value > 0.0;
    }
    if (_controller.status == AnimationStatus.reverse) {
      return false;
    }
    return _preparedPages.contains(_targetIndex) || _controller.value > 0.0;
  }

  void _notifyClassicHeaderStateChanged({bool inBuild = false}) {
    if (!inBuild && !_isInBuildPhase) {
      _classicHeaderTick.value++;
    }
  }

  void _switchImmediately(int index, {bool inBuild = false}) {
    _controller.stop();
    _clearSwipeState(deferNotifications: inBuild);
    void applyState() {
      _pendingIndex = null;
      _warmingIndex = null;
      _currentIndex = index;
      _targetIndex = index;
      _isAnimating = false;
      _controller.value = 1;
    }

    if (inBuild) {
      applyState();
    } else {
      setState(applyState);
    }
    _notifyClassicHeaderStateChanged(inBuild: inBuild);
    _notifyTransitionCompleted(index, deferIfBuilding: inBuild);
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
  }

  void _resetLazyChildren(AppFadeThroughIndexedStack oldWidget) {
    final previousKeys = _pageKeys;
    final previousChildren = _lazyChildren;
    final previousIndices = <Object, int>{
      for (var index = 0; index < previousChildren.length; index++)
        (oldWidget.itemIds?[index] ?? index): index,
    };
    final indices = List<int?>.generate(
      _itemCount,
      (index) => previousIndices[widget.itemIds?[index] ?? index],
    );
    _lazyChildren = List<Widget?>.generate(_itemCount, (index) {
      final previousIndex = indices[index];
      return previousIndex != null && previousChildren[previousIndex] != null
          ? widget.itemBuilder(context, index)
          : null;
    });
    _pageKeys = List<GlobalKey>.generate(_itemCount, (index) {
      final previousIndex = indices[index];
      return previousIndex == null ? GlobalKey() : previousKeys[previousIndex];
    });
    _controller.stop();
    _clearSwipeState(deferNotifications: true);
    _dirtyChildren.clear();
    _pendingIndex = null;
    _warmingIndex = null;
    _preparedPages.removeWhere(
      (index) => index >= _itemCount || indices[index] != index,
    );
    _isAnimating = false;
    _currentIndex = _safeIndex(widget.indexListenable.value);
    _targetIndex = _currentIndex;
    _controller.value = 1;
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
    _notifyTransitionCompleted(_currentIndex, deferIfBuilding: true);
  }

  int _safeIndex(int index) {
    if (_itemCount == 0) return 0;
    return index.clamp(0, _itemCount - 1);
  }

  bool get _animateSwipeEnabled =>
      widget.duration > Duration.zero &&
      TickerMode.getValuesNotifier(context).value.enabled &&
      !MediaQuery.disableAnimationsOf(context);

  void _usePageSwitchCurve() {
    _headerProgress = _controller.drive(CurveTween(curve: kAppSpringCurve));
    _progress.parent = _headerProgress;
    _reverseProgress = ReverseAnimation(_headerProgress);
  }

  void _animatePageSwitch() {
    _usePageSwitchCurve();
    if (_preparedPages.contains(_targetIndex)) {
      _controller.forward(from: 0);
    } else {
      _controller.animateWith(
        _PreparedPageSimulation(
          duration: widget.duration,
          isPrepared: () => _preparedPages.contains(_targetIndex),
        ),
      );
    }
  }

  bool get _canPreparePageInIdle =>
      widget.prepareAdjacentPages &&
      widget.onIndexSelected != null &&
      _animateSwipeEnabled &&
      !_isAnimating &&
      !_isDragging &&
      _pendingIndex == null &&
      _warmingIndex == null;

  int? _pageToPrepare() {
    for (final index in [_currentIndex + 1, _currentIndex - 1]) {
      if (index >= 0 && index < _itemCount && !_preparedPages.contains(index)) {
        return index;
      }
    }
    if (widget.prepareUnvisitedPages) {
      for (var index = 0; index < _itemCount; index++) {
        if (index != _currentIndex && _lazyChildren[index] == null) return index;
      }
    }
    return null;
  }

  void _scheduleIdlePagePreparation() {
    if (!_canPreparePageInIdle || _pageToPrepare() == null) return;
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _pageWarmupKey,
      priority: 150,
      structural: true,
      commit: () {
        if (!mounted || !_canPreparePageInIdle) return;
        if (_pageToPrepare() case final index?) {
          setState(() => _warmingIndex = index);
        }
      },
    );
  }

  double get _viewportWidth {
    final renderObject = context.findRenderObject();
    return renderObject is RenderBox && renderObject.hasSize
        ? renderObject.size.width
        : 0.0;
  }

  bool _canStartHorizontalSwipe() =>
      mounted &&
      widget.onIndexSelected != null &&
      _itemCount > 1 &&
      !_isAnimating &&
      !_isDragging &&
      _pendingIndex == null &&
      UiInteractionCoordinator.instance.navigationInputAllowed.value;

  void _handleHorizontalSwipeStart() {
    if (!_canStartHorizontalSwipe()) return;
    _completingSwipeTarget = null;
    _dragDeltaPx = 0.0;
    _rubberBandOffset.value = Offset.zero;
    _rubberBandStart = 0.0;
    if (!_animateSwipeEnabled) {
      setState(() => _isDragging = true);
      return;
    }
    _progress.parent = _controller;
    _headerProgress = _controller;
    _reverseProgress = ReverseAnimation(_headerProgress);
    _controller.value = 0;
    UiInteractionCoordinator.instance.beginNavigation(
      _transitionInteraction,
      lockInput: false,
    );
    setState(() {
      _warmingIndex = null;
      _isDragging = true;
      _targetIndex = _currentIndex;
    });
    _notifyClassicHeaderStateChanged();
  }

  void _handleHorizontalSwipeUpdate(double deltaDx) {
    if (!_isDragging || !mounted) return;
    _dragDeltaPx += deltaDx;
    if (!_animateSwipeEnabled) return;
    final width = _viewportWidth;
    if (width <= 0) return;

    final rawFraction = -_dragDeltaPx / width;
    final direction = rawFraction >= 0 ? 1 : -1;
    final candidate = _currentIndex + direction;
    if (candidate < 0 || candidate >= _itemCount) {
      final overscroll = rawFraction.abs();
      final damped = -direction * 0.16 * (1.0 - math.exp(-overscroll * 3.5));
      _notifyDragPosition(_currentIndex.toDouble());
      _controller.value = 0;
      _rubberBandOffset.value = Offset(damped, 0);
      if (_targetIndex != _currentIndex) {
        setState(() {
          _targetIndex = _currentIndex;
        });
      }
      return;
    }

    final progress = rawFraction.abs().clamp(0.0, 1.0);
    final needsStateUpdate =
        _targetIndex != candidate || _transitionDirection != direction;
    _rubberBandOffset.value = Offset.zero;
    _notifyDragPosition(
      (_currentIndex + direction * progress).clamp(
        0.0,
        (_itemCount - 1).toDouble(),
      ),
    );
    // A cold destination gets its layout frame at zero progress. The next
    // visible frame catches up to the drag with both pages already laid out.
    final visibleProgress = _preparedPages.contains(candidate) ? progress : 0.0;
    if (_controller.value != visibleProgress) {
      _controller.value = visibleProgress;
    }
    if (needsStateUpdate) {
      setState(() {
        _targetIndex = candidate;
        _transitionDirection = direction;
      });
    }
  }

  void _handleHorizontalSwipeEnd(
    double velocityPxPerSec, {
    bool cancelled = false,
    int? selectedIndex,
  }) {
    if (!_isDragging || !mounted) return;
    _notifyDragPosition(null);
    final width = _viewportWidth;
    if (!_animateSwipeEnabled || width <= 0) {
      final rawFraction = width > 0 ? -_dragDeltaPx / width : 0.0;
      final vFraction = width > 0 ? -velocityPxPerSec / width : 0.0;
      var direction = 0;
      if (!cancelled && vFraction.abs() >= 1.2) {
        direction = vFraction > 0 ? 1 : -1;
      } else if (!cancelled && rawFraction.abs() >= 0.35) {
        direction = rawFraction > 0 ? 1 : -1;
      }
      final next = (_currentIndex + direction).clamp(0, _itemCount - 1);
      setState(() {
        _isDragging = false;
        _dragDeltaPx = 0.0;
        _rubberBandOffset.value = Offset.zero;
        _targetIndex = _currentIndex;
      });
      if (next != _currentIndex) {
        widget.onIndexSelected?.call(next);
      }
      UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
      return;
    }

    if (_targetIndex == _currentIndex) {
      final currentRubberBand = _rubberBandOffset.value.dx;
      if (currentRubberBand.abs() < 0.001) {
        setState(() {
          _isDragging = false;
          _dragDeltaPx = 0.0;
          _rubberBandOffset.value = Offset.zero;
          _controller.value = 1;
        });
        UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
        _scheduleIdlePagePreparation();
        return;
      }
      _rubberBandStart = currentRubberBand;
      _completingSwipeTarget = _currentIndex;
      setState(() {
        _isDragging = false;
        _dragDeltaPx = 0.0;
        _rubberBandOffset.value = Offset.zero;
        _isAnimating = true;
      });
      _controller.animateWith(
        SpringSimulation(
          _swipeSpring,
          1.0,
          0.0,
          0.0,
          tolerance: const Tolerance(velocity: 0.01),
        ),
      );
      return;
    }

    final p = _controller.value.clamp(0.0, 1.0);
    final targetPrepared = _preparedPages.contains(_targetIndex);
    final dragProgress = targetPrepared
        ? p
        : (_dragDeltaPx / width).abs().clamp(0.0, 1.0);
    final vProgress = (-velocityPxPerSec * _transitionDirection) / width;
    final shouldCommit =
        !cancelled &&
        (vProgress >= 1.2 || (dragProgress >= 0.35 && vProgress > -0.6));
    var commitTarget =
        selectedIndex ?? (shouldCommit ? _targetIndex : _currentIndex);
    setState(() {
      _isDragging = false;
      _dragDeltaPx = 0.0;
      _rubberBandOffset.value = Offset.zero;
      _rubberBandStart = 0.0;
      _isAnimating = true;
      _completingSwipeTarget = commitTarget;
    });
    if (selectedIndex == null &&
        shouldCommit &&
        widget.onIndexSelected != null) {
      widget.onIndexSelected!(commitTarget);
      if (!mounted) return;
      if (widget.indexListenable.value != commitTarget) {
        commitTarget = _currentIndex;
        _completingSwipeTarget = _currentIndex;
      }
    }
    _notifyClassicHeaderStateChanged();
    final endValue = commitTarget == _targetIndex ? 1.0 : 0.0;
    if (!targetPrepared) {
      // The entire gesture can arrive before the layout frame is drawn.
      if (endValue == 0) {
        _completeTransition(commitTarget);
      } else {
        _animatePageSwitch();
      }
      return;
    }
    _controller.animateWith(
      _PageSwipeSpringSimulation(
        _swipeSpring,
        p,
        endValue,
        vProgress.clamp(-8.0, 8.0),
      ),
    );
  }

  void _handleHorizontalSwipeCancel() =>
      _handleHorizontalSwipeEnd(0.0, cancelled: true);

  void _handleIndexChanged() => _syncIndexChanged();

  void _syncIndexChanged({bool inBuild = false}) {
    if (!mounted || _itemCount == 0) return;
    void applyState(VoidCallback update) {
      if (inBuild) {
        update();
      } else {
        setState(update);
      }
    }

    final nextIndex = _safeIndex(widget.indexListenable.value);
    if (_isDragging) {
      if (nextIndex == _targetIndex &&
          nextIndex != _currentIndex &&
          _animateSwipeEnabled) {
        _handleHorizontalSwipeEnd(0, selectedIndex: nextIndex);
        return;
      }
      _clearSwipeState(deferNotifications: inBuild);
      _controller.stop();
      _targetIndex = _currentIndex;
      if (nextIndex == _currentIndex) {
        _switchImmediately(nextIndex, inBuild: inBuild);
        return;
      }
    }
    if (_completingSwipeTarget case final swipeTarget?) {
      // A settling swipe still owns its endpoint, including cancelled swipes.
      applyState(
        () => _pendingIndex = nextIndex == swipeTarget ? null : nextIndex,
      );
      return;
    }
    if (_pendingIndex != null) applyState(() => _pendingIndex = null);
    if (nextIndex == _targetIndex) {
      if (_isAnimating && !_controller.status.isForwardOrCompleted) {
        _controller.forward();
      }
      return;
    }
    UiInteractionCoordinator.instance.beginNavigation(
      _transitionInteraction,
      lockInput: false,
    );
    if (widget.duration == Duration.zero ||
        !TickerMode.getValuesNotifier(context).value.enabled ||
        MediaQuery.disableAnimationsOf(context)) {
      _switchImmediately(nextIndex, inBuild: inBuild);
      return;
    }
    _warmingIndex = null;

    // Skip a superseded target if it has not entered the viewport yet.
    if (_isAnimating && _controller.value == 0 && nextIndex != _currentIndex) {
      _controller.stop();
      _isAnimating = false;
    }

    if (_isAnimating) {
      if (nextIndex == _currentIndex) {
        _controller.reverse().then<void>((_) {
          if (mounted && _controller.status == AnimationStatus.dismissed) {
            _completeTransition(_currentIndex);
          }
        });
        return;
      }
      final direction = nextIndex > _currentIndex ? 1 : -1;
      if (direction == _transitionDirection ||
          !_preparedPages.contains(nextIndex)) {
        // Keep both visible pages moving while preparing a cold destination.
        // A destination on the same side waits for the visible one to settle.
        applyState(() => _pendingIndex = nextIndex);
        return;
      }
      // Swap the visible source when the new destination is on the other side.
      // Re-anchor slide and header animations from their exact current values.
      final slideAnchor = (1.0 - _progress.value).clamp(0.0, 1.0);
      final fadeAnchor = (1.0 - _headerProgress.value).clamp(0.0, 1.0);
      _progress.parent = _controller.drive(
        Tween<double>(
          begin: slideAnchor,
          end: 1.0,
        ).chain(CurveTween(curve: kAppSpringCurve)),
      );
      _headerProgress = _controller.drive(
        Tween<double>(
          begin: fadeAnchor,
          end: 1.0,
        ).chain(CurveTween(curve: kAppSpringCurve)),
      );
      _reverseProgress = ReverseAnimation(_headerProgress);
      applyState(() {
        _currentIndex = _targetIndex;
        _targetIndex = nextIndex;
        _transitionDirection = direction;
      });
      _notifyClassicHeaderStateChanged(inBuild: inBuild);
      _controller.forward(from: 0);
      return;
    }

    if (nextIndex == _currentIndex) {
      applyState(() {
        _targetIndex = nextIndex;
        _isAnimating = false;
        _controller.value = 1;
      });
      _notifyClassicHeaderStateChanged(inBuild: inBuild);
      _notifyTransitionCompleted(_currentIndex, deferIfBuilding: inBuild);
      UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
      return;
    }

    applyState(() {
      _targetIndex = nextIndex;
      _transitionDirection = _targetIndex > _currentIndex ? 1 : -1;
      _isAnimating = true;
    });
    _notifyClassicHeaderStateChanged(inBuild: inBuild);
    _animatePageSwitch();
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _completeTransition(_completingSwipeTarget ?? _targetIndex);
    }
  }

  void _completeTransition(int index) {
    if (!_isAnimating || !mounted) return;
    final pendingIndex = _pendingIndex;
    setState(() {
      _currentIndex = index;
      _targetIndex = index;
      _pendingIndex = null;
      _isAnimating = false;
      _rubberBandOffset.value = Offset.zero;
      _rubberBandStart = 0.0;
      _completingSwipeTarget = null;
      _controller.value = 1;
    });
    _notifyClassicHeaderStateChanged();
    if (pendingIndex != null && pendingIndex != index) {
      _syncIndexChanged();
      return;
    }
    _notifyTransitionCompleted(index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isAnimating && !_isDragging) {
        UiInteractionCoordinator.instance.cancelNavigation(
          _transitionInteraction,
        );
        if (mounted) _scheduleIdlePagePreparation();
      }
    });
  }

  Widget _childAt(int index) {
    final visible =
        index == _currentIndex ||
        index == _targetIndex ||
        index == _pendingIndex ||
        index == _warmingIndex;
    if (!visible) {
      return _lazyChildren[index] ?? const SizedBox.shrink();
    }
    // Retain hidden elements, but apply changed query/selection inputs only
    // when they become visible, before their preparation layout.
    if (_dirtyChildren.remove(index)) {
      _lazyChildren[index] = widget.itemBuilder(context, index);
    }
    return _lazyChildren[index] ??= widget.itemBuilder(context, index);
  }

  @override
  void dispose() {
    widget.indexListenable.removeListener(_handleIndexChanged);
    UiInteractionCoordinator.instance.cancelCommit(_pageWarmupKey);
    UiInteractionCoordinator.instance.cancelNavigation(_transitionInteraction);
    _rubberBandOffset.dispose();
    _classicHeaderTick.dispose();
    _controller.dispose();
    super.dispose();
  }

  Widget _pageHost({
    required Widget child,
    required bool visible,
    required bool preparing,
    required bool warming,
  }) {
    final interactive =
        visible &&
        !preparing &&
        !_isDragging &&
        !_isAnimating &&
        _pendingIndex == null;
    return _OffstageMediaQueryFreeze(
      offstage: !visible,
      child: _AppPageOffstage(
        offstage: !visible,
        prepareLayout: warming,
        onVisibleLayout: _handleVisiblePageLayout,
        child: TickerMode(
          enabled: interactive,
          child: ExcludeFocus(
            excluding: !interactive,
            child: ExcludeSemantics(
              excluding: !interactive,
              child: IgnorePointer(ignoring: !interactive, child: child),
            ),
          ),
        ),
      ),
    );
  }

  Widget _animatedPage({
    required int index,
    required bool outgoing,
    required bool incoming,
  }) {
    final warming = index == _warmingIndex;
    final preparing =
        index == _pendingIndex &&
        index != _currentIndex &&
        index != _targetIndex &&
        !_preparedPages.contains(index);
    final transitioning =
        (_isDragging || _isAnimating) && _targetIndex != _currentIndex;
    final rubberBanding =
        (_isDragging && _targetIndex == _currentIndex) ||
        (_isAnimating && _rubberBandStart != 0.0);
    final visible =
        preparing ||
        outgoing ||
        incoming ||
        (!transitioning && index == _currentIndex);
    if ((visible || warming) && !_preparedPages.contains(index)) {
      final pageKey = _pageKeys[index];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || index >= _itemCount || _pageKeys[index] != pageKey) {
          return;
        }
        final boundary = pageKey.currentContext?.findRenderObject();
        if (boundary is! RenderBox || !boundary.hasSize) return;
        _preparedPages.add(index);
        _notifyClassicHeaderStateChanged();
        if (_warmingIndex == index) {
          setState(() => _warmingIndex = null);
          _scheduleIdlePagePreparation();
        } else if (_isDragging && _targetIndex == index) {
          _handleHorizontalSwipeUpdate(0);
        } else if (_pendingIndex == index) {
          _handleIndexChanged();
        }
      });
    }
    final child = _childAt(index);
    final page = _pageHost(
      child: widget.wrapItem?.call(child, visible || warming) ?? child,
      visible: visible,
      preparing: preparing,
      warming: warming,
    );
    final id = widget.itemIds?[index];
    final key = id == null
        ? ValueKey<String>('app_indexed_page_$index')
        : ValueKey<Object>(id);
    if (widget.duration == Duration.zero) {
      return KeyedSubtree(
        key: key,
        child: RepaintBoundary(key: _pageKeys[index], child: page),
      );
    }
    final isClassic = AppDesignTokens.of(context).isClassicHeaderBarStyle;
    final animation = preparing
        ? const AlwaysStoppedAnimation<double>(0)
        : outgoing || incoming
        ? _controller
        : const AlwaysStoppedAnimation<double>(1);
    final opacity = preparing
        ? const AlwaysStoppedAnimation<double>(0)
        : outgoing
        ? (isClassic ? _classicOutgoingHeaderOpacity : _reverseProgress)
        : incoming
        ? (isClassic ? _classicIncomingHeaderOpacity : _headerProgress)
        : const AlwaysStoppedAnimation<double>(1);
    final directionIndex = _transitionDirection < 0 ? 0 : 1;
    final Animation<Offset> position;
    if (preparing) {
      position = _transitionDirection < 0
          ? const AlwaysStoppedAnimation<Offset>(Offset(-1, 0))
          : const AlwaysStoppedAnimation<Offset>(Offset(1, 0));
    } else if (rubberBanding && index == _currentIndex) {
      position = _isDragging
          ? _rubberBandAnimation
          : _controller.drive(
              Tween<Offset>(
                begin: Offset.zero,
                end: Offset(_rubberBandStart, 0),
              ),
            );
    } else if (incoming) {
      position = _incomingPositions[directionIndex];
    } else if (outgoing) {
      position = _outgoingPositions[directionIndex];
    } else {
      position = const AlwaysStoppedAnimation<Offset>(Offset.zero);
    }
    if (!widget.separateHeader) {
      return KeyedSubtree(
        key: key,
        child: AppSlideTransition(
          position: position,
          child: RepaintBoundary(key: _pageKeys[index], child: page),
        ),
      );
    }
    final parentMotion = context
        .dependOnInheritedWidgetOfExactType<_AppPageMotionScope>();
    final parentHeaderAnimation = parentMotion?.headerAnimation;
    final headerAnimation = parentHeaderAnimation == null
        ? _controller
        : identical(_cachedParentHeaderAnimation, parentHeaderAnimation) &&
              _cachedMergedHeaderAnimation != null
        ? _cachedMergedHeaderAnimation!
        : (_cachedMergedHeaderAnimation = Listenable.merge([
            _controller,
            _cachedParentHeaderAnimation = parentHeaderAnimation,
          ]));
    final pageTransitioning = outgoing || incoming || preparing;
    final parentOpacity = parentMotion?.slidingHeaderOpacity;
    var slidingHeaderOpacity = opacity;
    if (visible && parentOpacity != null) {
      slidingHeaderOpacity = pageTransitioning
          ? _MultiplyAnimation(opacity, parentOpacity)
          : parentOpacity;
    }
    return KeyedSubtree(
      key: key,
      child: _AppPageMotionScope(
        headerAnimation: headerAnimation,
        slidingHeaderOpacity: slidingHeaderOpacity,
        headerViewport: parentMotion?.headerViewport ?? _headerViewport,
        isTransitioning: () =>
            pageTransitioning || (parentMotion?.isTransitioning() ?? false),
        configuration: (
          animation,
          outgoing,
          incoming,
          preparing,
          opacity,
          visible,
          pageTransitioning ? _transitionDirection : 0,
          isClassic,
          parentMotion?.configuration,
        ),
        contentBuilder: (context, content) {
          final animated = AppSlideTransition(
            position: position,
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: RepaintBoundary(child: content),
            ),
          );
          // A nested retained stack owns its own switch, while its body still
          // participates when an enclosing navigation stack changes pages.
          return parentMotion?.contentBuilder(context, animated) ?? animated;
        },
        headerBuilder: (context, header) {
          final faded = AppPreparedFadeTransition(
            opacity: opacity,
            child: header,
          );
          return parentMotion?.headerBuilder(context, faded) ?? faded;
        },
        child: RepaintBoundary(key: _pageKeys[index], child: page),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_itemCount == 0) return const SizedBox.shrink();
    final transitioning =
        (_isDragging || _isAnimating) && _targetIndex != _currentIndex;
    final paintOrder = <int>[
      for (var index = 0; index < _itemCount; index++)
        if (index != _currentIndex &&
            index != _targetIndex &&
            index != _pendingIndex &&
            index != _warmingIndex &&
            _lazyChildren[index] != null)
          index,
      _currentIndex,
      if (transitioning) _targetIndex,
      if (_pendingIndex != null &&
          _pendingIndex != _targetIndex &&
          _pendingIndex != _currentIndex)
        _pendingIndex!,
      ?_warmingIndex,
    ];
    final pages = IgnorePointer(
      ignoring: _isDragging || _isAnimating || _pendingIndex != null,
      child: ClipRect(
        key: _headerViewport,
        child: Stack(
          fit: StackFit.expand,
          children: paintOrder
              .map(
                (index) => _animatedPage(
                  index: index,
                  outgoing: transitioning && index == _currentIndex,
                  incoming: transitioning && index == _targetIndex,
                ),
              )
              .toList(growable: false),
        ),
      ),
    );
    final interactivePages = widget.onIndexSelected != null && _itemCount > 1
        ? RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            gestures: <Type, GestureRecognizerFactory>{
              _AppHorizontalPageSwipeRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _AppHorizontalPageSwipeRecognizer
                  >(
                    () => _AppHorizontalPageSwipeRecognizer(
                      canStart: _canStartHorizontalSwipe,
                      onStart: _handleHorizontalSwipeStart,
                      onUpdate: _handleHorizontalSwipeUpdate,
                      onEnd: _handleHorizontalSwipeEnd,
                      onCancel: _handleHorizontalSwipeCancel,
                    ),
                    (instance) {
                      instance
                        ..canStart = _canStartHorizontalSwipe
                        ..onStart = _handleHorizontalSwipeStart
                        ..onUpdate = _handleHorizontalSwipeUpdate
                        ..onEnd = _handleHorizontalSwipeEnd
                        ..onCancel = _handleHorizontalSwipeCancel;
                    },
                  ),
            },
            child: pages,
          )
        : pages;
    return context
                .findAncestorRenderObjectOfType<_RenderPageTransitionHost>() ==
            null
        ? AppPageTransitionHost(child: interactivePages)
        : interactivePages;
  }

  bool _layoutPrepareScheduled = false;

  void _handleVisiblePageLayout(BoxConstraints constraints) {
    // Hidden pages retain their old layout. After a resize, prepare them at
    // the new size before consuming their visible animation time.
    if (_preparedConstraints != constraints) {
      _preparedConstraints = constraints;
      _preparedPages.removeWhere(
        (index) =>
            index != _currentIndex &&
            index != _targetIndex &&
            index != _pendingIndex,
      );
      if (widget.prepareAdjacentPages && !_layoutPrepareScheduled) {
        _layoutPrepareScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _layoutPrepareScheduled = false;
          if (mounted) _scheduleIdlePagePreparation();
        });
      }
    }
  }
}

class _AppHorizontalPageSwipeRecognizer extends OneSequenceGestureRecognizer {
  _AppHorizontalPageSwipeRecognizer({
    required this.canStart,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    this.allowLeft = true,
  }) : super(
         supportedDevices: const <PointerDeviceKind>{
           PointerDeviceKind.touch,
           PointerDeviceKind.stylus,
           PointerDeviceKind.invertedStylus,
         },
       );

  bool Function() canStart;
  VoidCallback onStart;
  ValueChanged<double> onUpdate;
  ValueChanged<double> onEnd;
  VoidCallback onCancel;
  bool allowLeft;

  int? _pointer;
  Offset _startPosition = Offset.zero;
  Offset _lastPosition = Offset.zero;
  bool _wonArena = false;
  bool _dragStarted = false;
  double _touchSlop = kTouchSlop;
  VelocityTracker? _velocityTracker;

  bool _allowsDirection(double dx) => dx > 0 || (dx < 0 && allowLeft);

  bool get _hasHorizontalThreshold {
    final total = _lastPosition - _startPosition;
    if (!_allowsDirection(total.dx)) return false;
    final absDx = total.dx.abs();
    final absDy = total.dy.abs();
    return absDx >= _touchSlop * 1.25 && absDx > absDy * 1.5;
  }

  void _beginDrag(double initialDeltaDx) {
    if (_dragStarted || !_wonArena) return;
    if (!canStart()) {
      stopTrackingPointer(_pointer!);
      return;
    }
    _dragStarted = true;
    onStart();
    if (initialDeltaDx != 0.0) {
      onUpdate(initialDeltaDx);
    }
  }

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (!super.isPointerAllowed(event)) return false;
    if (_pointer != null) return false;
    return canStart();
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _startPosition = event.position;
    _lastPosition = event.position;
    _wonArena = false;
    _dragStarted = false;
    _touchSlop = computeHitSlop(event.kind, gestureSettings);
    _velocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      _velocityTracker?.addPosition(event.timeStamp, event.position);
      final delta = event.position - _lastPosition;
      _lastPosition = event.position;
      if (_dragStarted) {
        onUpdate(delta.dx);
        return;
      }
      final total = event.position - _startPosition;
      final absDx = total.dx.abs();
      final absDy = total.dy.abs();
      if (absDy >= _touchSlop && absDy >= absDx * 1.15) {
        if (!_wonArena) {
          resolve(GestureDisposition.rejected);
        }
        stopTrackingPointer(event.pointer);
        return;
      }
      if (!_allowsDirection(total.dx)) {
        if (absDx >= _touchSlop && absDx > absDy * 1.5) {
          if (!_wonArena) {
            resolve(GestureDisposition.rejected);
          }
          stopTrackingPointer(event.pointer);
        }
        return;
      }
      // Require slightly more horizontal travel than standard touch slop so
      // child horizontal scrollables and sliders always claim their arena first.
      if (absDx >= _touchSlop * 1.25 && absDx > absDy * 1.5) {
        if (!_wonArena) {
          resolve(GestureDisposition.accepted);
        } else {
          _beginDrag(total.dx);
        }
      }
    } else if (event is PointerUpEvent) {
      final wasStarted = _dragStarted;
      final velocity = wasStarted
          ? (_velocityTracker?.getVelocity().pixelsPerSecond.dx ?? 0.0)
          : 0.0;
      if (!_wonArena) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
      if (wasStarted) onEnd(velocity);
    } else if (event is PointerCancelEvent) {
      final wasStarted = _dragStarted;
      if (!_wonArena) {
        resolve(GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
      if (wasStarted) onCancel();
    }
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer || _wonArena) return;
    _wonArena = true;
    if (_hasHorizontalThreshold) {
      _beginDrag(_lastPosition.dx - _startPosition.dx);
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    final wasStarted = _dragStarted;
    stopTrackingPointer(pointer);
    if (wasStarted) onCancel();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointer = null;
    _wonArena = false;
    _dragStarted = false;
    _velocityTracker = null;
  }

  @override
  void dispose() {
    _pointer = null;
    _velocityTracker = null;
    super.dispose();
  }

  @override
  String get debugDescription => 'app horizontal page swipe';
}

class _OffstageMediaQueryFreeze extends StatefulWidget {
  const _OffstageMediaQueryFreeze({
    required this.offstage,
    required this.child,
  });

  final bool offstage;
  final Widget child;

  @override
  State<_OffstageMediaQueryFreeze> createState() =>
      _OffstageMediaQueryFreezeState();
}

class _OffstageMediaQueryFreezeState extends State<_OffstageMediaQueryFreeze> {
  MediaQueryData? _frozenData;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData? effectiveData;
    if (!widget.offstage || _frozenData == null) {
      final live = MediaQuery.maybeOf(context);
      if (live != null) {
        _frozenData = live;
      }
      effectiveData = live;
    } else {
      effectiveData = _frozenData;
    }
    if (effectiveData == null) return widget.child;
    return MediaQuery(data: effectiveData, child: widget.child);
  }
}

class _AppPageOffstage extends Offstage {
  const _AppPageOffstage({
    required super.offstage,
    required this.prepareLayout,
    required this.onVisibleLayout,
    required super.child,
  });

  final bool prepareLayout;
  final ValueChanged<BoxConstraints> onVisibleLayout;

  @override
  RenderOffstage createRenderObject(BuildContext context) =>
      _RenderAppPageOffstage(
        offstage: offstage,
        prepareLayout: prepareLayout,
        onVisibleLayout: onVisibleLayout,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAppPageOffstage renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject
      ..prepareLayout = prepareLayout
      ..onVisibleLayout = onVisibleLayout;
  }
}

class _RenderAppPageOffstage extends RenderOffstage {
  _RenderAppPageOffstage({
    required super.offstage,
    required bool prepareLayout,
    required this.onVisibleLayout,
  }) : _prepareLayout = prepareLayout;

  bool _prepareLayout;
  set prepareLayout(bool value) {
    if (_prepareLayout == value) return;
    _prepareLayout = value;
    if (offstage && value) markNeedsLayout();
  }

  ValueChanged<BoxConstraints> onVisibleLayout;

  @override
  void performLayout() {
    // RenderOffstage normally lays out its child even when hidden. Retain the
    // element tree (scroll, expansion and provider state) without traversing a
    // cached list on each frame or window resize. Activation lays it out using
    // the latest constraints before painting or accepting input.
    if (!offstage) onVisibleLayout(constraints);
    if (!offstage || _prepareLayout) super.performLayout();
  }
}
