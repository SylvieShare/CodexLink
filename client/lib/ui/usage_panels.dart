import 'dart:async';

import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/app_controller.dart';
import '../data/conversation_controller.dart';

const _week = 7 * 24 * 60;

Iterable<JsonMap> _windows(JsonMap bucket) sync* {
  for (final key in ['primary', 'secondary']) {
    final window = asMap(bucket[key]);
    if (window['windowDurationMins'] is num) yield window;
  }
}

JsonMap weeklyQuota(JsonMap usage) {
  final limits = asMap(usage['rateLimits']);
  final overall = asMap(limits['rateLimits']);
  final byId = asMap(limits['rateLimitsByLimitId']);
  final buckets = [
    asMap(byId['codex']),
    if (overall['limitId'] == null || overall['limitId'] == 'codex') overall,
  ];
  for (final bucket in buckets) {
    for (final window in _windows(bucket)) {
      if (window['windowDurationMins'] == _week) return window;
    }
  }
  return {};
}

double? _used(JsonMap window) =>
    (window['usedPercent'] as num?)?.clamp(0, 100).toDouble();

String _percent(double? used) => used == null
    ? '—'
    : '${used.toStringAsFixed(used == used.round() ? 0 : 1).replaceAll('.', ',')}%';

String _reset(JsonMap window) {
  final stamp = window['resetsAt'] as num?;
  if (stamp == null) return 'Сброс неизвестен';
  final date = DateTime.fromMillisecondsSinceEpoch(stamp.toInt() * 1000)
      .toLocal();
  String pad(int v) => v.toString().padLeft(2, '0');
  return 'Сброс ${pad(date.day)}.${pad(date.month)}, ${pad(date.hour)}:${pad(date.minute)}';
}

double? elapsedWeekPercent(JsonMap window, DateTime now) {
  final reset = window['resetsAt'];
  if (reset is! num || reset <= 0 || window['windowDurationMins'] != _week) {
    return null;
  }
  const length = Duration(minutes: _week);
  final remaining = reset * 1000 - now.millisecondsSinceEpoch;
  return (100 * (1 - remaining / length.inMilliseconds))
      .clamp(0, 100)
      .toDouble();
}

class ContextUsage extends StatelessWidget {
  const ContextUsage({super.key, required this.controller});
  final ConversationController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fraction = controller.usage.fraction;
    final label = fraction == null ? '—' : '${(fraction * 100).round()}%';
    final blue = Theme.of(context).brightness == Brightness.dark ? Colors.blue.shade300 : Colors.blue.shade700;
    return IconButton(
      key: const ValueKey('context-ring'),
      padding: const EdgeInsets.symmetric(horizontal: 2),
      tooltip: fraction == null ? 'Контекст: нет данных' : 'Контекст чата: $label',
      onPressed: () => showModalBottomSheet<void>(
        context: context, showDragHandle: true, useSafeArea: true,
        builder: (_) => ListenableBuilder(listenable: controller, builder: (context, _) {
          final current = controller.usage.fraction;
          return SafeArea(top: false, child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Контекст чата', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(current == null ? 'Данных о заполнении пока нет.' : 'Занято ${(current * 100).round()}% окна контекста.'),
            ]),
          ));
        }),
      ),
      icon: ExcludeSemantics(child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox.square(dimension: 28, child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(child: CircularProgressIndicator(value: fraction ?? 0, strokeWidth: 2.5,
                  strokeCap: StrokeCap.round, color: blue, backgroundColor: colors.surfaceContainerHighest)),
              Padding(padding: const EdgeInsets.all(4), child: FittedBox(fit: BoxFit.scaleDown,
                child: Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)))),
            ],
          )),
          const SizedBox(height: 2),
          Text('Контекст', maxLines: 1, style: TextStyle(
            fontSize: 10, height: 1.1, color: colors.onSurfaceVariant,
          )),
        ],
      )),
    );
  }
}

class WeeklyUsage extends StatefulWidget {
  const WeeklyUsage({super.key, required this.controller});
  final AppController controller;
  @override
  State<WeeklyUsage> createState() => _WeeklyUsageState();
}

class _WeeklyUsageState extends State<WeeklyUsage> {
  late final Timer _clock;
  num? _refreshedReset;
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      final reset = weeklyQuota(controller.accountUsage)['resetsAt'];
      if (reset is! num) return;
      if (controller.usable &&
          reset * 1000 <= DateTime.now().millisecondsSinceEpoch &&
          reset != _refreshedReset) {
        _refreshedReset = reset;
        unawaited(controller.refreshUsage(force: true));
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final window = weeklyQuota(controller.accountUsage);
      final used = _used(window);
      final label = _percent(used);
      final elapsed = elapsedWeekPercent(window, DateTime.now());
      final colors = Theme.of(context).colorScheme;
      void open() => showLimits(context, controller);
      final summary =
          'Недельный расход: $label. Прошло недели: ${_percent(elapsed)}. ${_reset(window)}';
      return IconButton(
        key: const ValueKey('weekly-limit-ring'),
        tooltip: '$summary. Показать лимиты',
        onPressed: open,
        icon: ExcludeSemantics(
          child: SizedBox.square(
            dimension: 40,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: CircularProgressIndicator(
                    value: (used ?? 0) / 100,
                    strokeWidth: 3,
                    backgroundColor: colors.surfaceContainerHighest,
                    strokeCap: StrokeCap.round,
                  ),
                ),
                Positioned.fill(
                  left: 5,
                  top: 5,
                  right: 5,
                  bottom: 5,
                  child: CircularProgressIndicator(
                    key: const ValueKey('weekly-time-ring'),
                    value: (elapsed ?? 0) / 100,
                    strokeWidth: 2,
                    color: colors.tertiary,
                    backgroundColor: colors.surfaceContainerHighest,
                    strokeCap: StrokeCap.round,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

Future<void> showLimits(BuildContext context, AppController controller) async {
  controller.refreshUsage();
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (_) => SafeArea(
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => LimitsPanel(controller: controller),
      ),
    ),
  );
}

class LimitsPanel extends StatelessWidget {
  const LimitsPanel({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final usage = controller.accountUsage;
    final limits = asMap(usage['rateLimits']);
    final overall = asMap(limits['rateLimits']);
    final byId = asMap(limits['rateLimitsByLimitId']);
    final buckets = {
      if (overall.isNotEmpty)
        (overall['limitId'] as String? ?? 'codex'): overall,
      for (final e in byId.entries) e.key: asMap(e.value),
    };
    final hasWindows = buckets.values.any((b) => _windows(b).isNotEmpty);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Лимиты использования',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: 'Обновить лимиты',
                onPressed: () => controller.refreshUsage(force: true),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (usage['limitsError'] != null || usage['error'] != null)
            Text(
              hasWindows
                  ? 'Показаны последние доступные данные.'
                  : 'Не удалось получить лимиты.',
            ),
          if (!hasWindows &&
              usage['limitsError'] == null &&
              usage['error'] == null)
            const Text('Данные о лимитах пока недоступны.'),
          for (final e in buckets.entries) ...[
            if (buckets.length > 1 && _windows(e.value).isNotEmpty)
              Text(
                e.value['limitName'] as String? ?? e.key,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            for (final window in _windows(e.value)) QuotaRow(window: window),
          ],
        ],
      ),
    );
  }
}

class QuotaRow extends StatelessWidget {
  const QuotaRow({super.key, required this.window});
  final JsonMap window;
  @override
  Widget build(BuildContext context) {
    final used = _used(window);
    final duration = window['windowDurationMins'];
    final title = switch (duration) {
      _week => 'Недельный лимит',
      300 => '5 часов',
      _ => 'Период: $duration мин',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Text(_percent(used)),
            ],
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: (used ?? 0) / 100,
            minHeight: 6,
            borderRadius: BorderRadius.circular(6),
          ),
          if (duration == _week) ...[
            const SizedBox(height: 6),
            Text(
              'Прошло недели: ${_percent(elapsedWeekPercent(window, DateTime.now()))}',
              style: TextStyle(color: Theme.of(context).colorScheme.tertiary),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            [
              if (used != null) 'Осталось ${_percent(100 - used)}',
              _reset(window),
            ].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
