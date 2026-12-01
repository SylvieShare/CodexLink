import 'package:flutter/material.dart';

/// A thread's identity stays visible while its trailing actions are revealed.
class ThreadListTile extends StatefulWidget {
  const ThreadListTile({
    super.key,
    required this.id,
    required this.title,
    required this.subtitle,
    required this.running,
    required this.selected,

    required this.onOpen,
    required this.onArchive,
    required this.onClose,
    this.archived = false,
    this.busy = false,
    this.closing = false,
  });

  final String id;
  final String title;
  final String subtitle;
  final bool running;
  final bool selected;

  final bool archived;
  final bool busy;
  final bool closing;

  final VoidCallback onOpen;
  final VoidCallback? onArchive;
  final VoidCallback? onClose;

  @override
  State<ThreadListTile> createState() => _ThreadListTileState();
}

class _ThreadListTileState extends State<ThreadListTile> {
  final _dialogRevision = ValueNotifier(0);
  bool _dialogOpen = false;
  @override
  void didUpdateWidget(covariant ThreadListTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_dialogOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _dialogRevision.value++;
      });
    }
  }

  Future<void> _showActions() async {
    if (widget.busy || _dialogOpen) return;
    _dialogOpen = true;
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => ValueListenableBuilder(
        valueListenable: _dialogRevision,
        builder: (context, _, _) => AlertDialog(
          title: Text(
            widget.title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: Icon(
                  widget.archived
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                ),
                title: Text(
                  widget.archived ? 'Восстановить чат' : 'Архивировать чат',
                ),
                enabled: !widget.busy && widget.onArchive != null,
                onTap: !widget.busy && widget.onArchive != null
                    ? () => Navigator.pop(
                        dialogContext,
                        widget.archived ? 'restore' : 'archive',
                      )
                    : null,
              ),
              if (widget.running && !widget.closing)
                ListTile(
                  leading: const Icon(Icons.close_rounded),
                  title: const Text('Закрыть чат'),
                  enabled: !widget.busy && widget.onClose != null,
                  onTap: !widget.busy && widget.onClose != null
                      ? () => Navigator.pop(dialogContext, 'close')
                      : null,
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
          ],
        ),
      ),
    );
    _dialogOpen = false;
    if (!mounted || widget.busy) return;
    if ((action == 'archive' && !widget.archived) ||
        (action == 'restore' && widget.archived)) {
      widget.onArchive?.call();
    } else if (action == 'close' && widget.running && !widget.closing) {
      widget.onClose?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final runningColor = theme.brightness == Brightness.dark
        ? const Color(0xff7cdcc0)
        : const Color(0xff147d64);
    return Material(
      key: ValueKey('thread-surface-${widget.id}'),
      color: widget.running
          ? runningColor.withValues(alpha: .10)
          : widget.selected
          ? colors.secondaryContainer.withValues(alpha: .7)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: widget.selected
            ? BorderSide(color: colors.primary.withValues(alpha: .55))
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: ValueKey('thread-open-${widget.id}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12),
        minLeadingWidth: 20,
        horizontalTitleGap: 10,
        leading: widget.busy
            ? const SizedBox(
                width: 19,
                height: 19,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                widget.running
                    ? Icons.motion_photos_on_rounded
                    : Icons.chat_bubble_outline_rounded,
                size: 19,
                color: widget.running ? runningColor : colors.onSurfaceVariant,
              ),
        title: Text(
          widget.title.replaceAll('\n', ' '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 14,
            color: widget.running ? runningColor : colors.onSurface,
            fontWeight: widget.running ? FontWeight.w600 : FontWeight.normal,
          ),
        ),
        subtitle: Text(
          '${widget.running ? 'В работе · ' : ''}${widget.closing ? 'Закрывается · ' : ''}${widget.subtitle}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11),
        ),
        onLongPress: widget.busy ? null : _showActions,
        onTap: widget.busy ? null : widget.onOpen,
      ),
    );
  }

  @override
  void dispose() {
    _dialogRevision.dispose();
    super.dispose();
  }
}
