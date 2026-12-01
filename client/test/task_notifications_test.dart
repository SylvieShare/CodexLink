import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/task_notice.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/ui/home_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:codex_link/data/task_notification_controller.dart';
import 'package:codex_link/platform/task_notifications_api.dart';
import 'package:codex_link/ui/task_notifications.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FixtureNotifications extends TaskNotificationPlatform {
  TaskNotificationSettings value = const TaskNotificationSettings(
    platform: 'android',
    permission: 'denied',
  );
  int enables = 0;
  int clears = 0;
  int batteryRequests = 0;
  Completer<TaskNotificationSettings>? pending;
  @override
  Future<TaskNotificationSettings> configure(
    Uri base,
    String? token,
    bool supported,
  ) async => value;
  @override
  Future<TaskNotificationSettings> settings() async => value;
  @override
  Future<TaskNotificationSettings> enable() async {
    enables++;
    if (pending != null) return pending!.future;
    return value = const TaskNotificationSettings(
      platform: 'android',
      permission: 'granted',
      enabled: true,
      connection: 'connected',
    );
  }

  @override
  Future<TaskNotificationSettings> disable() async =>
      value = const TaskNotificationSettings(
        platform: 'android',
        permission: 'granted',
      );
  @override
  Future<void> backgroundAccess() async {
    batteryRequests++;
  }

  @override
  Future<void> notificationSettings() async {}
  @override
  Future<void> clear() async {
    clears++;
  }

  @override
  void dispose() {}
}

TaskNotice notice(int number, {String? thread}) => TaskNotice(
  id: 'turn-$number',
  threadId: thread ?? 'thread-$number',
  failed: false,
);

void main() {
  test('suppress only success for the visible foreground conversation', () {
    final c = TaskNotificationController(platform: FixtureNotifications());
    addTearDown(c.dispose);
    final owner = Object();
    c.setVisibleThread(owner, 'same');
    TaskNotice result(String id, String thread, {bool failed = false, String? question}) =>
        TaskNotice(id:id, threadId:thread, failed:failed, questionId:question);
    c.receive(result('1','same'));
    expect(c.notices,isEmpty);
    c.receive(result('2','other'));
    c.receive(result('3','same',failed:true));
    c.receive(result('4','same',question:'question'));
    expect(c.notices.map((n)=>n.id),containsAll(['2','3','4']));
    c.foreground(false);
    c.receive(result('5','same'));
    expect(c.notices.first.id,'5');
    c.setVisibleThread(owner,null);
    c.foreground(true);
    c.receive(result('6','same'));
    expect(c.notices.first.id,'6');
  });

  testWidgets(
    'notification_dialog_refreshes_reconnected_service_and_offers_retry',
    (tester) async {
      final platform = FixtureNotifications()
        ..value = const TaskNotificationSettings(
          platform: 'android',
          permission: 'granted',
          enabled: true,
          connection: 'reconnecting',
          error: 'Время ожидания уведомлений истекло',
        );
      final c = TaskNotificationController(platform: platform);
      addTearDown(c.dispose);
      await c.configure(
        Uri.parse('http://192.168.1.20:47821'),
        'fixture',
        true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTaskNotificationSettings(context, c),
                child: const Text('Настроить'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Настроить'));
      await tester.pumpAndSettle();
      expect(find.text('Восстановление связи с уведомлениями…'), findsOneWidget);
      expect(find.text('Время ожидания уведомлений истекло'), findsOneWidget);
      await tester.tap(find.text('Переподключиться'));
      await tester.pumpAndSettle();
      expect(platform.enables, 1);
      expect(find.text('Служба уведомлений подключена'), findsOneWidget);
      platform.value = const TaskNotificationSettings(
        platform: 'android',
        permission: 'granted',
        enabled: true,
        connection: 'reconnecting',
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Восстановление связи с уведомлениями…'), findsOneWidget);
      platform.value = const TaskNotificationSettings(
        platform: 'android',
        permission: 'granted',
        enabled: true,
        connection: 'connected',
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Служба уведомлений подключена'), findsOneWidget);
      expect(find.text('Время ожидания уведомлений истекло'), findsNothing);
      await tester.tap(find.text('Готово'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'question_notice_shows_preview_opens_thread_and_clears_only_answered_question',
    (tester) async {
      final c = TaskNotificationController(platform: FixtureNotifications());
      addTearDown(c.dispose);
      TaskNotice question(String id, {bool resolved = false}) =>
          TaskNotice.fromJson({
            'id': '$id:${resolved ? 'resolved' : 'question'}',
            'threadId': 'question-thread',
            'questionId': id,
            'status': resolved ? 'resolved' : 'question',
            if (!resolved) 'preview': id == 'one' ? 'Какую платформу проверить первой?' : 'Есть другие требования?',
          });
      c.receive(question('one'));
      c.receive(question('two'));
      c.receive(question('one')); // reconnect replay
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: TaskNotificationToasts(controller: c),
            ),
          ),
        ),
      );
      expect(find.text('Какую платформу проверить первой?'), findsOneWidget);
      expect(find.text('Есть другие требования?'), findsOneWidget);
      expect(find.text('Шаг завершён'), findsNothing);
      c.receive(question('two', resolved: true));
      await tester.pump();
      expect(find.text('Есть другие требования?'), findsNothing);
      expect(find.text('Какую платформу проверить первой?'), findsOneWidget);
      await tester.tap(find.text('Какую платформу проверить первой?'));
      expect(c.openedThread.value, 'question-thread');
      expect(c.notices, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'system_notification_click_schedules_idle_ui_and_opens_matching_thread',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final platform = FixtureNotifications();
      final notifications = TaskNotificationController(platform: platform);
      final paths = <String>[];
      final controller =
          app.AppController(
              notifications: notifications,
              api: ApiClient(
                client: MockClient((request) async {
                  paths.add(request.url.path);
                  return http.Response(
                    jsonEncode(
                      request.url.path == '/api/threads/notice-target'
                          ? {
                              'thread': {
                                'id': 'notice-target',
                                'preview': 'Notification target',
                              },
                              'canControl': true,
                            }
                          : {'data': []},
                    ),
                    200,
                  );
                }),
              ),
            )
            ..initialized = true
            ..authenticated = true
            ..connection = app.ConnectionState.connected;
      addTearDown(controller.dispose);
      await notifications.configure(
        Uri.parse('https://example.invalid'),
        'fixture',
        true,
      );
      await tester.pumpWidget(
        MaterialApp(home: HomeScreen(controller: controller)),
      );
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      final context = tester.element(find.byType(HomeScreen));
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('Диалог поверх чата')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Диалог поверх чата'), findsOneWidget);
      platform.onOpenThread?.call('notice-target');
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      expect(paths, contains('/api/threads/notice-target'));
      expect(controller.conversation.threadId, 'notice-target');
      expect(notifications.openedThread.value, isNull);
      expect(find.text('Notification target'), findsOneWidget);
      expect(find.text('Диалог поверх чата'), findsNothing);
    },
  );

  testWidgets('notification_bubbles_deduplicate_replace_and_bound_backlog', (
    tester,
  ) async {
    final c = TaskNotificationController(platform: FixtureNotifications());
    addTearDown(c.dispose);
    c.foreground(false);
    c.receive(notice(1));
    c.receive(notice(1));
    c.receive(notice(2, thread: 'thread-1'));
    expect(c.notices.map((n) => n.id), ['turn-2']);
    for (var i = 3; i < 8; i++) {
      c.receive(notice(i));
    }
    expect(c.notices.map((n) => n.id), ['turn-7', 'turn-6', 'turn-5']);
    await tester.pump(const Duration(minutes: 2));
    expect(c.notices, hasLength(3));
    c.foreground(true);
    await tester.pump(const Duration(seconds: 9));
    expect(c.notices, hasLength(3));
    await tester.pump(const Duration(seconds: 1));
    expect(c.notices, isEmpty);
  });

  testWidgets(
    'notification_bubble_opens_exact_thread_and_dismisses_without_opening',
    (tester) async {
      final c = TaskNotificationController(platform: FixtureNotifications());
      addTearDown(c.dispose);
      c.receive(notice(1));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: SizedBox(
                width: 320,
                child: TaskNotificationToasts(controller: c),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Шаг завершён'));
      expect(c.openedThread.value, 'thread-1');
      expect(c.notices, isEmpty);
      c.openedThread.value = null;
      c.receive(notice(2));
      await tester.pump();
      await tester.tap(find.byTooltip('Отключить уведомления о задачах'));
      expect(c.openedThread.value, isNull);
      expect(c.notices, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'notification_settings_request_permissions_only_after_user_action',
    (tester) async {
      final platform = FixtureNotifications();
      final c = TaskNotificationController(platform: platform);
      addTearDown(c.dispose);
      await c.configure(Uri.parse('https://example.invalid'), 'fixture', true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTaskNotificationSettings(context, c),
                child: const Text('Настроить'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Настроить'));
      await tester.pumpAndSettle();
      expect(platform.enables, 0);
      expect(find.text('Фоновые уведомления выключены'), findsOneWidget);
      await tester.tap(find.text('Включить системные уведомления'));
      await tester.pumpAndSettle();
      expect(platform.enables, 1);
      expect(find.text('Служба уведомлений подключена'), findsOneWidget);
      await tester.tap(find.text('Разрешить работу при блокировке'));
      await tester.pump();
      expect(platform.batteryRequests, 1);
      await tester.tap(find.text('Отключить фоновые уведомления'));
      await tester.pump();
      expect(c.settings.enabled, isFalse);
    },
  );

  testWidgets(
    'notification_old_server_explains_upgrade_without_enable_action',
    (tester) async {
      final platform = FixtureNotifications();
      final c = TaskNotificationController(platform: platform);
      addTearDown(c.dispose);
      await c.configure(Uri.parse('https://example.invalid'), 'fixture', false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showTaskNotificationSettings(context, c),
                child: const Text('Настроить'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Настроить'));
      await tester.pumpAndSettle();
      expect(find.text('Обновите шлюз на компьютере для уведомлений о задачах.'), findsOneWidget);
      expect(find.text('Включить системные уведомления'), findsNothing);
      expect(platform.enables, 0);
    },
  );

  testWidgets(
    'notification_logout_clears_pending_clicks_and_ignores_late_permission_result',
    (tester) async {
      final platform = FixtureNotifications()..pending = Completer();
      final c = TaskNotificationController(platform: platform);
      addTearDown(c.dispose);
      await c.configure(Uri.parse('https://example.invalid'), 'fixture', true);
      final enabling = c.enable();
      c.receive(notice(1));
      platform.onOpenThread?.call('thread-1');
      await c.clear();
      platform.pending!.complete(
        const TaskNotificationSettings(
          platform: 'android',
          permission: 'granted',
          enabled: true,
        ),
      );
      await enabling;
      platform.onOpenThread?.call('late-thread');
      expect(c.notices, isEmpty);
      expect(c.openedThread.value, isNull);
      expect(c.settings.enabled, isFalse);
      expect(platform.clears, 1);
      await tester.pump(const Duration(seconds: 12));
      expect(tester.takeException(), isNull);
    },
  );
}
