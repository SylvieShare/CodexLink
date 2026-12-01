import 'package:flutter/material.dart';

import '../data/api_client.dart';

Color projectRailColor(JsonMap? project, ColorScheme colors) {
  final hex = asMap(project?['appearance'])['color'];
  if (hex is String && RegExp(r'^#[a-fA-F0-9]{6}$').hasMatch(hex)) {
    return Color(int.parse('ff${hex.substring(1)}', radix: 16));
  }
  return colors.outlineVariant;
}

class ProjectRail extends StatelessWidget {
  const ProjectRail({super.key, required this.color, required this.child});
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      border: Border(left: BorderSide(color: color, width: 3)),
    ),
    padding: const EdgeInsets.only(left: 4),
    child: child,
  );
}

class ProjectGroupHeader extends StatelessWidget {
  const ProjectGroupHeader({
    super.key,
    required this.name,
    required this.project,
    required this.api,
    required this.color,
    required this.expanded,
    required this.onTap,
    this.onEdit,
  });

  final String name;
  final JsonMap? project;
  final ApiClient api;
  final Color color;
  final bool expanded;
  final VoidCallback onTap;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final id = project?['id'] as String?;
    final revision = asMap(project?['appearance'])['iconRevision'] as String?;
    final fallback = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Icon(
        Icons.folder_outlined,
        size: 20,
        color: colors.onSurfaceVariant,
      ),
    );
    return Semantics(
      button: true,
      expanded: expanded,
      child: ProjectRail(
        color: color,
        child: InkWell(
          onTap: onTap,
          onLongPress: onEdit,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox.square(
                    dimension: 32,
                    child: id == null || revision == null
                        ? fallback
                        : Image.network(
                            api.uri(
                              '/api/projects/${Uri.encodeComponent(id)}/icon',
                              {'v': revision},
                            ).toString(),
                            headers: api.headers,
                            cacheWidth: 96,
                            fit: BoxFit.contain,
                            excludeFromSemantics: true,
                            errorBuilder: (_, _, _) => fallback,
                          ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                AnimatedRotation(
                  turns: expanded ? .25 : 0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: Curves.easeInOutCubic,
                  child: Icon(
                    Icons.chevron_right,
                    size: 20,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
