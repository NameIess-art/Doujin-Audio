import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/presentation/app_presentation_providers.dart';
import '../../../app/presentation/app_orientation_controller.dart';
import '../../../app/presentation/windows_window_title_bar.dart';
import '../../../app/state/app_runtime_providers.dart';
import '../../../app/theme/app_styles.dart';
import '../../../app/theme/app_design_tokens.dart';
import '../../../core/media/path_matcher.dart';
import '../../../core/ui/ui_interaction_coordinator.dart';
import '../../../core/widgets/app_feedback.dart';
import '../../../core/widgets/app_buttons.dart';
import '../../../core/widgets/operation_feedback.dart';
import '../../../core/widgets/async_cover_image.dart';
import '../../../core/widgets/app_transitions.dart';
import '../../../core/widgets/top_page_header.dart';
import 'library_providers.dart';

@immutable
class WorkImageItem {
  const WorkImageItem({
    required this.name,
    required this.path,
    this.relativePath = '',
    this.sourcePath,
    this.sourceFolder,
  });

  final String name;
  final String path;
  final String relativePath;
  final String? sourcePath;
  final String? sourceFolder;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WorkImageItem &&
          name == other.name &&
          path == other.path &&
          relativePath == other.relativePath &&
          sourcePath == other.sourcePath &&
          sourceFolder == other.sourceFolder;

  @override
  int get hashCode =>
      Object.hash(name, path, relativePath, sourcePath, sourceFolder);
}

class WorkImageViewerPage extends ConsumerStatefulWidget {
  const WorkImageViewerPage({
    super.key,
    required this.images,
    this.initialIndex = 0,
    this.currentCoverPath,
    this.onSetAsCover,
  });

  final List<WorkImageItem> images;
  final int initialIndex;
  final String? currentCoverPath;
  final Future<bool> Function(WorkImageItem image)? onSetAsCover;

  @override
  ConsumerState<WorkImageViewerPage> createState() =>
      _WorkImageViewerPageState();
}

class _WorkImageViewerPageState extends ConsumerState<WorkImageViewerPage>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const int _loopPageSeed = 100000;
  static const double _imageSwitcherGap = 20;
  static const double _dismissThreshold = 110;
  static const double _dismissVelocity = 700;
  final Object _dragDismissInteraction = Object();
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _switcherKey = GlobalKey();
  final GlobalKey _viewerKey = GlobalKey();
  final OverlayPortalController _fullscreenController =
      OverlayPortalController();
  Future<AppVideoFullscreenLease>? _fullscreenLease;
  final _zoomRequests = StreamController<double>.broadcast(sync: true);
  double _headerHeight = 0;
  double _switcherHeight = 0;
  bool _layoutMeasurementScheduled = false;
  Object? _lastLayoutMeasurementKey;
  late int _currentIndex;
  late int _currentPage;
  late final PageController _pageController;
  int? _targetVirtualPage;
  String? _selectedCoverPath;
  bool _isSettingCover = false;
  final ValueNotifier<bool> _isCurrentZoomed = ValueNotifier<bool>(false);
  late final AnimationController _fullscreenFade;
  late final CurvedAnimation _viewerOpacity;
  late final AnimationController _chromeController;
  late final CurvedAnimation _chromeOpacity;
  late final AnimationController _dragResetController;
  Animation<double>? _dragResetAnimation;
  final ValueNotifier<double> _dragOffset = ValueNotifier<double>(0);
  final ValueNotifier<bool> _isDraggingDismiss = ValueNotifier<bool>(false);
  final ValueNotifier<double> _effectiveChromeOpacity = ValueNotifier<double>(
    1.0,
  );
  late final Animation<double> _effectiveChromeOpacityAnimation =
      Animation<double>.fromValueListenable(_effectiveChromeOpacity);
  final ValueNotifier<bool> _chromeInteractive = ValueNotifier<bool>(true);
  late final Listenable _chromeListenable;
  late final Listenable _pagerPhysicsListenable;
  bool _dismissThresholdReached = false;
  bool _chromeVisible = true;
  bool _isDismissing = false;
  bool _fullscreenTarget = false;
  bool _movingFullscreen = false;
  final Map<String, int> _localRetrySeeds = <String, int>{};

  static int _pageForIndex(int index, int length) {
    if (length <= 1) return index;
    final base = (_loopPageSeed ~/ length) * length;
    return base + index;
  }

  static int _indexForPage(int page, int length) {
    if (length <= 1) return 0;
    final remainder = page % length;
    return remainder < 0 ? remainder + length : remainder;
  }

  void _syncEffectiveChromeOpacity() {
    final visibleFraction = _chromeOpacity.value;
    final dragFraction = (_dragOffset.value.abs() / 260.0).clamp(0.0, 1.0);
    final dragChromeOpacity = (1.0 - dragFraction * 1.8).clamp(0.0, 1.0);
    final nextOpacity = (visibleFraction * dragChromeOpacity).clamp(0.0, 1.0);
    if (_effectiveChromeOpacity.value != nextOpacity) {
      _effectiveChromeOpacity.value = nextOpacity;
    }
    final nextInteractive = _chromeVisible && nextOpacity >= 0.05;
    if (_chromeInteractive.value != nextInteractive) {
      _chromeInteractive.value = nextInteractive;
    }
  }

  @override
  void initState() {
    super.initState();
    _fullscreenFade = AnimationController(
      vsync: this,
      duration: kAppFadeDuration,
      value: 1,
    );
    _viewerOpacity = CurvedAnimation(
      parent: _fullscreenFade,
      curve: kAppFadeCurve,
    );
    _chromeController = AnimationController(
      vsync: this,
      duration: kAppMotionFast,
      value: 1,
    );
    _chromeOpacity = CurvedAnimation(
      parent: _chromeController,
      curve: kAppSpringCurve,
    );
    _chromeListenable = Listenable.merge([_chromeOpacity, _dragOffset])
      ..addListener(_syncEffectiveChromeOpacity);
    _pagerPhysicsListenable = Listenable.merge([
      _isCurrentZoomed,
      _isDraggingDismiss,
    ]);
    _dragResetController =
        AnimationController(vsync: this, duration: kAppMotionStandard)
          ..addListener(() {
            final animation = _dragResetAnimation;
            if (animation != null && mounted) {
              _dragOffset.value = animation.value;
            }
          });
    _dragOffset.addListener(() {
      final isDragging = _dragOffset.value != 0;
      if (_isDraggingDismiss.value != isDragging) {
        _isDraggingDismiss.value = isDragging;
      }
    });
    WidgetsBinding.instance.addObserver(this);
    final count = widget.images.length;
    _currentIndex = widget.initialIndex.clamp(0, count == 0 ? 0 : count - 1);
    _currentPage = _pageForIndex(_currentIndex, count);
    _pageController = PageController(initialPage: _currentPage);
  }

  @override
  void didUpdateWidget(covariant WorkImageViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.images, widget.images)) {
      final count = widget.images.length;
      final current = oldWidget.images.elementAtOrNull(_currentIndex);
      final nextIndex = current == null
          ? -1
          : widget.images.indexWhere((image) => image == current);
      _currentIndex = nextIndex < 0
          ? _currentIndex.clamp(0, count == 0 ? 0 : count - 1)
          : nextIndex;
      _currentPage = _pageForIndex(_currentIndex, count);
      _targetVirtualPage = null;
      _isCurrentZoomed.value = false;
      if (_pageController.hasClients && count > 0) {
        _pageController.jumpToPage(_currentPage);
      }
    }
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelInteraction(
      _dragDismissInteraction,
    );
    WidgetsBinding.instance.removeObserver(this);
    _chromeListenable.removeListener(_syncEffectiveChromeOpacity);
    _releaseFullscreen();
    unawaited(_zoomRequests.close());
    _pageController.dispose();
    _viewerOpacity.dispose();
    _chromeOpacity.dispose();
    _fullscreenFade.dispose();
    _chromeController.dispose();
    _dragResetController.dispose();
    _dragOffset.dispose();
    _isDraggingDismiss.dispose();
    _isCurrentZoomed.dispose();
    _effectiveChromeOpacity.dispose();
    _chromeInteractive.dispose();
    super.dispose();
  }

  void _toggleChrome() {
    if (_dragOffset.value != 0 || _isDismissing) return;
    _chromeVisible = !_chromeVisible;
    final duration =
        MediaQuery.disableAnimationsOf(context) ||
            !TickerMode.valuesOf(context).enabled
        ? Duration.zero
        : kAppMotionFast;
    _chromeController.duration = duration;
    if (_chromeVisible) {
      _chromeController.forward();
    } else {
      _chromeController.reverse();
    }
    _syncEffectiveChromeOpacity();
  }

  void _handleDragDismissStart(DragStartDetails details) {
    if (_isCurrentZoomed.value || _isDismissing) return;
    if (!Navigator.of(context).canPop()) return;
    _dragResetController.stop();
    UiInteractionCoordinator.instance.beginInteraction(_dragDismissInteraction);
  }

  void _handleDragDismissUpdate(DragUpdateDetails details) {
    if (_isCurrentZoomed.value || _isDismissing) return;
    if (!Navigator.of(context).canPop()) return;
    final nextOffset = _dragOffset.value + details.delta.dy;
    final crossed = nextOffset.abs() >= _dismissThreshold;
    if (crossed != _dismissThresholdReached) {
      _dismissThresholdReached = crossed;
      if (crossed) {
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
        );
      }
    }
    _dragOffset.value = nextOffset;
  }

  void _handleDragDismissEnd(DragEndDetails details) {
    UiInteractionCoordinator.instance.endInteraction(_dragDismissInteraction);
    if (_isCurrentZoomed.value || _isDismissing) {
      _animateDragBack();
      return;
    }
    final velocity = details.velocity.pixelsPerSecond.dy;
    final offset = _dragOffset.value;
    final shouldDismiss =
        offset.abs() >= _dismissThreshold ||
        (velocity.abs() >= _dismissVelocity &&
            (offset == 0 || velocity.sign == offset.sign));
    if (shouldDismiss && Navigator.of(context).canPop()) {
      if (_fullscreenController.isShowing) {
        _fullscreenTarget = false;
        unawaited(_moveFullscreen());
        _animateDragBack();
        return;
      }
      _isDismissing = true;
      if (!MediaQuery.disableAnimationsOf(context) &&
          TickerMode.valuesOf(context).enabled) {
        final direction = offset != 0
            ? offset.sign
            : (velocity == 0 ? 1.0 : velocity.sign);
        final travel = MediaQuery.sizeOf(context).height * 0.45;
        final targetOffset = direction * math.max(offset.abs() + 120.0, travel);
        const dismissDuration = Duration(milliseconds: 160);
        _dragResetAnimation = Tween<double>(begin: offset, end: targetOffset)
            .chain(CurveTween(curve: Curves.easeOutCubic))
            .animate(_dragResetController);
        _dragResetController.duration = dismissDuration;
        _fullscreenFade.duration = dismissDuration;
        // Finish the vertical fly-off and fade to transparent before popping so
        // the route's horizontal pop transition does not visibly conflict.
        unawaited(
          Future.wait<void>([
            _dragResetController.forward(from: 0).orCancel,
            _fullscreenFade.reverse().orCancel,
          ]).then((_) async {
            if (!mounted) return;
            final popped = await Navigator.of(context).maybePop();
            if (!popped && mounted) {
              _isDismissing = false;
              _fullscreenFade.value = 1;
              _animateDragBack();
            }
          }, onError: (_) {}),
        );
        return;
      }
      unawaited(Navigator.of(context).maybePop());
      return;
    }
    _animateDragBack();
  }

  void _handleDragDismissCancel() {
    UiInteractionCoordinator.instance.endInteraction(_dragDismissInteraction);
    _animateDragBack();
  }

  void _animateDragBack() {
    _dismissThresholdReached = false;
    final start = _dragOffset.value;
    if (start == 0) return;
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _dragOffset.value = 0;
      return;
    }
    _dragResetAnimation = Tween<double>(
      begin: start,
      end: 0,
    ).chain(CurveTween(curve: kAppSpringCurve)).animate(_dragResetController);
    _dragResetController.duration = kAppMotionStandard;
    _dragResetController.forward(from: 0);
  }

  @override
  void didChangeMetrics() {
    final view = View.of(context);
    if (view.physicalSize.width <= view.physicalSize.height &&
        _fullscreenTarget) {
      _fullscreenTarget = false;
      unawaited(_moveFullscreen());
    }
  }

  void _onPageChanged(int page) {
    final count = widget.images.length;
    if (count == 0) return;
    // Intermediate pages must not replace the target of rapid button presses.
    if (_targetVirtualPage != null && page != _targetVirtualPage) return;
    final index = _indexForPage(page, count);
    _isCurrentZoomed.value = false;
    if (_currentPage != page || _currentIndex != index) {
      setState(() {
        _currentPage = page;
        _currentIndex = index;
      });
    }
  }

  void _goToPrevious() => _goToDelta(-1);

  void _goToNext() => _goToDelta(1);

  void _goToDelta(int delta) {
    if (widget.images.length <= 1) return;
    if (!_pageController.hasClients) return;
    final current =
        _pageController.page ??
        _pageForIndex(_currentIndex, widget.images.length).toDouble();
    final basePage = _targetVirtualPage ?? current.round();
    final targetPage = basePage + delta;
    _targetVirtualPage = targetPage;
    _isCurrentZoomed.value = false;
    setState(() {
      _currentPage = targetPage;
      _currentIndex = _indexForPage(targetPage, widget.images.length);
    });
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kAppMotionStandard;
    if (duration == Duration.zero) {
      _pageController.jumpToPage(targetPage);
    } else {
      _pageController.animateToPage(
        targetPage,
        duration: duration,
        curve: kAppSpringCurve,
      );
    }
  }

  bool _handlePageScroll(ScrollNotification notification) {
    if (notification.depth != 0 || !_pageController.hasClients) return false;
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        notification is ScrollEndNotification) {
      final page = _pageController.page;
      if (page == null) return false;
      _targetVirtualPage = null;
      _onPageChanged(page.round());
    }
    return false;
  }

  Future<void> _handleSetAsCover() async {
    final onSetAsCover = widget.onSetAsCover;
    if (onSetAsCover == null || _isSettingCover) return;
    final currentImage = widget.images[_currentIndex];
    setState(() {
      _isSettingCover = true;
    });
    try {
      final result = await onSetAsCover(currentImage);
      if (!mounted || result == false) return;
      _selectedCoverPath = currentImage.sourcePath ?? currentImage.path;
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      showAppSnackBar(
        context,
        i18n.tr('audio_detail_cover_saved'),
        tone: AppFeedbackTone.success,
      );
    } catch (_) {
      if (!mounted) return;
      final i18n = ref.read(appLanguageProviderInstanceProvider);
      showAppSnackBar(
        context,
        i18n.tr('audio_detail_save_failed'),
        tone: AppFeedbackTone.warning,
      );
    } finally {
      if (mounted) {
        setState(() {
          _isSettingCover = false;
        });
      }
    }
  }

  void _handleEscapeShortcut() {
    if (_fullscreenController.isShowing || _fullscreenTarget) {
      _fullscreenTarget = false;
      unawaited(_moveFullscreen());
      return;
    }
    unawaited(Navigator.of(context).maybePop());
  }

  bool _canToggleFullscreen(BuildContext context) {
    final rootContext = Overlay.maybeOf(context, rootOverlay: true)?.context;
    return MediaQuery.sizeOf(rootContext ?? context).aspectRatio > 1;
  }

  void _handleFullscreenShortcut() {
    if (!_canToggleFullscreen(context)) return;
    _toggleFullscreen();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      // InteractiveViewer already handles zoom; keep the same wheel event
      // from scrolling the enclosing PageView, including horizontal wheels.
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
    }
  }

  Widget _buildImage(
    WorkImageItem image,
    ColorScheme cs, {
    required int maxDecodeSide,
    required bool isActive,
  }) {
    final imagePath = image.path.trim();
    final isRemoteImage =
        imagePath.startsWith('http://') || imagePath.startsWith('https://');
    Widget loadingIndicator(BuildContext _) => Center(
      child: SizedBox.square(
        dimension: 32,
        child: CircularProgressIndicator(color: cs.primary, strokeWidth: 2.5),
      ),
    );
    final sourceFolder = PathMatcher.isContentUri(imagePath)
        ? image.sourceFolder
        : null;
    if (isRemoteImage || sourceFolder != null) {
      return _AsyncWorkImage(
        url: imagePath,
        sourceFolder: sourceFolder,
        isActive: isActive,
        maxDecodeSide: maxDecodeSide,
        loadingBuilder: loadingIndicator,
      );
    }
    final retrySeed = _localRetrySeeds[imagePath] ?? 0;
    return RetryingFileImage(
      key: ValueKey<String>('local_work_image_${imagePath}_$retrySeed'),
      deferLoadDuringInteraction: true,
      retainInImageCache: false,
      path: imagePath,
      fit: BoxFit.contain,
      cacheWidth: maxDecodeSide,
      cacheHeight: maxDecodeSide,
      resizePolicy: ResizeImagePolicy.fit,
      useDefaultCacheWidth: false,
      loadingBuilder: loadingIndicator,
      fallbackBuilder: (context) => _ImageLoadErrorView(
        isActive: isActive,
        onRetry: () {
          setState(() {
            _localRetrySeeds[imagePath] = retrySeed + 1;
          });
        },
      ),
    );
  }

  void _scheduleLayoutMeasurement(Object layoutKey) {
    final hasMeasured =
        _headerHeight > 0 && (widget.images.length <= 1 || _switcherHeight > 0);
    if (hasMeasured && _lastLayoutMeasurementKey == layoutKey) return;
    _lastLayoutMeasurementKey = layoutKey;
    if (_layoutMeasurementScheduled) return;
    _layoutMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _layoutMeasurementScheduled = false;
      if (!mounted) return;
      var updatedHeaderHeight = _headerHeight;
      var updatedSwitcherHeight = _switcherHeight;
      final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null) {
        final topOffset =
            defaultTargetPlatform == TargetPlatform.windows &&
                _fullscreenController.isShowing
            ? WindowsWindowTitleBar.height
            : 0.0;
        final height = math.max(0.0, box.size.height - topOffset);
        if (height > 0 &&
            (_headerHeight == 0 || (height - _headerHeight).abs() > 0.5)) {
          updatedHeaderHeight = height;
        }
      }
      final switcherBox =
          _switcherKey.currentContext?.findRenderObject() as RenderBox?;
      if (switcherBox != null) {
        final height = switcherBox.size.height;
        if (height > 0 &&
            (_switcherHeight == 0 || (height - _switcherHeight).abs() > 0.5)) {
          updatedSwitcherHeight = height;
        }
      }
      if (updatedHeaderHeight != _headerHeight ||
          updatedSwitcherHeight != _switcherHeight) {
        setState(() {
          _headerHeight = updatedHeaderHeight;
          _switcherHeight = updatedSwitcherHeight;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final windowMediaQuery = MediaQueryData.fromView(
      View.of(context),
      platformData: MediaQuery.of(context),
    );
    return PopScope<void>(
      canPop: !_fullscreenController.isShowing && !_movingFullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _fullscreenTarget = false;
          unawaited(_moveFullscreen());
        }
      },
      child: OverlayPortal(
        controller: _fullscreenController,
        overlayLocation: OverlayChildLocation.rootOverlay,
        overlayChildBuilder: (context) => Positioned.fill(
          child: MediaQuery(
            data: windowMediaQuery,
            child: Consumer(
              builder: (context, ref, _) {
                final darkTheme = ref
                    .watch(themeProviderInstanceProvider)
                    .darkThemeFor(
                      highContrast:
                          AppDesignTokens.of(context).highContrast ||
                          MediaQuery.highContrastOf(context),
                      locale: ref
                          .read(appLanguageProviderInstanceProvider)
                          .locale,
                    );
                return Theme(data: darkTheme, child: _fadingViewer());
              },
            ),
          ),
        ),
        child: _fullscreenController.isShowing
            ? const SizedBox.expand()
            : _fadingViewer(),
      ),
    );
  }

  void _releaseFullscreen() {
    final lease = _fullscreenLease;
    _fullscreenLease = null;
    if (lease != null) unawaited(lease.then((value) => value.release()));
  }

  void _toggleFullscreen() {
    _fullscreenTarget = !_fullscreenTarget;
    unawaited(_moveFullscreen());
  }

  Widget _fadingViewer() => FadeTransition(
    key: const ValueKey('work_image_fullscreen_fade'),
    opacity: _viewerOpacity,
    child: Builder(builder: _buildViewer),
  );

  Future<void> _moveFullscreen() async {
    if (_movingFullscreen) {
      if (_fullscreenTarget == _fullscreenController.isShowing) {
        unawaited(_fullscreenFade.forward());
      } else {
        unawaited(_fullscreenFade.reverse());
      }
      return;
    }
    setState(() => _movingFullscreen = true);
    try {
      while (true) {
        if (!mounted) return;
        _fullscreenFade.duration = MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : kAppMotionStandard;
        try {
          if (_fullscreenTarget == _fullscreenController.isShowing) {
            await _fullscreenFade.forward().orCancel;
            if (_fullscreenTarget == _fullscreenController.isShowing) break;
          } else {
            await _fullscreenFade.reverse().orCancel;
            if (!mounted) return;
            if (_fullscreenTarget == _fullscreenController.isShowing) continue;
            // Move the one viewer only when invisible, retaining its GlobalKey
            // and PageController instead of mounting a second zoom subtree.
            setState(() {
              if (_fullscreenTarget) {
                _fullscreenController.show();
                if (defaultTargetPlatform == TargetPlatform.android) {
                  _fullscreenLease = ref
                      .read(appOrientationControllerProvider)
                      .enterVideoFullscreen(deferPlatformSetup: true);
                }
              } else {
                _fullscreenController.hide();
                _releaseFullscreen();
              }
            });
          }
        } on TickerCanceled {
          // A new target reverses the same fade from its current opacity.
          // Disposal also cancels this await; mounted ends the loop then.
        }
      }
    } finally {
      if (mounted) setState(() => _movingFullscreen = false);
    }
  }

  Widget _buildViewer(BuildContext context) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    if (widget.images.isEmpty) {
      return Scaffold(
        key: _viewerKey,
        backgroundColor: cs.surface,
        body: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.only(
                  top: AppPageHeaderMetrics.contentTopInset(context),
                  bottom: MediaQuery.paddingOf(context).bottom,
                ),
                child: AppPageContentTransition(
                  child: AppEmptyState(
                    icon: Icons.image_rounded,
                    title: i18n.tr('no_images'),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: TopPageHeader(
                key: const ValueKey<String>('work_image_header'),
                icon: AppDesignTokens.imageFileIcon,
                iconColor: AppDesignTokens.of(context).imageFileColor,
                title: i18n.tr('no_images'),
                leading: const AppHeaderBackButton(),
              ),
            ),
          ],
        ),
      );
    }

    final currentImage = widget.images[_currentIndex];
    final coverPath = _selectedCoverPath ?? widget.currentCoverPath;
    final isCurrentCover =
        coverPath != null &&
        (PathMatcher.equalsNormalized(
              currentImage.sourcePath ?? currentImage.path,
              coverPath,
            ) ||
            PathMatcher.equalsNormalized(currentImage.path, coverPath));
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final tokens = AppDesignTokens.of(context);
    final isClassic = tokens.isClassicBarStyle;
    final switcherInset = HeaderFloatingSurface.innerInsetOf(context);
    final switcherButtonShape = isClassic
        ? RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.classicRadiusControl),
          )
        : const CircleBorder();
    Widget switcherButton({required bool previous}) => IconButton(
      key: previous
          ? const ValueKey<String>('image_viewer_prev_button')
          : const ValueKey<String>('image_viewer_next_button'),
      style: appCompactIconButtonStyle(
        size: AppPageHeaderMetrics.buttonSize - switcherInset * 2,
        shape: switcherButtonShape,
      ),
      icon: Icon(
        previous ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
      ),
      tooltip: i18n.tr(previous ? 'previous' : 'next'),
      onPressed: previous ? _goToPrevious : _goToNext,
    );
    final isWindowsFullscreen =
        defaultTargetPlatform == TargetPlatform.windows &&
        _fullscreenController.isShowing;
    final headerTopOffset = isWindowsFullscreen
        ? WindowsWindowTitleBar.height
        : 0.0;
    final headerPadding =
        AppPageHeaderMetrics.padding +
        EdgeInsets.only(
          top: headerTopOffset,
          left: mediaPadding.left,
          right: mediaPadding.right,
        );
    final bottomInset = mediaPadding.bottom;
    final canToggleFullscreen = _canToggleFullscreen(context);
    final layoutKey = (
      mediaSize,
      mediaPadding,
      MediaQuery.textScalerOf(context),
      widget.images.length > 1,
      _fullscreenController.isShowing,
    );
    _scheduleLayoutMeasurement(layoutKey);
    final isFullBleed = _fullscreenController.isShowing || !_chromeVisible;
    final compactHeight = mediaSize.height < 480.0;
    final switcherHeight = _switcherHeight > 0
        ? _switcherHeight
        : AppPageHeaderMetrics.contentHeight;
    final imageTop = isFullBleed
        ? 0.0
        : (compactHeight
              ? mediaPadding.top
              : headerTopOffset +
                    (_headerHeight > 0
                        ? _headerHeight
                        : AppPageHeaderMetrics.headerHeight(context)) +
                    AppPageHeaderMetrics.firstContentSpacing);
    final hasBottomControls = widget.images.length > 1 || canToggleFullscreen;
    final imageBottom = isFullBleed
        ? 0.0
        : (hasBottomControls
              ? bottomInset +
                    20.0 +
                    switcherHeight +
                    (compactHeight ? 8.0 : _imageSwitcherGap)
              : compactHeight
              ? bottomInset
              : bottomInset + 20.0);

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxDecodeSide = (mediaSize.longestSide * dpr * 1.5).round().clamp(
      1600,
      2560,
    );

    Widget wrapChrome(Widget child, {double slideOffsetY = 0}) {
      return ValueListenableBuilder<bool>(
        valueListenable: _chromeInteractive,
        child: FadeTransition(
          opacity: _effectiveChromeOpacityAnimation,
          child: AnimatedBuilder(
            animation: _chromeOpacity,
            child: child,
            builder: (context, inner) => Transform.translate(
              offset: Offset(0, slideOffsetY * (1.0 - _chromeOpacity.value)),
              child: inner,
            ),
          ),
        ),
        builder: (context, interactive, inner) =>
            IgnorePointer(ignoring: !interactive, child: inner),
      );
    }

    final pageContent = AppPageContentTransition(
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(
          dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
            PointerDeviceKind.stylus,
          },
        ),
        child: NotificationListener<ScrollNotification>(
          onNotification: _handlePageScroll,
          child: ListenableBuilder(
            listenable: _pagerPhysicsListenable,
            builder: (context, _) => PageView.builder(
              key: const ValueKey<String>('work_image_viewport'),
              clipBehavior: Clip.none,
              controller: _pageController,
              physics: _isCurrentZoomed.value || _isDraggingDismiss.value
                  ? const NeverScrollableScrollPhysics()
                  : (widget.images.length > 1
                        ? const PageScrollPhysics()
                        : const NeverScrollableScrollPhysics()),
              onPageChanged: _onPageChanged,
              itemCount: widget.images.length > 1 ? null : widget.images.length,
              itemBuilder: (context, page) {
                final index = _indexForPage(page, widget.images.length);
                final img = widget.images[index];
                return Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerSignal: _handlePointerSignal,
                  child: _WorkImageViewerItem(
                    key: ValueKey<String>('image_item_${img.path}_$page'),
                    isActive: widget.images.length > 1
                        ? page == _currentPage
                        : index == _currentIndex,
                    onToggleChrome: _toggleChrome,
                    zoomRequests: _zoomRequests.stream,
                    resetLabel: i18n.tr('reset_to_100_percent'),
                    onZoomChanged: (zoomed) => _isCurrentZoomed.value = zoomed,
                    child: _buildImage(
                      img,
                      cs,
                      maxDecodeSide: maxDecodeSide,
                      isActive: widget.images.length > 1
                          ? page == _currentPage
                          : index == _currentIndex,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    final pagedViewer = ValueListenableBuilder<bool>(
      valueListenable: _isCurrentZoomed,
      child: pageContent,
      builder: (context, isZoomed, child) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        // Disable mouse left-drag dismiss on Windows to avoid accidental close
        // while browsing with a pointer; keep touch drag-to-dismiss enabled.
        supportedDevices: defaultTargetPlatform == TargetPlatform.windows
            ? const {PointerDeviceKind.touch}
            : null,
        onVerticalDragStart: isZoomed ? null : _handleDragDismissStart,
        onVerticalDragUpdate: isZoomed ? null : _handleDragDismissUpdate,
        onVerticalDragEnd: isZoomed ? null : _handleDragDismissEnd,
        onVerticalDragCancel: isZoomed ? null : _handleDragDismissCancel,
        child: child,
      ),
    );

    final viewerScaffold = Scaffold(
      // Reparent this same subtree so paging and image zoom survive the toggle.
      key: _viewerKey,
      backgroundColor: Colors.transparent,
      body: ClipRect(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _toggleChrome,
                child: ValueListenableBuilder<double>(
                  valueListenable: _dragOffset,
                  builder: (context, dragOffset, _) {
                    final dragFraction = (dragOffset.abs() / 260.0).clamp(
                      0.0,
                      1.0,
                    );
                    final backdropOpacity = (1.0 - 0.65 * dragFraction).clamp(
                      0.0,
                      1.0,
                    );
                    return ColoredBox(
                      color:
                          (theme.brightness == Brightness.dark ||
                                      _fullscreenController.isShowing
                                  ? Colors.black
                                  : cs.surfaceContainerHighest)
                              .withValues(alpha: backdropOpacity),
                    );
                  },
                ),
              ),
            ),
            // Keep initial unzoomed bounds clear of floating controls while
            // chrome is visible in windowed mode; expand full-bleed in
            // fullscreen or when chrome is hidden so no dead bars remain.
            Positioned.fill(
              top: imageTop,
              bottom: imageBottom,
              child: ValueListenableBuilder<double>(
                valueListenable: _dragOffset,
                child: pagedViewer,
                builder: (context, dragOffset, child) {
                  final dragFraction = (dragOffset.abs() / 260.0).clamp(
                    0.0,
                    1.0,
                  );
                  final viewportScale = 1.0 - 0.14 * dragFraction;
                  return Transform.translate(
                    offset: Offset(0, dragOffset),
                    child: Transform.scale(scale: viewportScale, child: child),
                  );
                },
              ),
            ),
            // Floating Top Page Header
            Positioned(
              key: _headerKey,
              top: 0,
              left: 0,
              right: 0,
              child: wrapChrome(
                slideOffsetY: -16,
                TopPageHeader(
                  key: const ValueKey<String>('work_image_header'),
                  showFadeMask: !_fullscreenController.isShowing,
                  padding: headerPadding,
                  icon: AppDesignTokens.imageFileIcon,
                  iconColor: AppDesignTokens.of(context).imageFileColor,
                  title: currentImage.name,
                  leading: const AppHeaderBackButton(),
                  trailing: widget.onSetAsCover != null
                      ? IconButton(
                          key: const ValueKey<String>(
                            'viewer_set_as_cover_button',
                          ),
                          tooltip: i18n.tr(
                            isCurrentCover
                                ? 'audio_detail_current_cover'
                                : 'audio_detail_set_cover',
                          ),
                          onPressed: _isSettingCover || isCurrentCover
                              ? null
                              : _handleSetAsCover,
                          style: ButtonStyle(
                            foregroundColor: WidgetStateProperty.resolveWith(
                              (states) => states.contains(WidgetState.disabled)
                                  ? cs.onSurface
                                  : null,
                            ),
                          ),
                          icon: isCurrentCover
                              ? SizedBox.square(
                                  dimension: 20,
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      const Icon(Icons.image_rounded),
                                      Positioned(
                                        right: -3,
                                        bottom: -3,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color:
                                                HeaderFloatingSurface.backgroundColorFor(
                                                  cs,
                                                ),
                                            shape: BoxShape.circle,
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.all(1),
                                            child: Icon(
                                              Icons.check_circle_rounded,
                                              size: 12,
                                              color: cs.primary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : _isSettingCover
                              ? SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: cs.primary,
                                  ),
                                )
                              : const Icon(Icons.image_rounded),
                        )
                      : null,
                ),
              ),
            ),
            if (isWindowsFullscreen)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: WindowsWindowTitleBar.height,
                child: WindowsWindowDragArea(child: SizedBox.expand()),
              ),
            if (canToggleFullscreen)
              Positioned(
                left: mediaPadding.left + 16,
                bottom: bottomInset + 20,
                child: wrapChrome(
                  slideOffsetY: 16,
                  AppPageContentTransition(
                    child: HeaderFloatingButton(
                      followBarGlass: true,
                      child: IconButton(
                        key: const ValueKey('image_viewer_fullscreen_button'),
                        icon: Icon(
                          _fullscreenController.isShowing
                              ? Icons.fullscreen_exit_rounded
                              : Icons.fullscreen_rounded,
                        ),
                        tooltip: i18n.tr(
                          _fullscreenController.isShowing
                              ? 'exit_fullscreen'
                              : 'fullscreen',
                        ),
                        onPressed: _toggleFullscreen,
                      ),
                    ),
                  ),
                ),
              ),
            // Bottom-right switcher capsule
            if (widget.images.length > 1)
              Positioned(
                key: _switcherKey,
                right: mediaPadding.right + 16,
                bottom: bottomInset + 20,
                child: wrapChrome(
                  slideOffsetY: 16,
                  AppPageContentTransition(
                    child: HeaderFloatingSurface(
                      followBarGlass: true,
                      padding: EdgeInsets.symmetric(horizontal: switcherInset),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          switcherButton(previous: true),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Text(
                              '${_currentIndex + 1} / ${widget.images.length}',
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.5,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          switcherButton(previous: false),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        if (defaultTargetPlatform == TargetPlatform.windows) ...{
          for (final key in [
            LogicalKeyboardKey.equal,
            LogicalKeyboardKey.add,
            LogicalKeyboardKey.numpadAdd,
          ])
            SingleActivator(key, control: true): () => _zoomRequests.add(1.25),
          const SingleActivator(
            LogicalKeyboardKey.equal,
            control: true,
            shift: true,
          ): () =>
              _zoomRequests.add(1.25),
          for (final key in [
            LogicalKeyboardKey.minus,
            LogicalKeyboardKey.numpadSubtract,
          ])
            SingleActivator(key, control: true): () => _zoomRequests.add(0.8),
          for (final key in [
            LogicalKeyboardKey.digit0,
            LogicalKeyboardKey.numpad0,
          ])
            SingleActivator(key, control: true): () => _zoomRequests.add(0),
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): _goToPrevious,
        const SingleActivator(LogicalKeyboardKey.arrowRight): _goToNext,
        const SingleActivator(LogicalKeyboardKey.escape): _handleEscapeShortcut,
        const SingleActivator(LogicalKeyboardKey.keyF):
            _handleFullscreenShortcut,
        const SingleActivator(LogicalKeyboardKey.f11):
            _handleFullscreenShortcut,
      },
      child: Focus(autofocus: true, child: viewerScaffold),
    );
  }
}

class _ImageLoadErrorView extends ConsumerWidget {
  const _ImageLoadErrorView({required this.onRetry, required this.isActive});

  final VoidCallback onRetry;
  final bool isActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    return AppOperationFeedback(
      key: const ValueKey<String>('work_image_load_error'),
      active: isActive,
      message: i18n.tr('image_load_failed'),
      icon: Icons.broken_image_rounded,
      actionLabel: i18n.tr('retry'),
      onAction: onRetry,
    );
  }
}

class _AsyncWorkImage extends ConsumerStatefulWidget {
  const _AsyncWorkImage({
    required this.url,
    required this.sourceFolder,
    required this.isActive,
    required this.maxDecodeSide,
    required this.loadingBuilder,
  });

  final String url;
  final String? sourceFolder;
  final bool isActive;
  final int maxDecodeSide;
  final WidgetBuilder loadingBuilder;

  @override
  ConsumerState<_AsyncWorkImage> createState() => _AsyncWorkImageState();
}

class _AsyncWorkImageState extends ConsumerState<_AsyncWorkImage> {
  Object? _requestKey;
  Future<String?>? _future;
  int _retryCount = 0;

  @override
  Widget build(BuildContext context) {
    final library = ref.read(libraryFacadeProvider);
    final folder = widget.sourceFolder;
    final (revision, resolved) = folder == null
        ? ref.watch(
            coverGenerationProvider.select(
              (_) => (
                library.coverArtworkCacheService.revisionForScope(widget.url),
                library.resolvedCoverPathForRemoteCover(widget.url),
              ),
            ),
          )
        : (null, null);
    Future<String?> loadImage() => folder == null
        ? library.coverPathFutureForRemoteCover(widget.url)
        : library.coverArtworkCacheService.loadWorkImage(folder, widget.url);
    final requestKey = (widget.url, folder, resolved, revision, _retryCount);
    if (_requestKey != requestKey) {
      _requestKey = requestKey;
      _future = resolved != null && _retryCount == 0
          ? SynchronousFuture<String?>(resolved)
          : loadImage();
    }
    return AsyncRemoteCoverImage(
      key: ValueKey<String>('remote_work_image_${widget.url}_$_retryCount'),
      deferLoadDuringInteraction: true,
      retainInImageCache: false,
      url: widget.url,
      future: _future!,
      initialPath: _retryCount == 0 ? resolved : null,
      retryFutureBuilder: loadImage,
      onImageError: folder == null
          ? library.coverArtworkCacheService.reportArtworkReadFailure
          : null,
      fit: BoxFit.contain,
      cacheWidth: widget.maxDecodeSide,
      cacheHeight: widget.maxDecodeSide,
      resizePolicy: ResizeImagePolicy.fit,
      useDefaultCacheWidth: false,
      loadingBuilder: widget.loadingBuilder,
      fallbackBuilder: (_) => _ImageLoadErrorView(
        isActive: widget.isActive,
        onRetry: () {
          if (folder == null) library.invalidateRemoteCover(widget.url);
          setState(() {
            _retryCount += 1;
          });
        },
      ),
    );
  }
}

class _WorkImageViewerItem extends StatefulWidget {
  const _WorkImageViewerItem({
    super.key,
    required this.isActive,
    required this.onToggleChrome,
    required this.zoomRequests,
    required this.resetLabel,
    required this.onZoomChanged,
    required this.child,
  });

  final bool isActive;
  final VoidCallback onToggleChrome;
  final Stream<double> zoomRequests;
  final String resetLabel;
  final ValueChanged<bool> onZoomChanged;
  final Widget child;

  @override
  State<_WorkImageViewerItem> createState() => _WorkImageViewerItemState();
}

class _WorkImageViewerItemState extends State<_WorkImageViewerItem>
    with SingleTickerProviderStateMixin {
  late final TransformationController _controller = TransformationController();
  late final AnimationController _zoomController;
  Animation<Matrix4>? _zoomAnimation;
  bool _applyingZoomAnimation = false;
  TapDownDetails? _doubleTapDetails;
  bool _isZoomed = false;
  late final StreamSubscription<double> _zoomSubscription;
  final _zoomPercent = ValueNotifier<int?>(null);
  Timer? _hidePercent;

  void _zoomBy(double factor) {
    if (!widget.isActive) return;
    _zoomController.stop();
    final size = context.size;
    if (size == null || size.isEmpty) return;
    final current = _controller.value.getMaxScaleOnAxis();
    final scale = (current * factor).clamp(1.0, 4.0);
    final Matrix4 target;
    if ((scale - 1.0).abs() <= 0.01) {
      target = Matrix4.identity();
    } else {
      final center = size.center(Offset.zero);
      final focalPoint = _controller.toScene(center);
      // Keep the scene point under the center fixed, clamping at image edges.
      final dx = (center.dx - focalPoint.dx * scale).clamp(
        size.width * (1 - scale),
        0.0,
      );
      final dy = (center.dy - focalPoint.dy * scale).clamp(
        size.height * (1 - scale),
        0.0,
      );
      target = Matrix4.identity()
        ..translateByDouble(dx, dy, 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    if (target == _controller.value) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _controller.value = target;
      return;
    }
    _zoomAnimation = Matrix4Tween(
      begin: _controller.value.clone(),
      end: target,
    ).chain(CurveTween(curve: kAppSpringCurve)).animate(_zoomController);
    _zoomController.duration = kAppMotionFast;
    _zoomController.forward(from: 0);
  }

  @override
  void initState() {
    super.initState();
    _zoomSubscription = widget.zoomRequests.listen(_zoomBy);
    _controller.addListener(_onTransformationChanged);
    _zoomController =
        AnimationController(vsync: this, duration: kAppMotionStandard)
          ..addListener(() {
            final anim = _zoomAnimation;
            if (anim != null) {
              _applyingZoomAnimation = true;
              try {
                _controller.value = anim.value;
              } finally {
                _applyingZoomAnimation = false;
              }
            }
          });
  }

  @override
  void didUpdateWidget(covariant _WorkImageViewerItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isActive && oldWidget.isActive) {
      _hidePercent?.cancel();
      _zoomPercent.value = null;
      _zoomController.stop();
      _controller.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _hidePercent?.cancel();
    _zoomPercent.dispose();
    unawaited(_zoomSubscription.cancel());
    _zoomController.dispose();
    _controller.removeListener(_onTransformationChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onTransformationChanged() {
    if (!_applyingZoomAnimation && _zoomController.isAnimating) {
      _zoomController.stop();
      _zoomAnimation = null;
    }
    final scale = _controller.value.getMaxScaleOnAxis();
    if (widget.isActive && defaultTargetPlatform == TargetPlatform.windows) {
      final percent = (scale * 100).round();
      if (percent == 100) {
        _hidePercent?.cancel();
        if (_zoomPercent.value != null) _zoomPercent.value = null;
      } else if (_zoomPercent.value != percent) {
        _zoomPercent.value = percent;
        _hidePercent?.cancel();
        _hidePercent = Timer(
          const Duration(seconds: 2),
          () => _zoomPercent.value = null,
        );
      }
    }
    final isZoomed = (scale - 1.0).abs() > 0.05;
    if (isZoomed != _isZoomed) {
      setState(() => _isZoomed = isZoomed);
      if (widget.isActive) {
        widget.onZoomChanged(isZoomed);
      }
    }
  }

  void _handleDoubleTap() {
    final Matrix4 target;
    if (_isZoomed) {
      target = Matrix4.identity();
    } else {
      const targetScale = 2.5;
      final position = _doubleTapDetails?.localPosition ?? Offset.zero;
      final size = context.size;
      var x = -position.dx * (targetScale - 1.0);
      var y = -position.dy * (targetScale - 1.0);
      if (size != null && !size.isEmpty) {
        x = x.clamp(size.width * (1.0 - targetScale), 0.0);
        y = y.clamp(size.height * (1.0 - targetScale), 0.0);
      }
      target = Matrix4.identity()
        ..translateByDouble(x, y, 0, 1)
        ..scaleByDouble(targetScale, targetScale, 1.0, 1);
    }
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _zoomController.stop();
      _controller.value = target;
      return;
    }
    _zoomAnimation = Matrix4Tween(
      begin: _controller.value.clone(),
      end: target,
    ).chain(CurveTween(curve: kAppSpringCurve)).animate(_zoomController);
    _zoomController.duration = kAppMotionStandard;
    _zoomController.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final viewer = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.onToggleChrome,
      onDoubleTapDown: (details) => _doubleTapDetails = details,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _controller,
        // Keep the initial fit between controls, but paint zoom beneath them.
        clipBehavior: Clip.none,
        panEnabled: _isZoomed,
        minScale: 1.0,
        maxScale: 4.0,
        onInteractionStart: (_) => _zoomController.stop(),
        child: SizedBox.expand(child: widget.child),
      ),
    );
    if (defaultTargetPlatform != TargetPlatform.windows) return viewer;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        viewer,
        Positioned(
          bottom: 12,
          left: 0,
          right: 0,
          child: Center(
            child: ValueListenableBuilder<int?>(
              valueListenable: _zoomPercent,
              builder: (context, percent, _) {
                if (percent == null) return const SizedBox.shrink();
                final tokens = AppDesignTokens.of(context);
                final baseStyle = appTextButtonStyle();
                final buttonStyle = tokens.isClassicBarStyle
                    ? baseStyle.copyWith(
                        shape: WidgetStatePropertyAll(
                          RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              tokens.classicRadiusSurface,
                            ),
                          ),
                        ),
                      )
                    : baseStyle;
                return HeaderFloatingSurface(
                  followBarGlass: true,
                  child: TextButton.icon(
                    key: const ValueKey('work_image_zoom_reset'),
                    style: buttonStyle,
                    onPressed: () => _zoomBy(0),
                    icon: const Icon(Icons.restart_alt_rounded, size: 18),
                    label: Text(
                      '$percent%',
                      semanticsLabel: '$percent% · ${widget.resetLabel}',
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
