import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class PlaybackDockGeometryController extends ChangeNotifier {
  Rect? get mainCoverRect => _mainCoverRect;
  Rect? get mainDockRect => _mainDockRect;
  Rect? get mainExpandedDockRect => _mainExpandedDockRect;
  bool get mainDockCollapsed => _mainDockCollapsed;
  bool get mainDockRaised => _mainDockRaised;
  ValueListenable<bool> get routedDockActive => _routedDockActive;
  Rect? _mainCoverRect;
  Rect? _mainDockRect;
  Rect? _mainExpandedDockRect;
  bool _mainDockCollapsed = false;
  bool _mainDockRaised = false;
  final Set<Object> _activeRoutedDockHosts = {};
  final _routedDockActive = ValueNotifier(false);

  void setRoutedDockActive(Object host, bool active) {
    if (active) {
      _activeRoutedDockHosts.add(host);
    } else {
      _activeRoutedDockHosts.remove(host);
    }
    _routedDockActive.value = _activeRoutedDockHosts.isNotEmpty;
  }

  @override
  void dispose() {
    _routedDockActive.dispose();
    super.dispose();
  }

  void updateMainGeometry({
    required Rect coverRect,
    required Rect dockRect,
    Rect? expandedDockRect,
    bool dockCollapsed = false,
    bool dockRaised = false,
  }) {
    final resolvedExpandedDockRect = expandedDockRect ?? dockRect;
    if (_mainCoverRect == coverRect &&
        _mainDockRect == dockRect &&
        _mainExpandedDockRect == resolvedExpandedDockRect &&
        _mainDockCollapsed == dockCollapsed &&
        _mainDockRaised == dockRaised) {
      return;
    }
    _mainCoverRect = coverRect;
    _mainDockRect = dockRect;
    _mainExpandedDockRect = resolvedExpandedDockRect;
    _mainDockCollapsed = dockCollapsed;
    _mainDockRaised = dockRaised;
    notifyListeners();
  }
}
