import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Multi-image previews stay legible on a folded phone. Single previews retain
/// their natural size and the full-screen viewer is independent of this layout.
class ImageRun extends StatelessWidget {
  const ImageRun({super.key, required this.images, this.columns});
  final List<Widget> images;
  final int? columns;
  static const double gap = 8;
  static int capacity(double width, int count) =>
      math.min(count, math.max(1, ((width + gap) / (144 + gap)).floor()));

  @override
  Widget build(BuildContext context) {
    if (images.isEmpty) return const SizedBox.shrink();
    if (images.length == 1 && (columns ?? 1) == 1) return images.first;
    return LayoutBuilder(
      builder: (_, box) {
        final n = columns ?? capacity(box.maxWidth, images.length);
        final width = math.min(
          240.0,
          math.max(0.0, (box.maxWidth - gap * (n - 1)) / n),
        );
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final image in images)
              SizedBox(
                width: width,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 210),
                    child: image,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
