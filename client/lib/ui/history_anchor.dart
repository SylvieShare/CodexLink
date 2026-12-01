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
