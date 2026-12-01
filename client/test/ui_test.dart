import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/composer_commands.dart';
import 'package:codex_link/ui/home_screen.dart';
import 'package:codex_link/ui/file_preview.dart';
import 'package:codex_link/ui/usage_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  app.AppController controller() =>
      app.AppController(
          api: ApiClient(
            client: MockClient((_) async => http.Response('{}', 200)),
          ),
        )
        ..initialized = true
        ..authenticated = true
        ..connection = app.ConnectionState.connected
        ..projects = [
          {'id': 'p', 'name': 'Мой проект'},
        ];
  testWidgets('adjacent searches and commands expand independently of messages and turns', (t) async {
    t.view.physicalSize = const Size(800, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final c = controller();
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'actions-test';
    chat.items.addAll([
      ConversationItem('a', 'turn1', {'type':'webSearch','query':'Первая проверка'}),
      ConversationItem('empty', 'turn1', {'type':'reasoning','summary':[]}),
      ConversationItem('b', 'turn1', {'type':'commandExecution','command':'git status','aggregatedOutput':'Проверенный вывод'}),
      ConversationItem('mcp', 'turn1', {'type':'mcpToolCall','tool':'fixture-search','arguments':{'scope':'local'},'result':{'content':[{'type':'text','text':'Готово'}]}}),
      ConversationItem('dynamic', 'turn1', {'type':'dynamicToolCall','tool':'fixture-dynamic','contentItems':[{'type':'inputText','text':'Результат инструмента'}]}),
      ConversationItem('reply', 'turn1', {'type':'agentMessage','text':'Промежуточный ответ'}),
      ConversationItem('c', 'turn1', {'type':'commandExecution','command':'first-alone'}),
      ConversationItem('d', 'turn2', {'type':'commandExecution','command':'second-alone'}),
    ]);
    await t.pumpWidget(MaterialApp(home:Scaffold(body:ConversationScreen(appController:c, onCreate:() async {}))));
    await t.pumpAndSettle();
    expect(find.text('Действия · 4'), findsOneWidget);
    expect(find.text('git status'), findsNothing);
    expect(find.text('first-alone'), findsOneWidget);
    expect(find.text('second-alone'), findsOneWidget);
    await t.tap(find.text('Действия · 4'));
    await t.pumpAndSettle();
    expect(find.text('Первая проверка'), findsOneWidget);
    expect(find.text('fixture-search'), findsOneWidget);
    expect(find.text('fixture-dynamic'), findsOneWidget);
    await t.tap(find.text('git status'));
    await t.pumpAndSettle();
    expect(find.text('Проверенный вывод'), findsOneWidget);
    await t.tap(find.text('Действия · 4'));
    await t.pumpAndSettle();
    expect(find.text('Проверенный вывод'), findsNothing);
    expect(t.takeException(), isNull);
  });
  testWidgets('external image waits for a tap on desktop', (t) async {
    final c = controller();
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: ConversationImage(
        controller: c.conversation,
        source: Uri.parse('https://example.invalid/map.png'),
        name: 'Карта',
        onError: (error) => fail('$error'),
      )),
    ));
    expect(find.text('Карта'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  testWidgets('Android history fetches media only after opening it', (t) async {
    final requests = <Uri>[];
    final c = app.AppController(
      api: ApiClient(
        client: MockClient((request) async {
          requests.add(request.url);
          return http.Response(
            'preview',
            200,
            headers: {'content-type': 'text/plain'},
          );
        }),
      ),
    );
    addTearDown(c.dispose);
    final conversation = c.conversation..threadId = 'media-thread';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MediaPreview(
                controller: conversation,
                media: const {'id': 'render', 'name': 'map.png'},
                onError: (e) => fail('$e'),
              ),
              ConversationImage(
                controller: conversation,
                source: Uri.parse('https://example.com/image.jpg'),
                name: 'image.jpg',
                onError: (e) => fail('$e'),
              ),
              AttachmentPreview(
                controller: conversation,
                id: 'upload',
                name: 'upload.png',
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsNothing);
    expect(requests, isEmpty);
    await t.tap(find.byType(MediaPreview));
    await t.pumpAndSettle();
    expect(requests.map((uri) => uri.path), ['/api/media/render']);
    expect(find.text('preview'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  testWidgets(
    'missing five hour quota is hidden with weekly quota and unknown today',
    (t) async {
      final c = controller();
      addTearDown(c.dispose);
      c.accountUsage = {
        'today': '2026-10-23',
        'tokens': {
          'summary': {'lifetimeTokens': 1234},
          'dailyUsageBuckets': [],
        },
        'rateLimits': {
          'rateLimits': {
            'secondary': {'windowDurationMins': 10080, 'usedPercent': 20},
          },
        },
      };
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LimitsPanel(controller: c)),
        ),
      );
      expect(find.text('5 часов'), findsNothing);
      expect(find.text('Недельный лимит'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(find.text('1234'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  for (final size in [const Size(390, 844), const Size(1280, 800)]) {
    testWidgets(
      'conversation fits ${size.width.toInt()}px with larger text and keyboard',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final c = controller();
        addTearDown(c.dispose);
        c.conversation.threadId = 'thread';
        c.conversation.activeTurnId = 'running';
        c.conversation.goal = {
          'objective': 'Выполнить определённую задачу',
          'status': 'active',
          'tokensUsed': 1000,
          'tokenBudget': 5000,
        };
        await t.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(1.2),
                viewInsets: const EdgeInsets.only(bottom: 280),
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
        await t.pump();
        expect(t.takeException(), isNull);
        expect(find.byKey(const ValueKey('weekly-limit-ring')), findsOneWidget);
        expect(find.text('Контекст: нет данных'), findsOneWidget);
        expect(find.textContaining('Токены:'), findsNothing);
        expect(find.byKey(ValueKey(size.width > 700 ? 'single-row-tools' : 'two-row-tools')), findsOneWidget);
        final settingsY = t.getCenter(find.byKey(const ValueKey('fast-mode-toggle'))).dy;
        final actionsY = t.getCenter(find.byTooltip('Прикрепить файл')).dy;
        if (size.width > 700) {
          expect((actionsY - settingsY).abs(), lessThan(2));
        } else {
          expect(actionsY, greaterThan(settingsY));
        }
        expect(find.byType(TextField), findsOneWidget);
        await t.enterText(find.byType(TextField), 'Проверь код');
        await t.pump();
        expect(c.conversation.draft, 'Проверь код');
        await t.tap(find.byTooltip('Режим цели'));await t.pump(const Duration(milliseconds:200));
        expect(t.takeException(),isNull);expect(c.conversation.goalMode,isTrue);
        c.conversation.sending = true;
        c.conversation.notifyListeners();
        await t.pump();
        expect(t.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
        await t.pump(const Duration(milliseconds: 600));
        await t.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('desktop sidebar and chat share one screen', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final c = controller();
    c.threads = [
      {
        'id': 'existing',
        'cwd': '/other/project',
        'preview': 'Существующий чат',
        'source': 'cli',
      },
    ];
    c.conversation.threadId = 'existing';
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: HomeScreen(controller: c)));
    await t.pump();
    expect(find.text('CodexLink'), findsOneWidget);
    expect(find.byType(ConversationScreen), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'composer goal toggle submits draft only on send and supports pause',
    (t) async {
      final bodies = <JsonMap>[];
      final api = ApiClient(
        client: MockClient((r) async {
          expect(r.method, 'PUT');
          expect(r.url.path, '/api/threads/t/goal');
          final body = asMap(jsonDecode(r.body));
          bodies.add(body);
          return http.Response(
            jsonEncode({
              'goal': {
                'objective': body['objective'] ?? 'Проверка цели',
                'status': body['status'] ?? 'active',
                'tokenBudget': body['tokenBudget'],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final c = app.AppController(api: api)
        ..initialized = true
        ..authenticated = true
        ..connection = app.ConnectionState.connected;
      c.conversation.threadId = 't';
      addTearDown(c.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationScreen(appController: c, onCreate: () async {}),
          ),
        ),
      );
      await t.enterText(find.byType(TextField), 'Проверка цели');
      await t.tap(find.byTooltip('Режим цели'));
      await t.pumpAndSettle();
      expect(bodies, isEmpty);
      expect(find.byType(GoalDialog), findsNothing);
      expect(c.conversation.draft, 'Проверка цели');
      expect(find.byTooltip('Отменить режим цели'), findsOneWidget);
      await t.tap(find.byTooltip('Отменить режим цели'));
      await t.pumpAndSettle();
      expect(c.conversation.goalMode, isFalse);
      expect(c.conversation.draft, 'Проверка цели');
      expect(bodies, isEmpty);
      await t.tap(find.byTooltip('Режим цели'));
      await t.pumpAndSettle();
      await t.tap(find.text('Отправить'));
      await t.pumpAndSettle();
      expect(bodies.first['status'], 'active');
      expect(bodies.first['objective'], 'Проверка цели');
      expect(bodies.first['budgetSpecified'], false);
      expect(c.conversation.draft, isEmpty);
      expect(c.conversation.goalMode, isFalse);
      expect(c.error.value, isNull);
      expect(c.conversation.goal?['status'], 'active');
      await t.tap(find.byTooltip('Приостановить цель'));
      await t.pumpAndSettle();
      expect(bodies.last['status'], 'paused');
      expect(find.byTooltip('Продолжить работу над целью'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets('slash commands open features without submitting prompt text', (
    t,
  ) async {
    final paths = <String>[];
    final api = ApiClient(
      client: MockClient((r) async {
        paths.add('${r.method} ${r.url.path}');
        return http.Response('{"data":[]}', 200);
      }),
    );
    final c = app.AppController(api: api)
      ..initialized = true
      ..authenticated = true
      ..connection = app.ConnectionState.connected;
    c.conversation.threadId = 't';
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Composer(appController: c)),
      ),
    );
    await t.enterText(find.byType(TextField), '/skills');
    await t.pump();
    await t.tap(find.widgetWithText(ListTile, '/skills'));
    await t.pumpAndSettle();
    expect(find.text('Выбрать навык'), findsOneWidget);
    expect(paths, ['GET /api/threads/t/skills']);
    expect(c.conversation.draft, isEmpty);
    await t.tap(find.text('Отмена'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '/mcp');
    await t.pump();
    await t.tap(find.widgetWithText(ListTile, '/mcp'));
    await t.pumpAndSettle();
    expect(find.text('Подключённые инструменты и ресурсы'), findsOneWidget);
    expect(paths.last, 'GET /api/threads/t/mcp');
    expect(paths.any((p) => p.startsWith('POST')), isFalse);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('intermediate commentary renders as a separate visible message', (
    t,
  ) async {
    final c = controller();
    addTearDown(c.dispose);
    final item = ConversationItem('p', 'turn', {
      'id': 'p',
      'type': 'agentMessage',
      'phase': 'commentary',
      'text': 'Проверяю промежуточный ответ.',
    });
    addTearDown(item.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageTile(
            item: item,
            controller: c.conversation,
            onError: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Помощник · Ход работы'), findsNothing);
    expect(find.text('Помощник'), findsNothing);
    expect(find.text('Проверяю промежуточный ответ.'), findsOneWidget);
  });
  testWidgets('command palette stays usable on phone with goal and keyboard', (
    t,
  ) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    t.view.viewInsets = const FakeViewPadding(bottom: 280);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    final c = controller();
    addTearDown(c.dispose);
    c.conversation.threadId = 't';
    c.conversation.goal = {'objective': 'A goal', 'status': 'paused'};
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationScreen(appController: c, onCreate: () async {}),
        ),
      ),
    );
    await t.enterText(find.byType(TextField), '/');
    await t.pump();
    expect(t.takeException(), isNull);
    await t.drag(
      find.descendant(
        of: find.byType(CommandPalette),
        matching: find.byType(ListView),
      ),
      const Offset(0, -220),
    );
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, '/goal'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
