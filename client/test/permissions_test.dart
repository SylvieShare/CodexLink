import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/data/conversation_controller.dart';
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/permission_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response json(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'permission_picker_applies_confirmed_mode_and_hides_disallowed_actions',
    (t) async {
      final writes = <String>[];
      final reply = Completer<http.Response>();
      final c =
          ConversationController(
              ApiClient(
                client: MockClient((r) async {
                  if (r.method == 'PUT') {
                    writes.add(r.body);
                    return reply.future;
                  }
                  return json({
                    'current': {'preset': 'default', 'label': 'Стандартные'},
                    'options': [
                      for (final (id, name) in [
                        ('read-only', 'Только чтение'),
                        ('default', 'Стандартные'),
                        ('auto-review', 'Автопроверка'),
                        ('full-access', 'Полный доступ'),
                      ])
                        {
                          'id': id,
                          'label': name,
                          'description': '$name Описание прав',
                          'allowed': id != 'full-access',
                          'reason': 'Ограничение политики',
                        },
                    ],
                  });
                }),
              ),
              onError: (e) => fail('$e'),
              onTurnFinished: () {},
            )
            ..threadId = 't'
            ..permissions = {'preset': 'default', 'label': 'Стандартные'}
            ..draft = 'next task';
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) =>
                  PermissionPicker(controller: c, onError: (e) => fail('$e')),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('permission-picker')));
      await t.pumpAndSettle();
      expect(find.text('Права чата'), findsOneWidget);
      expect(find.text('Только чтение'), findsOneWidget);
      expect(find.text('Полный доступ'), findsOneWidget);
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Полный доступ')).enabled,
        isFalse,
      );
      await t.tap(find.text('Автопроверка'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      expect(writes.map(jsonDecode), [
        {'preset': 'auto-review'},
      ]);
      expect(c.permissionLabel, 'Стандартные');
      expect(c.canSend, isFalse);
      reply.complete(json({'preset': 'auto-review', 'label': 'Автопроверка'}));
      await t.pumpAndSettle();
      expect(c.permissionLabel, 'Автопроверка');
      expect(find.text('Автопроверка'), findsOneWidget);
      expect(c.canSend, isTrue);
    },
  );

  test(
    'permission_events_preserve_custom_modes_and_reject_running_task_changes',
    () async {
      final calls = <String>[];
      final c = ConversationController(
        ApiClient(
          client: MockClient((r) async {
            calls.add(r.method);
            return json({});
          }),
        ),
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      c.handleEvent('thread/settings/updated', {
        'threadId': 'other',
        'permissions': {'label': 'Чат с ошибкой'},
      });
      expect(c.permissionLabel, 'Права неизвестны');
      c.handleEvent('thread/settings/updated', {
        'threadId': 't',
        'permissions': {'label': 'Свои настройки доступа', 'preset': null},
      });
      expect(c.permissionLabel, 'Свои настройки доступа');
      c.activeTurnId = 'active';
      expect(c.canChangePermissions, isFalse);
      await expectLater(
        c.setPermissionPreset('full-access', 't'),
        throwsA(isA<ApiError>()),
      );
      c.activeTurnId = null;
      c.goal = {'status': 'active'};
      expect(c.canChangePermissions, isFalse);
      c.goal = {'status': 'paused'};
      expect(c.canChangePermissions, isTrue);
      await expectLater(
        c.setPermissionPreset('default', 'old-thread'),
        throwsA(isA<ApiError>()),
      );
      expect(calls, isEmpty);
      c.runtimeStopped();
      expect(c.permissionLabel, 'Права неизвестны');
    },
  );

  test('new_permission_events_win_over_older_http_responses', () async {
    final read = Completer<http.Response>();
    final update = Completer<http.Response>();
    final c = ConversationController(
      ApiClient(
        client: MockClient(
          (r) => r.method == 'GET' ? read.future : update.future,
        ),
      ),
      onError: (_) {},
      onTurnFinished: () {},
    )..threadId = 't';
    addTearDown(c.dispose);
    final loading = c.loadPermissionOptions();
    c.handleEvent('thread/settings/updated', {
      'threadId': 't',
      'permissions': {'preset': 'auto-review', 'label': 'Автопроверка'},
    });
    read.complete(
      json({
        'current': {'preset': 'default', 'label': 'Стандартные'},
        'options': [],
      }),
    );
    await loading;
    expect(c.permissionLabel, 'Автопроверка');
    final changing = c.setPermissionPreset('full-access', 't');
    c.handleEvent('thread/settings/updated', {
      'threadId': 't',
      'permissions': {'preset': 'full-access', 'label': 'Полный доступ'},
    });
    c.handleEvent('thread/settings/updated', {
      'threadId': 't',
      'permissions': {'preset': 'read-only', 'label': 'Только чтение'},
    });
    update.complete(json({'preset': 'full-access', 'label': 'Полный доступ'}));
    await changing;
    expect(c.permissionLabel, 'Только чтение');
    expect(c.permissionsBusy, isFalse);
  });

  testWidgets(
    'mobile_composer_keeps_permissions_and_actions_visible_without_overflow',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final c =
          app.AppController(
              api: ApiClient(client: MockClient((_) async => json({}))),
            )
            ..initialized = true
            ..authenticated = true
            ..connection = app.ConnectionState.connected;
      addTearDown(c.dispose);
      c.conversation.threadId = 't';
      c.conversation.thread = {'id': 't', 'preview': 'Проверка прав'};
      c.conversation.permissions = {'preset': 'auto-review', 'label': 'Автопроверка'};
      for (final width in [320.0, 390.0, 1100.0]) {
        t.view.physicalSize = Size(width, 750);
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 750),
                textScaler: TextScaler.linear(1.3),
              ),
              child: Scaffold(
                body: ConversationScreen(
                  appController: c,
                  onCreate: () async {},
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('permission-picker')).hitTestable(),
          findsOneWidget,
        );
        expect(find.byTooltip('Прикрепить файл').hitTestable(), findsOneWidget);
        expect(find.text('Отправить').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'permission_dialog_tracks_external_changes_and_disables_busy_thread',
    (t) async {
      final c =
          ConversationController(
              ApiClient(
                client: MockClient(
                  (_) async => json({
                    'current': {'preset': 'default', 'label': 'Стандартные'},
                    'options': [
                      {
                        'id': 'default',
                        'label': 'Стандартные',
                        'description': 'Проект',
                        'allowed': true,
                      },
                      {
                        'id': 'full-access',
                        'label': 'Полный доступ',
                        'description': 'Компьютер',
                        'allowed': true,
                      },
                    ],
                  }),
                ),
              ),
              onError: (e) => fail('$e'),
              onTurnFinished: () {},
            )
            ..threadId = 't'
            ..permissions = {'preset': 'default', 'label': 'Стандартные'};
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) =>
                  PermissionPicker(controller: c, onError: (e) => fail('$e')),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('permission-picker')));
      await t.pumpAndSettle();
      expect(find.text('Сейчас: Стандартные · Применится со следующего шага'), findsOneWidget);
      c.handleEvent('thread/settings/updated', {
        'threadId': 't',
        'permissions': {'preset': 'full-access', 'label': 'Полный доступ'},
      });
      await t.pump();
      expect(find.text('Сейчас: Полный доступ · Применится со следующего шага'), findsOneWidget);
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Полный доступ')).selected,
        isTrue,
      );
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Стандартные')).selected,
        isFalse,
      );
      c.handleEvent('turn/started', {
        'threadId': 't',
        'turn': {'id': 'active'},
      });
      await t.pump();
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Стандартные')).enabled,
        isFalse,
      );
      expect(
        t.widget<ListTile>(find.widgetWithText(ListTile, 'Полный доступ')).onTap,
        isNull,
      );
      await t.tap(find.text('Отмена'));
      await t.pumpAndSettle();
      expect(c.permissionLabel, 'Полный доступ');
    },
  );
}
