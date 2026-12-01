import 'package:flutter/material.dart';

import '../data/conversation_controller.dart';
import '../data/api_client.dart';

class TaskActivity extends StatelessWidget {
  const TaskActivity({
    super.key,
    required this.controller,
    this.onStop,
  });
  final ConversationController controller;
  final VoidCallback? onStop;
  @override
  Widget build(BuildContext context) {
    final waiting = controller.approvals.any(
      (a) =>
          a['method'] != 'item/tool/requestUserInput' ||
          asMap(a['params'])['isBlocking'] != false,
    );
    final active = controller.activeTurnId != null && !waiting;
    final label = controller.sending
        ? 'Отправка'
        : waiting
        ? 'Ожидает ответа или разрешения'
        : active
        ? controller.activity ?? 'Выполняется'
        : controller.goal?['status'] == 'active'
        ? 'Цель активна · Ожидание следующего шага'
        : null;
    if (label == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
      child: Row(children: [
        if (active || controller.sending)
          const SizedBox.square(dimension: 13, child: CircularProgressIndicator(strokeWidth: 1.8))
        else
          Icon(waiting ? Icons.pending_actions_outlined : Icons.sync, size: 15),
        const SizedBox(width: 9),
        Flexible(child: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
          child: Text(label, key: ValueKey(label),
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        )),
        if (controller.activeTurnId != null)
          IconButton(
            tooltip: 'Остановить шаг и приостановить цель',
            onPressed: onStop,
            icon: const Icon(Icons.stop_circle_outlined, size: 21),
          ),
      ]),
    );
  }
}
