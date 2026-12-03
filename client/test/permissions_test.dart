import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/data/conversation_controller.dart';
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/settings_screen.dart';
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

  testWidgets('settings can select one confirmed access mode without an open chat', (t) async {
    final writes = <http.Request>[];
    final reply = Completer<http.Response>();
    final c = app.AppController(api: ApiClient(client: MockClient((r) async {
      expect(r.url.path, '/api/settings/permissions');
      if (r.method == 'PUT') { writes.add(r); return reply.future; }
      return json({
        'current': {'preset': 'inherit', 'label': 'Как настроено в Codex'},
        'options': [
          {'id':'read-only','label':'Только чтение','description':'Чтение','allowed':true},
          {'id':'full-access','label':'Полный доступ','reason':'Ограничение политики','allowed':false},
        ],
      });
    })))..authenticated = true..connection = app.ConnectionState.connected
      ..status = {'chatPermissions':{'preset':'inherit','label':'Как настроено в Codex'}};
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: SettingsScreen(controller:c)));
    expect(c.conversation.threadId,isNull);
    await t.tap(find.byKey(const ValueKey('permission-picker')));
    await t.pumpAndSettle();
    expect(t.widget<ListTile>(find.widgetWithText(ListTile,'Полный доступ')).enabled,isFalse);
    await t.tap(find.text('Только чтение'));
    await t.pumpAndSettle();
    expect(jsonDecode(writes.single.body),{'preset':'read-only'});
    expect(c.sharedPermissions['preset'],'inherit');
    reply.complete(json({'preset':'read-only','label':'Только чтение'}));
    await t.pumpAndSettle();
    expect(find.text('Только чтение'),findsOneWidget);
  });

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
    'mobile_composer_keeps_actions_visible_and_permissions_in_settings',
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
          find.byKey(const ValueKey('permission-picker')),
          findsNothing,
        );
        expect(find.byTooltip('Прикрепить файл').hitTestable(), findsOneWidget);
        expect(find.byKey(const ValueKey('composer-send')).hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      }
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
