import 'package:flutter/material.dart';

import '../data/models.dart';
import 'chat_status_indicator.dart';

class ThreadListTile extends StatefulWidget {
  const ThreadListTile({
    super.key,
    required this.id,
    required this.title,
    this.onRename,
    required this.status,

    required this.onOpen,
    required this.onArchive,
    required this.onClose,
    this.archived = false,
    this.closing = false,
  });

  final String id;
  final String title;
  final Future<void> Function(String)? onRename;
  final ChatStatus status;
  final bool archived;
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
    if (widget.status.busy || _dialogOpen) return;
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
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Переименовать'),
                enabled: !widget.status.busy && widget.onRename != null,
                onTap: !widget.status.busy && widget.onRename != null
                    ? () => Navigator.pop(dialogContext, 'rename')
                    : null,
              ),
              ListTile(
                leading: Icon(
                  widget.archived
                      ? Icons.unarchive_outlined
                      : Icons.archive_outlined,
                ),
                title: Text(
                  widget.archived ? 'Восстановить чат' : 'Архивировать чат',
                ),
                enabled: !widget.status.busy && widget.onArchive != null,
                onTap: !widget.status.busy && widget.onArchive != null
                    ? () => Navigator.pop(
                        dialogContext,
                        widget.archived ? 'restore' : 'archive',
                      )
                    : null,
              ),
              if (widget.status.running && !widget.closing)
                ListTile(
                  leading: const Icon(Icons.close_rounded),
                  title: const Text('Закрыть чат'),
                  enabled: !widget.status.busy && widget.onClose != null,
                  onTap: !widget.status.busy && widget.onClose != null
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
    if (!mounted || widget.status.busy) return;
    if (action == 'rename' && widget.onRename != null) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            _RenameDialog(title: widget.title, save: widget.onRename!),
      );
    } else if ((action == 'archive' && !widget.archived) ||
        (action == 'restore' && widget.archived)) {
      widget.onArchive?.call();
    } else if (action == 'close' && widget.status.running && !widget.closing) {
      widget.onClose?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final runningColor = chatRunningColor(theme.brightness);
    return Material(
      key: ValueKey('thread-surface-${widget.id}'),
      color: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        value: widget.closing
            ? 'Закрывается'
            : widget.status.hasQuestion
            ? 'Ожидает вашего ответа'
            : widget.status.running
            ? 'В работе'
            : null,
        child: ListTile(
          key: ValueKey('thread-open-${widget.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          minTileHeight: 48,
          dense: true,
          title: Row(children:[
            ChatStatusIndicator(id: widget.id, status: widget.status),
            const SizedBox(width:8),
            Expanded(child:Text(widget.title.replaceAll('\n',' '),maxLines:2,overflow:TextOverflow.ellipsis,
              style:TextStyle(fontSize:14,color:widget.status.running ? runningColor : colors.onSurface,
                  fontWeight: widget.status.running || widget.status.unread ? FontWeight.w600 : FontWeight.normal))),
          ]),
          onLongPress: widget.status.busy ? null : _showActions,
          onTap: widget.status.busy ? null : widget.onOpen,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _dialogRevision.dispose();
    super.dispose();
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.title, required this.save});
  final String title;
  final Future<void> Function(String) save;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final String _initial = widget.title
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim();
  late final _name = TextEditingController.fromValue(
    TextEditingValue(
      text: _initial,
      selection: TextSelection(baseOffset: 0, extentOffset: _initial.length),
    ),
  );
  bool _saving = false;
  String? _error;
  bool get _canSave =>
      !_saving && _name.text.trim().isNotEmpty && _name.text.trim() != _initial;

  Future<void> _submit() async {
    if (!_canSave) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save(_name.text.trim());
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: const Text('Переименовать чат'),
      content: TextField(
        controller: _name,
        autofocus: true,
        enabled: !_saving,
        decoration: InputDecoration(
          labelText: 'Название чата',
          errorText: _error,
        ),
        textInputAction: TextInputAction.done,
        onChanged: (_) => setState(() => _error = null),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _canSave ? _submit : null,
          child: Text(_saving ? 'Сохранение…' : 'Сохранить'),
        ),
      ],
    ),
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }
}
