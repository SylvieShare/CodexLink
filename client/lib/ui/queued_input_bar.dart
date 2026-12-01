import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/conversation_controller.dart';
import 'composer_status_bar.dart';

class QueuedInputBar extends StatelessWidget {
  const QueuedInputBar({super.key, required this.controller});
  final ConversationController controller;

  @override
  Widget build(BuildContext context) {
    final pending = controller.pendingQueueAction;
    final pendingInput = asMap(pending?['submission']);
    final entries = [
      ...controller.queuedInputs,
      if (pending != null &&
          !controller.queuedInputs.any((q) => q['id'] == pendingInput['id']))
        pendingInput,
    ];
    if (entries.isEmpty &&
        controller.acceptedSteers.isEmpty &&
        controller.queueError == null) {
      return const SizedBox.shrink();
    }
    return Column(
      key: const ValueKey('queued-input-bar'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final input in controller.acceptedSteers)
          ComposerStatusBar(
            key: ValueKey('accepted-steer-${input['id']}'),
            icon: Icons.hourglass_top_rounded,
            title: controller.activeTurnId == input['turnId']
                ? 'Передано помощнику · В очереди'
                : 'Передано помощнику · Ждём подтверждения',
            subtitle: input['text'] as String? ?? '',
            onTap: () => _showSubmitted(context),
            actions: [
              IconButton(
                tooltip: 'Проверить состояние уточнения',
                onPressed: controller.loading ? null : controller.reload,
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
        if (controller.queueError != null)
          ComposerStatusBar(
            icon: Icons.error_outline,
            title: 'К отправке · Синхронизация недоступна',
            subtitle: controller.queueError!,
            onTap: controller.refreshQueue,
            actions: [
              IconButton(
                tooltip: 'Обновить очередь',
                onPressed: controller.refreshQueue,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            ],
          ),
        for (final input in entries)
          _entry(context, input, pendingInput, pending != null),
      ],
    );
  }

  Widget _entry(
    BuildContext context,
    JsonMap input,
    JsonMap pendingInput,
    bool hasPending,
  ) {
    final isPending = hasPending && pendingInput['id'] == input['id'];
    final enabled = controller.canControl && !hasPending && !controller.sending;
    final state = isPending
        ? controller.queueActionBusy
              ? 'Обработка…'
              : 'Нужно проверить результат'
        : 'Отправить после текущего шага';
    final text = input['text'] as String? ?? '';
    final details = _details(input);
    return ComposerStatusBar(
      icon: Icons.playlist_add_check_rounded,
      title: 'К отправке · $state',
      subtitle: text.isEmpty ? details : text,
      onTap: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('К отправке · $state'),
          content: SingleChildScrollView(
            child: SelectableText(
              [
                if (text.isNotEmpty) text,
                if (details.isNotEmpty) details,
              ].join('\n\n'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      ),
      actions: isPending
          ? [
              IconButton(
                tooltip: 'Проверить результат',
                onPressed: controller.queueActionBusy
                    ? null
                    : controller.reconcileQueueAction,
                icon: const Icon(Icons.refresh, size: 20),
              ),
              IconButton(
                tooltip: 'Вернуть копию',
                onPressed: controller.queueActionBusy
                    ? null
                    : () => _restoreCopy(context),
                icon: const Icon(Icons.content_copy_outlined, size: 18),
              ),
            ]
          : [
              IconButton(
                tooltip: controller.activeTurnId == null ? 'Отправить сейчас' : 'Уточнить сейчас',
                onPressed: enabled
                    ? () => controller.actOnQueuedInput(input, sendNow: true)
                    : null,
                icon: const Icon(Icons.send_outlined, size: 18),
              ),
              IconButton(
                tooltip: 'Отозвать',
                onPressed: enabled
                    ? () => controller.actOnQueuedInput(input, sendNow: false)
                    : null,
                icon: const Icon(Icons.undo_rounded, size: 20),
              ),
            ],
    );
  }

  Future<void> _showSubmitted(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Передано помощнику'),
      content: const Text(
        'Уточнение уже передано помощнику. Сообщение ожидает обработки. Его нельзя отозвать. Кнопка справа обновляет состояние.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Понятно'),
        ),
      ],
    ),
  );

  Future<void> _restoreCopy(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Вернуть копию сообщения'),
        content: const Text('Сначала проверьте историю. Копирование не отзывает отправленное сообщение. Повторная отправка может запустить задачу дважды.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Проверить ещё раз'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Вернуть копию'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.restoreUnconfirmedQueueCopy();
  }

  String _details(JsonMap input) {
    final files = asMaps(input['attachments']).length;
    final references = asMaps(input['references']).length;
    return [
      if (files > 0) 'Вложения: $files',
      if (references > 0) 'Ссылки: $references',
    ].join(' · ');
  }
}
