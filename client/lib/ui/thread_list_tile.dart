import 'package:flutter/material.dart';

class ThreadListTile extends StatefulWidget {
  const ThreadListTile({
    super.key,
    required this.id,
    required this.title,
    this.onRename,
    required this.running,
    this.hasQuestion = false,

    required this.onOpen,
    required this.onArchive,
    required this.onClose,
    this.externalWriter = false,
    this.unread = false,
    this.archived = false,
    this.busy = false,
    this.closing = false,
  });

  final String id;
  final String title;
  final Future<void> Function(String)? onRename;
  final bool running;
  final bool hasQuestion;

  final bool externalWriter;
  final bool unread;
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
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Переименовать'),
                enabled: !widget.busy && widget.onRename != null,
                onTap: !widget.busy && widget.onRename != null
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
      color: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        value: widget.closing
            ? 'Закрывается'
            : widget.hasQuestion
            ? 'Ожидает вашего ответа'
            : widget.running
            ? 'В работе'
            : null,
        child: ListTile(
          key: ValueKey('thread-open-${widget.id}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          minTileHeight: 48,
          dense: true,
          title: Row(children:[
            SizedBox(width:26, height:26, child: Stack(alignment:Alignment.center,children:[
              if (widget.hasQuestion)
                Tooltip(message: 'Ожидает вашего ответа', excludeFromSemantics: true, child: Icon(Icons.help_outline_rounded,
                    key: ValueKey('thread-question-${widget.id}'), size: 21, color: colors.primary))
              else if (widget.running || widget.busy)
                SizedBox.square(dimension:17,child:CircularProgressIndicator(
                  key:ValueKey('thread-progress-${widget.id}'),strokeWidth:2,
                  value:MediaQuery.disableAnimationsOf(context) ? .7 : null,
                  color:widget.running ? runningColor : colors.primary,
                  semanticsLabel:widget.running ? 'В работе' : 'Обработка')),
              if (!widget.hasQuestion && !widget.running && !widget.busy && widget.unread)
                Tooltip(message:'Новый результат',child:Icon(Icons.task_alt_rounded,
                    key:ValueKey('thread-unread-${widget.id}'),size:20,color:colors.primary)),
              if (widget.externalWriter)
                Align(alignment:widget.hasQuestion || widget.running || widget.busy || widget.unread ? Alignment.bottomRight : Alignment.center,
                  child:Semantics(label:'Чатом управляет другой клиент',child:Tooltip(
                    excludeFromSemantics:true, message:'Чатом управляет другой клиент',
                    child: widget.hasQuestion || widget.running || widget.busy || widget.unread
                      ? Icon(Icons.lock_rounded,size:12,color:Colors.amber.shade700)
                      : CustomPaint(size:const Size.square(22),painter:_ClientLockPainter(
                          theme.brightness==Brightness.dark ? Colors.amber.shade300 : Colors.amber.shade900))))),
            ])),
            const SizedBox(width:8),
            Expanded(child:Text(widget.title.replaceAll('\n',' '),maxLines:2,overflow:TextOverflow.ellipsis,
              style:TextStyle(fontSize:14,color:widget.running ? runningColor : colors.onSurface,
                  fontWeight: widget.running || widget.unread ? FontWeight.w600 : FontWeight.normal))),
          ]),
          onLongPress: widget.busy ? null : _showActions,
          onTap: widget.busy ? null : widget.onOpen,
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

class _ClientLockPainter extends CustomPainter {
  const _ClientLockPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(11, 15)
        ..lineTo(3, 15)
        ..quadraticBezierTo(2, 15, 2, 14)
        ..lineTo(2, 5)
        ..quadraticBezierTo(2, 4, 3, 4)
        ..lineTo(17, 4)
        ..quadraticBezierTo(18, 4, 18, 5)
        ..lineTo(18, 7)
        ..moveTo(8, 15)
        ..lineTo(8, 18)
        ..moveTo(5, 18)
        ..lineTo(11, 18),
      pen,
    );
    canvas.drawPath(
      Path()
        ..moveTo(15, 13)
        ..lineTo(15, 11)
        ..cubicTo(15, 8, 19, 8, 19, 11)
        ..lineTo(19, 13),
      pen,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(13.5, 13, 7, 6),
        const Radius.circular(1.3),
      ),
      pen,
    );
  }

  @override
  bool shouldRepaint(_ClientLockPainter oldDelegate) =>
      color != oldDelegate.color;
}
