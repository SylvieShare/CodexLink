import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// The row at the reverse viewport's origin can still be streaming. While the
/// reader is above it, absorb height changes during layout, before painting.
class HistoryAnchor extends SingleChildRenderObjectWidget {
  const HistoryAnchor({
    super.key,
    required this.rowKey,
    required this.keepTop,
    required super.child,
  });
  final Key? rowKey;
  final bool Function() keepTop;

  @override
  RenderHistoryAnchor createRenderObject(BuildContext context) =>
      RenderHistoryAnchor(rowKey, keepTop);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderHistoryAnchor renderObject,
  ) {
    renderObject.update(rowKey, keepTop);
  }
}

class RenderHistoryAnchor extends RenderProxySliver {
  RenderHistoryAnchor(this.rowKey, this.keepTop);
  Key? rowKey;
  bool Function() keepTop;
  double? _extent;

  void update(Key? key, bool Function() preserve) {
    if (key != rowKey) _extent = null;
    rowKey = key;
    keepTop = preserve;
  }

  @override
  void performLayout() {
    super.performLayout();
    final previous = _extent;
    final extent = geometry!.scrollExtent;
    _extent = extent;
    if (previous != null && previous != extent && keepTop()) {
      geometry = SliverGeometry(scrollOffsetCorrection: extent - previous);
    }
  }
}

/// Rebase the reverse slivers on the next layout without replacing the viewport.
class HistoryScrollController extends ScrollController {
  HistoryScrollController() : super(keepScrollOffset: false);

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _HistoryPosition(physics:physics,context:context,oldPosition:oldPosition,keepScrollOffset:false);

  void rebase() {
    final current = position as _HistoryPosition;
    current.resetOrigin = true;
    current.goIdle();
  }
}

class _HistoryPosition extends ScrollPositionWithSingleContext {
  _HistoryPosition({required super.physics, required super.context, super.oldPosition, required super.keepScrollOffset});
  bool resetOrigin = false;

  @override
  bool applyViewportDimension(double viewportDimension) {
    if (resetOrigin) {
      resetOrigin = false;
      correctPixels(0);
    }
    return super.applyViewportDimension(viewportDimension);
  }
}
