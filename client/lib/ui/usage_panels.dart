import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/app_controller.dart';
import '../data/conversation_controller.dart';
import '../data/models.dart';

Future<void> showAccountPanel(
  BuildContext context,
  AppController controller,
) async {
  controller.refreshUsage();
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 600),
    builder: (context) => SafeArea(
      child: FractionallySizedBox(
        heightFactor: .82,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => AccountPanel(controller: controller),
        ),
      ),
    ),
  );
}

class AccountPanel extends StatelessWidget {
  const AccountPanel({super.key, required this.controller});
  final AppController controller;
  @override
  Widget build(BuildContext context) {
    final value = controller.accountUsage;
    final account = asMap(asMap(value['account'])['account']);
    final tokens = asMap(value['tokens']);
    final summary = asMap(tokens['summary']);
    final today = asMaps(tokens['dailyUsageBuckets'])
        .where((b) => b['startDate'] == value['today'])
        .firstOrNull;
    final limits = asMap(value['rateLimits']);
    final byId = asMap(limits['rateLimitsByLimitId']);
    final buckets = byId.isNotEmpty
        ? byId.entries.map((e) => (e.key, asMap(e.value))).toList()
        : <(String, JsonMap)>[('codex', asMap(limits['rateLimits']))];
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Расход аккаунта',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              tooltip: 'Обновить статистику',
              onPressed: () => controller.refreshUsage(force: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        Text(
          account['email'] as String? ?? 'Аккаунт на компьютере',
          style: TextStyle(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(
              child: _stat(context, 'Токены за сегодня', today?['tokens'] as num?),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _stat(
                context,
                'Всего токенов',
                summary['lifetimeTokens'] as num?,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'Дата статистики ${value['today'] ?? 'ожидание данных'} · ${value['timeZone'] ?? ''}\nДневные данные могут запаздывать. Часовой пояс расчёта не указан.',
          style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
        ),
        if (value['tokensError'] != null || value['error'] != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              'Расход токенов недоступен: ${value['tokensError'] ?? value['error']}',
              style: TextStyle(fontSize: 12, color: colors.error),
            ),
          ),
        const SizedBox(height: 26),
        const Text(
          'Лимиты использования',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        if (value['limitsError'] != null)
          Text(
            'Не удалось обновить лимиты. Показаны последние данные.',
            style: TextStyle(fontSize: 12, color: colors.error),
          ),
        for (final (id, bucket) in buckets) ...[
          if (buckets.length > 1)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                bucket['limitName'] as String? ?? id,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          for (final key in ['primary', 'secondary'])
            if ([300, 10080].contains(asMap(bucket[key])['windowDurationMins']))
              QuotaRow(window: asMap(bucket[key])),
        ],
        if (!buckets.any(
          (b) => ['primary', 'secondary'].any(
            (k) => [300, 10080].contains(asMap(b.$2[k])['windowDurationMins']),
          ),
        ))
          Text(
            value['limitsError'] == null ? 'Нет доступных данных о лимитах аккаунта.' : 'Данные о лимитах недоступны.',
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
        const SizedBox(height: 16),
        Text(
          'Расход обновлён: ${_date(value['tokensUpdatedAt'])}\nЛимиты обновлены: ${_date(value['limitsUpdatedAt'])}',
          style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        Text(
          'Общий расход аккаунта включает работу во всех клиентах.',
          style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _stat(BuildContext context, String label, num? count) => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 7),
        Text(
          compactNumber(count),
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
        ),
        Text(count?.toString() ?? 'ожидание данных', style: const TextStyle(fontSize: 11)),
      ],
    ),
  );
  String _date(dynamic value) {
    final date = value is String ? DateTime.tryParse(value)?.toLocal() : null;
    return date == null
        ? 'ожидание данных'
        : '${date.month}/${date.day} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }
}

class QuotaRow extends StatelessWidget {
  const QuotaRow({super.key, required this.window});
  final JsonMap window;
  @override
  Widget build(BuildContext context) {
    final used = window['usedPercent'] as num?;
    final reset = window['resetsAt'] as num?;
    final date = reset == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(reset.toInt() * 1000).toLocal();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        children: [
          Row(
            children: [
              Text(
                window['windowDurationMins'] == 300
                    ? '5 часов'
                    : 'Недельный лимит',
              ),
              const Spacer(),
              Text(
                used == null ? 'ожидание данных' : 'Использовано $used%',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 9),
          LinearProgressIndicator(
            value: used == null ? null : (used / 100).clamp(0, 1).toDouble(),
            minHeight: 7,
            borderRadius: BorderRadius.circular(8),
          ),
          if (date != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Сброс ${date.month}/${date.day} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}(время устройства)',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

Future<void> showSessionUsage(
  BuildContext context,
  ConversationController controller,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 560),
  builder: (context) => SafeArea(
    child: ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final usage = controller.usage;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Чат и контекст',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 20),
              _metric('Токенов в чате', usage.total),
              _metric('Входящие', usage.input),
              _metric('Из них из кеша', usage.cached),
              _metric('Исходящие', usage.output),
              _metric('Из них на рассуждения', usage.reasoning),
              const Divider(height: 28),
              _metric('Окно контекста', usage.window),
              _metric('Последнее заполнение контекста', usage.last),
              const SizedBox(height: 10),
              Text(
                usage.fraction == null
                    ? 'Нет данных о заполнении'
                    : 'Контекст заполнен на ${(usage.fraction! * 100).toStringAsFixed(1)}%',
              ),
              const SizedBox(height: 8),
              if (usage.fraction != null)
                LinearProgressIndicator(
                  value: usage.fraction,
                  borderRadius: BorderRadius.circular(8),
                  minHeight: 7,
                ),
              const SizedBox(height: 18),
              const Text(
                'Доля рассчитана по последнему отчёту помощника с учётом входа и выхода. После сокращения контекста доля может уменьшиться. Кеш и рассуждения уже учтены в общем расходе.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        );
      },
    ),
  ),
);

Widget _metric(String label, num? value) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 5),
  child: Row(
    children: [
      Expanded(child: Text(label)),
      Text(
        value?.toString() ?? 'ожидание данных',
        style: const TextStyle(fontWeight: FontWeight.w500),
      ),
    ],
  ),
);
