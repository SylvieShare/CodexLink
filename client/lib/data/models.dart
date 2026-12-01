import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'file_diff.dart';

class ConversationItem extends ChangeNotifier {
  ConversationItem(
    this.id,
    this.turnId,
    JsonMap value, {
    this.streaming = false,
  }) : data = Map.of(value);
  final String id;
  final String turnId;
  JsonMap data;
  final Map<String, StringBuffer> _pending = {};
  bool streaming;
  List<FileDiff>? _diffs;
  List<FileDiff> get fileDiffs =>
      _diffs ??= type == 'turnDiff' && data['diff'] is String
      ? parseUnifiedDiff(data['diff'] as String)
      : combineFileChanges(asMaps(data['changes']));
  String get type => data['type'] as String? ?? 'unknown';
  String get text => data['text'] as String? ?? '';
  void replace(JsonMap value, {required bool isStreaming}) {
    _pending.clear();
    _diffs = null;
    data = Map.of(value);
    streaming = isStreaming;
    notifyListeners();
  }

  void append(String field, String delta) {
    _pending.putIfAbsent(field, StringBuffer.new).write(delta);
  }

  int fieldLength(String field) =>
      (data[field] as String? ?? '').length + (_pending[field]?.length ?? 0);
  void flush() {
    for (final entry in _pending.entries) {
      data[entry.key] = '${data[entry.key] ?? ''}${entry.value}';
    }
    _pending.clear();
    notifyListeners();
  }
}

class TokenUsage {
  const TokenUsage(
    this.total,
    this.last,
    this.window,
    this.input,
    this.output,
    this.cached,
    this.reasoning,
  );
  factory TokenUsage.fromJson(JsonMap value) {
    final total = asMap(value['total']);
    final last = asMap(value['last']);
    return TokenUsage(
      (total['totalTokens'] as num?)?.toInt(),
      (last['totalTokens'] as num?)?.toInt(),
      (value['modelContextWindow'] as num?)?.toInt(),
      (total['inputTokens'] as num?)?.toInt(),
      (total['outputTokens'] as num?)?.toInt(),
      (total['cachedInputTokens'] as num?)?.toInt(),
      (total['reasoningOutputTokens'] as num?)?.toInt(),
    );
  }
  final int? total, last, window, input, output, cached, reasoning;
  double? get fraction =>
      last != null && last! >= 0 && window != null && window! > 0
      ? (last! / window!).clamp(0, 1).toDouble()
      : null;
}

String compactNumber(num? value) {
  if (value == null) return '—';
  String short(num factor, String suffix) {
    final n = (value / factor).toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return '${n.replaceAll('.', ',')} $suffix';
  }
  if (value >= 1000000000) return short(1000000000, 'млрд');
  if (value >= 1000000) return short(1000000, 'млн');
  if (value >= 1000) return short(1000, 'тыс.');
  return value.toString().replaceAll('.', ',');
}

String reasoningLabel(String? value) => switch (value) {
  'none' => 'Без рассуждений',
  'minimal' => 'Минимальная',
  'low' => 'Низкая',
  'medium' => 'Средняя',
  'high' => 'Высокая',
  'xhigh' => 'Очень высокая',
  'max' => 'Максимальная',
  'ultra' => 'Предельная',
  _ => 'По умолчанию',
};

String goalStatus(String? value) => switch (value) {
  'active' => 'В работе',
  'paused' => 'Приостановлено',
  'blocked' => 'В очереди',
  'usageLimited' => 'Достигнут лимит',
  'budgetLimited' => 'Бюджет исчерпан',
  'complete' => 'Завершено',
  _ => 'Состояние неизвестно',
};

String threadTitle(JsonMap thread) {
  final name = (thread['name'] as String?)?.trim();
  if (name != null && name.isNotEmpty) return name;
  final raw = (thread['preview'] as String? ?? '').trim();
  final text = raw
      .split(RegExp(r'К сообщению приложены следующие файлы|\u7528\u6237\u4e3a\u672c\u6761\u6d88\u606f\u4e0a\u4f20\u4e86\u4ee5\u4e0b\u9644\u4ef6|<codexlink_attachments>'))
      .first
      .trim();
  return text.isNotEmpty
      ? text
      : raw.isNotEmpty
      ? 'Сообщение с вложением'
      : 'Новый чат';
}

String threadLocation(JsonMap thread) {
  final path = (thread['cwd'] as String? ?? '').replaceAll('\\', '/');
  final parts = path.split('/').where((p) => p.isNotEmpty);
  return parts.isEmpty ? 'На компьютере' : parts.last;
}

String threadSourceLabel(JsonMap thread) {
  final source = thread['source'];
  if (source is Map) return 'Подзадача';
  return switch (source) {
    'cli' => 'Терминал',
    'vscode' => 'Редактор',
    'exec' => 'Команда',
    'appServer' => 'Приложение',
    _ => 'Помощник',
  };
}
