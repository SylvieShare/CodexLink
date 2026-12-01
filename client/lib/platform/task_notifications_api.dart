import '../data/task_notice.dart';

/// The Android service can outlive the Flutter engine.
abstract class TaskNotificationPlatform {
  void Function(TaskNotice)? onNotice;
  void Function(String)? onOpenThread;
  void Function(String)? onWarning;
  Future<TaskNotificationSettings> configure(
    Uri base,
    String? token,
    bool supported,
  );
  Future<TaskNotificationSettings> settings();
  Future<TaskNotificationSettings> enable();
  Future<TaskNotificationSettings> disable();
  Future<void> backgroundAccess();
  Future<void> notificationSettings();
  Future<void> connectionChannelSettings() async {}
  Future<void> setVisibleThread(String? threadId) async {}
  Future<void> clear();
  void dispose();
}
