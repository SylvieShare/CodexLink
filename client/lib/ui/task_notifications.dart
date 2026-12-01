import 'dart:async';

import 'package:flutter/material.dart';

import '../data/task_notification_controller.dart';

class TaskNotificationToasts extends StatelessWidget {
  const TaskNotificationToasts({super.key, required this.controller});
  final TaskNotificationController controller;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (controller.warning != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(16),
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
                child: Row(
                  children: [
                    Expanded(child: Text(controller.warning!)),
                    IconButton(
                      tooltip: 'Скрыть уведомление',
                      onPressed: controller.dismissWarning,
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
              ),
            ),
          ),
        for (final notice in controller.notices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              key: ValueKey('task-notice-${notice.id}'),
              elevation: 6,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => controller.open(notice),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                  child: Row(
                    children: [
                      Icon(
                        notice.question
                            ? Icons.help_outline
                            : notice.failed
                            ? Icons.error_outline
                            : Icons.task_alt,
                        color: notice.failed
                            ? Theme.of(context).colorScheme.error
                            : Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              notice.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              notice.body,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Отключить уведомления о задачах',
                        onPressed: () => controller.dismiss(notice.id),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

Future<void> showTaskNotificationSettings(
  BuildContext context,
  TaskNotificationController controller,
) async {
  await controller.refresh();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => _NotificationStatusWatch(
      controller: controller,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final settings = controller.settings;
          final supported = controller.serverSupported;
          final systemEnabled =
              settings.enabled && settings.permission == 'granted';
          return AlertDialog(
            title: const Text('Уведомления о задачах'),
            content: SizedBox(
              width: 360,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      !settings.available
                          ? 'Платформа не поддерживает фоновые уведомления.'
                          : !supported
                          ? 'Обновите шлюз на компьютере для уведомлений о задачах.'
                          : settings.android
                          ? 'Получайте уведомления о вопросах и результатах задач. Нажмите на вопрос, чтобы открыть чат. Система покажет уведомление о фоновом подключении.'
                          : 'Пока страница открыта, вопросы и результаты появляются в системных уведомлениях или в правом верхнем углу страницы. Нажмите на вопрос, чтобы открыть чат.',
                    ),
                    if (settings.available && supported) ...[
                      const SizedBox(height: 14),
                      Text(
                        systemEnabled
                            ? 'Системные уведомления включены'
                            : settings.browser
                            ? 'Уведомления на странице'
                            : 'Фоновые уведомления выключены',
                      ),
                      if (settings.enabled && settings.android)
                        Text(switch (settings.connection) {
                          'connected' => 'Служба уведомлений подключена',
                          'connecting' => 'Подключение к службе уведомлений…',
                          'reconnecting' => 'Восстановление связи с уведомлениями…',
                          _ => 'Служба остановлена. Включите её снова',
                        }),
                      if (settings.enabled &&
                          settings.android &&
                          settings.connection != 'connected')
                        TextButton.icon(
                          onPressed: controller.busy ? null : controller.enable,
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Переподключиться'),
                        ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: controller.busy
                            ? null
                            : systemEnabled
                            ? controller.disable
                            : controller.enable,
                        icon: Icon(
                          systemEnabled
                              ? Icons.notifications_off_outlined
                              : Icons.notifications_active_outlined,
                        ),
                        label: Text(
                          systemEnabled
                              ? settings.browser
                                    ? 'Показывать на странице'
                                    : 'Отключить фоновые уведомления'
                              : 'Включить системные уведомления',
                        ),
                      ),
                      if (settings.permission == 'denied' ||
                          settings.permission == 'unavailable') ...[
                        const SizedBox(height: 8),
                        Text(
                          settings.browser &&
                                  settings.permission == 'unavailable'
                              ? 'Для уведомлений откройте защищённый адрес или локальную страницу и разрешите уведомления в браузере.'
                              : 'Уведомления запрещены. Проверьте настройки системы или браузера.',
                        ),
                        TextButton(
                          onPressed: controller.notificationSettings,
                          child: const Text('Настройки уведомлений'),
                        ),
                      ],
                      if (settings.android) ...[
                        const Divider(height: 24),
                        Text(
                          settings.batteryExempt
                              ? 'Работа при блокировке разрешена'
                              : 'Разрешите работу в фоне для уведомлений при заблокированном экране.',
                        ),
                        if (!settings.batteryExempt)
                          OutlinedButton(
                            onPressed: controller.backgroundAccess,
                            child: const Text('Разрешить работу при блокировке'),
                          ),
                        const SizedBox(height: 8),
                        const Text(
                          'На некоторых телефонах нужно разрешить автозапуск и фоновую работу. После принудительной остановки приложения откройте приложение снова, чтобы получать уведомления.',
                          style: TextStyle(fontSize: 12),
                        ),
                      ],
                    ],
                    if (settings.error != null ||
                        controller.warning != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        controller.warning ?? settings.error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Готово'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _NotificationStatusWatch extends StatefulWidget {
  const _NotificationStatusWatch({
    required this.controller,
    required this.child,
  });
  final TaskNotificationController controller;
  final Widget child;
  @override
  State<_NotificationStatusWatch> createState() =>
      _NotificationStatusWatchState();
}

class _NotificationStatusWatchState extends State<_NotificationStatusWatch> {
  Timer? _refresh;
  @override
  void initState() {
    super.initState();
    // Only read the local Android service while the settings route is visible.
    _refresh = Timer.periodic(const Duration(seconds: 2), (_) {
      if (widget.controller.settings.android) {
        unawaited(widget.controller.refresh());
      }
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
