import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/home_screen.dart';
import 'package:codex_link/ui/project_group_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  http.Response response(Object value) => http.Response(
    jsonEncode(value),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  app.AppController ready(ApiClient api) => app.AppController(api: api)
    ..initialized = true
    ..authenticated = true
    ..connection = app.ConnectionState.connected;

  testWidgets('mobile_sidebar_prioritizes_threads', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final c = ready(ApiClient(client: MockClient((_) async => response({}))));
    addTearDown(c.dispose);
    c.threads = List.generate(
      30,
      (i) => {
        'id': 'thread-$i',
        'preview': 'Чат $i',
        'cwd': '/workspace/project',
        'projectId': 'p',
        'updatedAt': 1792756800,
      },
    );
    c.projects = [
      {'id': 'p', 'name': 'Тестовый проект'},
    ];
    for (final size in [const Size(390, 690), const Size(320, 568)]) {
      t.view.physicalSize = size;
      await t.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(1.2),
            ),
            child: ListenableBuilder(listenable: c, builder: (_, _) => HomeScreen(controller: c)),
          ),
        ),
      );
      await t.pumpAndSettle();
      final list = find.byKey(const ValueKey('thread-list'));
      expect(t.getSize(list).height / size.height, greaterThan(.70));
      expect(find.text('Чат 4').hitTestable(), findsOneWidget);
      expect(find.text('Токены за сегодня'), findsNothing);
      expect(find.byTooltip('Создать чат').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    final firstRow = find.byKey(const ValueKey('thread-row-thread-0'));
    final fullHeight = t.getSize(firstRow).height;
    await t.tap(find.text('Тестовый проект'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(t.getSize(firstRow).height, greaterThan(0));
    expect(t.getSize(firstRow).height, lessThan(fullHeight));
    await t.pumpAndSettle();
    expect(find.text('Чат 0'), findsNothing);
    await t.tap(find.text('Тестовый проект'));
    await t.pumpAndSettle();
    expect(find.text('Чат 0'), findsOneWidget);
    await t.tap(find.byTooltip('Действия с чатами'));
    await t.pumpAndSettle();
    expect(find.text('Новая цель').hitTestable(), findsOneWidget);
    expect(find.text('Открыть архив').hitTestable(), findsOneWidget);
    expect(find.text('Обновить список').hitTestable(), findsOneWidget);
    await t.tapAt(const Offset(5, 450));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('weekly-limit-ring')));
    await t.pumpAndSettle();
    expect(find.text('Лимиты использования'), findsOneWidget);
    expect(find.text('Токены за сегодня'), findsNothing);
    expect(t.takeException(), isNull);
    expect(find.byType(TextField), findsNothing);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('space separates project rails and only a confirmed locked chat has the badge', (t) async {
    final c = ready(ApiClient(client:MockClient((_) async => response({}))));
    addTearDown(c.dispose);
    c.projects = [
      {'id':'a','name':'Первый','roots':[{'path':'/a'}]},
      {'id':'b','name':'Второй','roots':[{'path':'/b'}]},
    ];
    c.threads = [
      {'id':'one','projectId':'a','name':'Чат один','externalWriter':true},
      {'id':'two','projectId':'b','name':'Чат два','status':{'type':'active'}},
    ];
    await t.pumpWidget(MaterialApp(home:HomeScreen(controller:c)));
    expect(find.byTooltip('Чатом управляет другой клиент'), findsOneWidget);
    final rails=find.byType(ProjectRail);
    expect(rails, findsNWidgets(4));
    expect(t.getTopLeft(rails.at(2)).dy-t.getBottomLeft(rails.at(1)).dy,closeTo(12,1));
    expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsNothing);
    expect(find.text('Редактор'),findsNothing);
  });
  testWidgets('project appearance edits update the header and the chat rail', (t) async {
    final changes = <http.Request>[];
    final project = <String, dynamic>{'id': 'native', 'name': 'Haven', 'roots': [{'path':'/haven'}]};
    final c = ready(ApiClient(client: MockClient((r) async {
      if (r.method == 'POST') {
        changes.add(r);
        project['appearance'] = {'color':'#123456'};
        return http.Response('', 204);
      }
      return response([project]);
    })));
    addTearDown(c.dispose);
    c.projects = [project];
    c.threads = [{'id':'chat','projectId':'native','preview':'Первый чат'}];
    await t.pumpWidget(MaterialApp(home: ListenableBuilder(
      listenable:c, builder:(_, _) => HomeScreen(controller:c))));
    expect(find.byType(TextField), findsNothing);
    final ring = find.byKey(const ValueKey('weekly-limit-ring'));
    expect(t.getCenter(ring).dx, greaterThan(t.getCenter(find.byTooltip('Действия с чатами')).dx));
    await t.longPress(find.text('Haven'));
    await t.pumpAndSettle();
    expect(find.text('Оформление проекта'), findsOneWidget);
    await t.enterText(find.byType(TextField), '#123456');
    await t.pump();
    await t.tap(find.text('Сохранить'));
    await t.pumpAndSettle();
    expect(changes.single.url.path,'/api/projects/native/appearance');
    expect(changes.single.body,contains('#123456'));
    final rails = t.widgetList<ProjectRail>(find.byType(ProjectRail)).toList();
    expect(rails,hasLength(2));
    expect(rails.every((rail)=>rail.color==const Color(0xff123456)),isTrue);
  });

  testWidgets('system_back_returns_to_list_and_preserves_draft', (t) async {
    t.view.physicalSize = const Size(390, 690);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final calls = <http.Request>[];
    final c = ready(
      ApiClient(
        client: MockClient((r) async {
          calls.add(r);
          if (r.url.path.endsWith('/items')) return response({'data': []});
          if (r.url.path.endsWith('/goal')) return response({'goal': null});
          return response({
            'thread': {'id': 't', 'preview': 'Проверка возврата'},
          });
        }),
      ),
    );
    addTearDown(c.dispose);
    c.threads = [
      {'id': 't', 'preview': 'Проверка возврата'},
    ];
    await t.pumpWidget(MaterialApp(home: HomeScreen(controller: c)));
    await t.tap(find.text('Проверка возврата'));
    await t.pumpAndSettle();
    expect(find.byType(Composer), findsOneWidget);
    await t.enterText(
      find.descendant(
        of: find.byType(Composer),
        matching: find.byType(TextField),
      ),
      'Неотправленный черновик',
    );
    await t.pump();
    // The same navigation signal used by Android's system back dispatcher.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(Composer), findsNothing);
    expect(find.byKey(const ValueKey('thread-list')), findsOneWidget);
    expect(c.conversation.threadId, 't');
    expect(c.conversation.draft, 'Неотправленный черновик');
    expect(calls.every((r) => r.method == 'GET'), isTrue);
    expect(
      t.widget<PopScope>(find.byWidgetPredicate((w) => w is PopScope)).canPop,
      isTrue,
    );
    await t.tap(find.text('Проверка возврата'));
    await t.pumpAndSettle();
    expect(
      t
          .widget<TextField>(
            find.descendant(
              of: find.byType(Composer),
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text,
      'Неотправленный черновик',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'completed goal is hidden and active goal has compact icon controls',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final calls = <http.Request>[];
      final text = 'Полный текст цели ${'Подробности доступны в описании.' * 30}';
      final c = ready(
        ApiClient(
          client: MockClient((r) async {
            calls.add(r);
            return response(
              r.method == 'DELETE'
                  ? {}
                  : {
                      'goal': {
                        'objective': text,
                        'status': asMap(jsonDecode(r.body))['status'],
                      },
                    },
            );
          }),
        ),
      );
      addTearDown(c.dispose);
      c.conversation.threadId = 't';
      c.conversation.goal = {'objective': text, 'status': 'complete'};
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationScreen(appController: c, onCreate: () async {}),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('active-goal-bar')), findsNothing);
      expect(find.text(text), findsNothing);
      expect(find.byTooltip('Открыть цель'), findsNothing);
      expect(find.byTooltip('Задать цель'), findsNothing);
      c.conversation.goal = {'objective': text, 'status': 'active'};
      c.conversation.notifyListeners();
      await t.pumpAndSettle();
      final bar = find.byKey(const ValueKey('active-goal-bar'));
      expect(t.getSize(bar).height, lessThan(76));
      expect(
        t.getBottomLeft(bar).dy,
        lessThan(t.getTopLeft(find.byType(Composer)).dy + 1),
      );
      expect(find.text('Приостановить цель'), findsNothing);
      expect(find.byTooltip('Приостановить цель'), findsOneWidget);
      await t.tap(find.text(text));
      await t.pumpAndSettle();
      expect(find.widgetWithText(SelectableText, text), findsOneWidget);
      await t.tap(find.text('Закрыть'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Приостановить цель'));
      await t.pumpAndSettle();
      expect(c.conversation.goal?['status'], 'paused');
      expect(find.byTooltip('Продолжить работу над целью'), findsOneWidget);
      await t.tap(find.byTooltip('Продолжить работу над целью'));
      await t.pumpAndSettle();
      expect(c.conversation.goal?['status'], 'active');
      await t.tap(find.byTooltip('Изменить цель'));
      await t.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Цель'), findsOneWidget);
      await t.tap(find.text('Отмена'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Удалить цель'));
      await t.pumpAndSettle();
      expect(calls.last.method, 'DELETE');
      expect(find.byKey(const ValueKey('active-goal-bar')), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('thread list scroll automatically loads the next page once', (
    t,
  ) async {
    var calls = 0;
    final c = ready(
      ApiClient(
        client: MockClient((r) async {
          calls++;
          expect(r.url.queryParameters['cursor'], 'next');
          return response({
            'data': List.generate(
              20,
              (i) => {'id': 'next-$i', 'preview': 'Следующая страница $i'},
            ),
            'nextCursor': null,
          });
        }),
      ),
    );
    addTearDown(c.dispose);
    c.threads = List.generate(
      30,
      (i) => {'id': 'first-$i', 'preview': 'Первая страница $i'},
    );
    c.threadCursor = 'next';
    await t.pumpWidget(MaterialApp(home: HomeScreen(controller: c)));
    await t.pumpAndSettle();
    expect(calls, 0);
    expect(find.text('Ещё чаты'), findsNothing);
    await t.drag(
      find.byKey(const ValueKey('thread-list')),
      const Offset(0, -3500),
    );
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(c.threads.length, 50);
    expect(t.takeException(), isNull);
  });

  testWidgets('a newly opened history starts at its tail and stays put while reading', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(430, 830);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final c = ready(ApiClient(client:MockClient((_) async => response({}))));
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'first';
    await t.pumpWidget(MaterialApp(home:Scaffold(body: ConversationScreen(appController:c, onCreate:() async {}))));
    ConversationItem message(String id, int lines) => ConversationItem(id, 'turn-$id',
        {'type':'agentMessage','text':List.filled(lines, 'Строка $id').join('\n')});
    chat.items.addAll(List.generate(80,(i)=>message('old-$i', i % 7 + 1)));
    chat.notifyListeners();
    await t.pump();
    final list = find.byKey(const ValueKey('conversation-history'));
    ScrollPosition position() => t.widget<CustomScrollView>(list).controller!.position;
    expect(position().extentBefore, 0);
    final tail = find.byKey(const ValueKey('old-79'));
    expect(t.getBottomLeft(tail).dy,closeTo(t.getTopLeft(find.byKey(const ValueKey('composer-region'))).dy,1));
    expect(find.text('К последнему сообщению'), findsNothing);

    final drag = await t.startGesture(t.getCenter(list));
    await drag.moveBy(const Offset(0, 40));
    await t.pump();
    await drag.moveBy(const Offset(0, 24));
    await t.pump();
    expect(find.text('К последнему сообщению'), findsOneWidget);
    await drag.up();
    await t.pumpAndSettle();
    final reader = find.byKey(const ValueKey('old-78'));
    final readerY = t.getTopLeft(reader).dy;
    chat.items.last.replace({'type':'agentMessage','text':List.filled(12, 'Дополнение').join('\n')},isStreaming:false);
    await t.pumpAndSettle();
    expect(t.getTopLeft(reader).dy, closeTo(readerY, 1));
    final before = t.getTopLeft(tail).dy;
    chat.items.add(message('new', 8));
    chat.notifyListeners();
    await t.pumpAndSettle();
    expect(t.getTopLeft(tail).dy, closeTo(before, 1));
    final viewport=t.state<ScrollableState>(find.descendant(of:list,matching:find.byType(Scrollable)).first);
    await t.tap(find.text('К последнему сообщению'));
    await t.pump();
    expect(position().extentBefore, 0);
    expect(t.getBottomLeft(find.byKey(const ValueKey('new'))).dy, closeTo(t.getTopLeft(find.byKey(const ValueKey('composer-region'))).dy, 1));
    expect(t.state<ScrollableState>(find.descendant(of:list,matching:find.byType(Scrollable)).first),same(viewport));

    chat.threadId = 'second';
    chat.items..clear()..addAll(List.generate(45, (i)=>message('second-$i', 3)));
    chat.notifyListeners();
    await t.pump();
    expect(position().extentBefore, 0);
    expect(t.getBottomLeft(find.byKey(const ValueKey('second-44'))).dy, closeTo(t.getTopLeft(find.byKey(const ValueKey('composer-region'))).dy, 1));
    expect(t.takeException(), isNull);
  });
  testWidgets('short filtered history fills itself with keyboard closed and retains the older cursor on refresh', (t) async {
    final requests = <String?>[];
    JsonMap entry(String id, String type) => {'turnId': id, 'item': {'id': id, 'type': type, 'text': id}};
    final c = ready(ApiClient(client: MockClient((r) async {
      if (!r.url.path.endsWith('/items')) return response({});
      final cursor = r.url.queryParameters['cursor'];
      requests.add(cursor);
      return response({
        'data': cursor == null
            ? [entry('newest', 'agentMessage'), for (var i = 0; i < 49; i++) entry('hidden-$i', 'reasoning')]
            : [for (var i = 0; i < 20; i++) entry('previous-$i', 'agentMessage')],
        'nextCursor': cursor == null ? 'earlier' : null,
      });
    })));
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'short';
    await chat.reload();
    await t.pumpWidget(MaterialApp(home:Scaffold(body: ConversationScreen(appController:c, onCreate:() async {}))));
    await t.pumpAndSettle();
    expect(requests, [null, 'earlier']);
    expect(chat.items.any((e) => e.id == 'previous-19'), isTrue);
    expect(t.testTextInput.isVisible, isFalse);
    await chat.reload();
    await t.pumpAndSettle();
    expect(requests, [null, 'earlier', null]);
    expect(chat.itemsCursor, isNull);
  });

  testWidgets('return to an unchanged tail is immediate and manual return hides the button', (t) async {
    final interrupts = <String>[];
    final c = ready(ApiClient(client:MockClient((r) async {
      if (r.url.path.endsWith('/interrupt')) interrupts.add(r.url.path);
      return response({});
    })));
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'unchanged';
    chat.items.addAll(List.generate(40, (i) => ConversationItem('u$i','turn',{'type':'agentMessage','text':'Сообщение $i'})));
    chat.activeTurnId = 'turn';
    chat.activity = 'Выполняет команду';
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ConversationScreen(appController:c, onCreate:() async {}))));
    await t.pump();
    final list = find.byKey(const ValueKey('conversation-history'));
    final jump = find.text('К последнему сообщению');
    final scroll = t.widget<CustomScrollView>(list).controller!;
    final stop = find.byTooltip('Остановить шаг и приостановить цель');
    expect(find.descendant(of: list, matching: stop), findsOneWidget);
    await t.tap(stop);
    await t.pump();
    expect(interrupts, ['/api/threads/unchanged/turns/turn/interrupt']);
    expect(t.getCenter(stop).dx, greaterThan(t.getRect(find.text('Выполняет команду')).right));
    expect(find.descendant(of: list, matching: find.text('Выполняет команду')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('composer-region')), matching: find.text('Выполняет команду')), findsNothing);
    final latest = find.byKey(const ValueKey('u39'));
    expect(t.getBottomLeft(latest).dy, lessThanOrEqualTo(t.getTopLeft(find.text('Выполняет команду')).dy));
    await t.drag(list, const Offset(0, 360));
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    final fade = find.ancestor(of: jump, matching: find.byType(FadeTransition)).first;
    expect(t.widget<FadeTransition>(fade).opacity.value, inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 160));
    expect(jump, findsOneWidget);
    await t.tap(jump);
    await t.pump();
    expect(scroll.position.extentBefore, closeTo(0, 1));
    expect(jump.hitTestable(), findsNothing);
    await t.pump(const Duration(milliseconds: 200));
    expect(jump, findsNothing);
    await t.drag(list, const Offset(0, 320));
    await t.pump();
    expect(jump, findsOneWidget);
    scroll.jumpTo(scroll.position.minScrollExtent);
    await t.pump();
    expect(jump.hitTestable(), findsNothing);
    await t.pump(const Duration(milliseconds: 200));
    expect(jump, findsNothing);
    expect(scroll.position.extentBefore, closeTo(0, 1));
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'older messages load on upward scroll and preserve reading position',
    (t) async {
      final older = Completer<http.Response>();
      var calls = 0;
      JsonMap item(int n) => {
        'turnId': 'turn-$n',
        'item': {
          'id': 'm$n',
          'type': 'agentMessage',
          'text': 'Сообщение $n\n${'Текст для проверки положения прокрутки.\n' * 10}',
        },
      };
      final c = ready(
        ApiClient(
          client: MockClient((r) async {
            if (r.url.path.endsWith('/items')) {
              if (r.url.queryParameters['cursor'] == 'older') {
                calls++;
                return older.future;
              }
              return response({
                'data': List.generate(10, (i) => item(9 - i)),
                'nextCursor': 'older',
              });
            }
            if (r.url.path.endsWith('/goal')) return response({'goal': null});
            return response({
              'thread': {'id': 't'},
            });
          }),
        ),
      );
      addTearDown(c.dispose);
      c.conversation.threadId = 't';
      await c.conversation.reload();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationScreen(appController: c, onCreate: () async {}),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Загрузить предыдущие сообщения'), findsNothing);
      await t.drag(
        find.byKey(const ValueKey('conversation-history')),
        const Offset(0, 6000),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(calls, 1);
      final anchor = find.byKey(const ValueKey('m0'));
      expect(anchor, findsOneWidget);
      final before = t.getTopLeft(anchor).dy;
      older.complete(
        response({
          'data': List.generate(5, (i) => item(-i - 1)),
          'nextCursor': null,
        }),
      );
      await t.pumpAndSettle();
      expect(c.conversation.items.length, 15);
      expect(t.getTopLeft(anchor).dy, closeTo(before, 1));
      expect(calls, 1);
      expect(t.takeException(), isNull);
    },
  );
}
