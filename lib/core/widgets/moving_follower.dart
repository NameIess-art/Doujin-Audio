import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Follows a linked anchor without rebuilding the overlay on each input
/// sample. The framework follower retains ownership of hit testing and
/// coordinate conversion, including transforms applied above the target.
class MovingFollower extends CompositedTransformFollower {
  const MovingFollower({
    super.key,
    required super.link,
    required this.position,
    required this.travel,
    super.offset,
    super.followerAnchor,
    required super.child,
  }) : super(showWhenUnlinked: false);

  final ValueListenable<double> position;
  final Offset travel;

  @override
  RenderFollowerLayer createRenderObject(BuildContext context) =>
      _RenderMovingFollower(this);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderFollowerLayer renderObject,
  ) {
    (renderObject as _RenderMovingFollower).update(this);
  }
}

class _RenderMovingFollower extends RenderFollowerLayer {
  _RenderMovingFollower(MovingFollower config)
    : _position = config.position,
      _origin = config.offset,
      _travel = config.travel,
      super(
        link: config.link,
        showWhenUnlinked: false,
        followerAnchor: config.followerAnchor,
      );

  ValueListenable<double> _position;
  Offset _origin;
  Offset _travel;

  void update(MovingFollower config) {
    link = config.link;
    followerAnchor = config.followerAnchor;
    if (_position != config.position || _travel != config.travel) {
      if (attached) _unlisten();
      _position = config.position;
      _travel = config.travel;
      if (attached) _listen();
    }
    _origin = config.offset;
    _sync();
  }

  void _sync() {
    final next = _origin + _travel * _position.value;
    if (offset == next) return;
    offset = next;
    markNeedsSemanticsUpdate();
  }

  void _listen() {
    if (_travel != Offset.zero) _position.addListener(_sync);
  }

  void _unlisten() {
    if (_travel != Offset.zero) _position.removeListener(_sync);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listen();
    _sync();
  }

  @override
  void detach() {
    _unlisten();
    super.detach();
  }
}
