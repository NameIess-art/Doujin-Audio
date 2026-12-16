/// Logical pixels shared by the Flutter surface and the native window region.
abstract final class FloatingPlayerGeometry {
  static const width = 320;
  static const collapsedHeight = 56;
  static const expandedHeight = 148;
  static const maxHeight = 320;
  static const expandedRadius = 18;
  static const collapsedRadius = collapsedHeight / 2;
  static const travel = expandedHeight - collapsedHeight;
}
