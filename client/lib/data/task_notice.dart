class TaskNotice {
  const TaskNotice({
    required this.id,
    required this.threadId,
    required this.failed,
    this.questionId,
    this.preview,
    this.resolved = false,
  });
  factory TaskNotice.fromJson(Map<String, dynamic> value) => TaskNotice(
    id: value['id'] as String,
    threadId: value['threadId'] as String,
    failed: value['status'] == 'failed',
    questionId: value['questionId'] as String?,
    preview: value['preview'] as String?,
    resolved: value['status'] == 'resolved',
  );
  final String id;
  final String threadId;
  final bool failed;
  final String? questionId, preview;
  final bool resolved;
  bool get question => questionId != null;
  String get key =>
      question ? 'question:$threadId:$questionId' : 'task:$threadId';
  String get title => question
      ? 'Требуется ваш ответ'
      : failed
      ? 'Шаг завершился с ошибкой'
      : 'Шаг завершён';
  String get body => preview ?? 'Нажмите, чтобы открыть чат';
}

class TaskNotificationSettings {
  const TaskNotificationSettings({
    this.platform = 'unsupported',
    this.permission = 'unavailable',
    this.enabled = false,
    this.batteryExempt = false,
    this.hasConnectionChannel = false,
    this.connection = 'stopped',
    this.error,
  });
  factory TaskNotificationSettings.fromJson(Map<String, dynamic> value) =>
      TaskNotificationSettings(
        platform: value['platform'] as String? ?? 'unsupported',
        permission: value['permission'] as String? ?? 'unavailable',
        enabled: value['enabled'] == true,
        batteryExempt: value['batteryExempt'] == true,
        hasConnectionChannel: value['hasConnectionChannel'] == true,
        connection: value['connection'] as String? ?? 'stopped',
        error: value['error'] as String?,
      );
  final String platform;
  final String permission;
  final bool enabled;
  final bool batteryExempt;
  final bool hasConnectionChannel;
  final String connection;
  final String? error;
  bool get android => platform == 'android';
  bool get available => android;
}
