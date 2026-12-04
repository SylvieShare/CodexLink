import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/chat_image_cache.dart';
import 'package:codex_link/data/chat_display_preferences.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/chat_status_indicator.dart';
import 'package:codex_link/ui/composer_commands.dart';
import 'package:codex_link/ui/home_screen.dart';
import 'package:codex_link/ui/file_preview.dart';
import 'package:codex_link/ui/project_group_header.dart';
import 'package:codex_link/ui/usage_panels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class RecordingImageCache extends ChatImageCache {
  RecordingImageCache(super.api);
  final requests = <(Uri, bool, bool)>[];
  final Completer<ChatImageData> pending = Completer();
  @override
  Future<ChatImageData> load(String thread, Uri uri, {required bool local, required bool persist}) {
    requests.add((uri,local,persist));
    return pending.future;
  }
}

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
  testWidgets('the header follows chat activity beside the title, including chats outside the current list page', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final app = controller();
    addTearDown(app.dispose);
    final chat = app.conversation
      ..threadId = 'current'
      ..thread = {'name': 'Палитра'};
    final row = <String, dynamic>{'id': 'current', 'status': {'type': 'idle'}};
    app.threads = [row];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ConversationScreen(appController: app, onCreate: () async {}))));
    final title = find.byKey(const ValueKey('chat-title'));
    final badge = find.byType(ChatStatusIndicator);
    expect(find.byTooltip('Вложения чата'), findsNothing);
    expect(badge, findsNothing);

    row['status'] = {'type': 'active'};
    app.notifyListeners();
    await t.pump();
    expect(find.byKey(const ValueKey('thread-progress-current')), findsOneWidget);
    expect(t.getTopLeft(badge).dx - t.getTopRight(title).dx, closeTo(4, .1));

    row['hasPendingQuestion'] = true;
    row['externalWriter'] = true;
    app.notifyListeners();
    await t.pump();
    expect(find.byTooltip('Ожидает вашего ответа'), findsOneWidget);
    expect(find.byTooltip('Чатом управляет другой клиент'), findsOneWidget);
    expect(find.byKey(const ValueKey('thread-progress-current')), findsNothing);

    app.threads = [];
    chat.handleEvent('turn/started', {'threadId':'current', 'turn':{'id':'live'}});
    await t.pump();
    expect(find.byKey(const ValueKey('thread-progress-current')), findsOneWidget);
    chat.handleEvent('turn/completed', {'threadId':'current', 'turn':{'id':'live', 'status':'completed'}});
    await t.pump();
    expect(badge, findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a visible locked chat retries every two seconds and stops after release', (t) async {
    var probes = 0;
    var history = 0;
    final api = ApiClient(client:MockClient((request) async {
      final path=request.url.path;
      dynamic data = {};
      if(path.endsWith('/control')) { probes++; data={'externalWriter':probes==1, 'updatedAt':12}; }
      else if(path.endsWith('/items')) {history++; data={'data':[]};}
      else if(path.endsWith('/locked')) { data={'canControl':true, 'externalWriter':false,'thread':{'id':'locked','name':'Чат'}}; }
      return http.Response(jsonEncode(data),200,headers:{'content-type':'application/json; charset=utf-8'});
    }));
    final c=app.AppController(api:api)..authenticated=true..connection=app.ConnectionState.connected;
    addTearDown(c.dispose);
    final chat=c.conversation..threadId='locked'..thread={'updatedAt':12}..canControl=false..externalWriter=true;
    await t.pumpWidget(MaterialApp(home:Scaffold(body: ConversationScreen(appController:c, onCreate:() async {}))));
    expect(find.text('Повторить синхронизацию'),findsNothing);
    expect(find.byTooltip('Чатом управляет другой клиент'), findsOneWidget);
    await t.pump(const Duration(milliseconds:1999));expect(probes,0);
    await t.pump(const Duration(milliseconds:1));await t.pump();expect(probes,1);expect(history,0);
    await t.pump(const Duration(seconds:2));await t.pump();await t.pump();expect(probes,2);
    expect(chat.canControl,isTrue);expect(chat.externalWriter,isFalse);expect(history,1);
    await t.pump(const Duration(seconds:4));expect(probes,2);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('streamed Markdown formats a partial answer before the final item', (t) async {
    final c = controller();
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'markdown';
    final message = ConversationItem('live','turn',{'type':'agentMessage','text':'## Заголовок'},streaming:true);
    chat.items.add(message);
    chat.items.add(ConversationItem('hidden','turn',{'type':'reasoning','summary':['Невидимое рассуждение']}));
    await t.pumpWidget(MaterialApp(home:Scaffold(body:ConversationScreen(appController:c, onCreate:() async {}))));
    expect(t.widget<MarkdownBody>(find.byType(MarkdownBody)).data,'## Заголовок');
    expect(find.text('Краткие рассуждения'),findsNothing);
    expect(find.text('Невидимое рассуждение'),findsNothing);
    message.append('text','\n\n- **выделено**\n\n```dart\nint x = 1;');
    message.flush();
    await t.pump();
    await t.pump(const Duration(milliseconds:110));
    expect(t.widget<MarkdownBody>(find.byType(MarkdownBody)).data,contains('**выделено**'));
    expect(find.text('выделено',findRichText:true), findsOneWidget);
    message.append('text','\n```');message.flush();await t.pump();
    message.replace({'type':'agentMessage','text':'**Итог**'},isStreaming:false);
    await t.pump();
    expect(t.widget<MarkdownBody>(find.byType(MarkdownBody)).data,'**Итог**');
    await t.pump(const Duration(milliseconds:250));
    expect(find.text('Итог',findRichText:true),findsOneWidget);
  });

  testWidgets('previews load automatically; external requests can be disabled or opened manually', (t) async {
    final api=ApiClient(); final cache=RecordingImageCache(api);
    final c=app.AppController(api:api,imageCache:cache);
    addTearDown(c.dispose);
    final chat=c.conversation..threadId='media';
    await chat.display.setEnabled(ChatDisplayOption.externalImages,false);
    await t.pumpWidget(MaterialApp(home:Scaffold(body:Column(children:[
      MediaPreview(controller:chat, media:const {'id':'map','name':'Карта'},onError:(_){ }),
      ConversationImage(controller:chat,source:Uri.parse('https://example.invalid/map.png'),name:'Внешняя карта',onError:(_){}),
      AttachmentPreview(controller:chat,id:'upload',name:'Вложение'),
    ]))));
    expect(cache.requests.map((v)=>v.$1.path), ['/api/media/map','/api/attachments/upload']);
    expect(find.byKey(const ValueKey('image-loading')),findsNWidgets(2));
    await t.tap(find.text('Показать: Внешняя карта'));await t.pump();
    expect(cache.requests.last.$2,isFalse);
    await chat.display.setEnabled(ChatDisplayOption.externalImages,true);await t.pump();
    expect(cache.requests.last.$1.host,'example.invalid');
    expect(cache.requests.last.$3,isTrue);
  });

  testWidgets('generic events can be restored or hidden without leaving rows between actions', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(680, 1050);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'chat_display.tools': false});
    final prefs = await SharedPreferences.getInstance();
    final c = controller();
    addTearDown(c.dispose);
    final chat = c.conversation..threadId = 'display';
    chat.display.load(prefs);
    ConversationItem item(String id, String type) => ConversationItem(id, 'turn', {'type': type});
    chat.items.addAll([
      item('first', 'commandExecution'), item('empty', 'unknownHistoryEvent'),
      item('second', 'commandExecution'), item('plan', 'plan'),
    ]);
    await t.pumpWidget(MaterialApp(home:Scaffold(body:ConversationScreen(appController:c, onCreate:() async {}))));
    expect(find.text('Действия · 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('empty')), findsNothing);
    expect(find.text('План работы'), findsOneWidget);
    chat.handleEvent('item/completed', {
      'threadId':'display', 'turnId':'turn', 'item':{'id':'live','type':'newProtocolEvent','text':'Подробности события'},
    });
    await t.pump();
    expect(find.text('Событие чата'), findsNothing);
    await chat.display.setEnabled(ChatDisplayOption.events, true);
    await t.pump();
    expect(find.text('Событие чата'), findsNWidgets(2));
    expect(find.text('Действия · 2'), findsNothing);
    final restored = ChatDisplayPreferences()..load(prefs);
    addTearDown(restored.dispose);
    expect(restored.shows('newProtocolEvent'), isTrue);
    expect(restored.shows('reasoning'), isFalse);
    expect(restored.shows('dynamicToolCall'), isFalse);
    await chat.display.setEnabled(ChatDisplayOption.events, false);
    await t.pump();
    expect(find.byKey(const ValueKey('live')), findsNothing);
    expect(find.text('Действия · 2'), findsOneWidget);
    expect(find.text('План работы'), findsOneWidget);
    expect(chat.items.map((entry) => entry.id), containsAll(['empty','live']));
    restored.load(prefs);
    expect(restored.shows('unknownHistoryEvent'), isFalse);
  });

  testWidgets('file changes and tool images stay outside the action group', (t) async {
    final api=ApiClient();final c=app.AppController(api:api,imageCache:RecordingImageCache(api));
    addTearDown(c.dispose);final chat=c.conversation..threadId='filters';
    chat.items.addAll([
      ConversationItem('cmd','t',{'type':'commandExecution','command':'git status'}),
      ConversationItem('tool','t',{'type':'mcpToolCall','tool':'drawing','result':{'content':[{'type':'image','media':{'id':'picture','name':'Схема'}}]}}),
      ConversationItem('changed','t',{'type':'fileChange','changes':[]}),
    ]);
    await t.pumpWidget(MaterialApp(home:Scaffold(body:ConversationScreen(appController:c,onCreate:()async {}))));
    expect(find.text('Действия · 2'),findsOneWidget);
    expect(find.byType(MediaPreview),findsOneWidget);
    expect(find.byKey(const ValueKey('changed')),findsOneWidget);
    await chat.display.setEnabled(ChatDisplayOption.tools,false);await t.pump();
    expect(find.byType(MediaPreview),findsOneWidget);
    expect(find.text('Действия · 2'),findsNothing);
    expect(find.text('git status'),findsOneWidget);
    await chat.display.setEnabled(ChatDisplayOption.commands,false);
    await chat.display.setEnabled(ChatDisplayOption.files,false);await t.pump();
    expect(find.text('git status'),findsNothing);expect(find.byKey(const ValueKey('changed')),findsNothing);
    expect(find.byType(MediaPreview),findsOneWidget);
  });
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
  testWidgets('phone shows the selected model and effort and sends from the compact arrow', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final sent = <JsonMap>[];
    final c = app.AppController(api: ApiClient(client: MockClient((r) async {
      if (r.method == 'POST') sent.add(asMap(jsonDecode(r.body)));
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    })))..authenticated = true..connection = app.ConnectionState.connected;
    addTearDown(c.dispose);
    c.conversation.threadId = 'demo';
    c.models = [
      {'id': 'first', 'displayName': 'Первая', 'isDefault': true, 'defaultReasoningEffort': 'low'},
      {'id': 'second', 'displayName': 'Вторая', 'defaultReasoningEffort': 'medium',
       'supportedReasoningEfforts': [{'reasoningEffort': 'high'}]},
    ];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Composer(appController: c))));
    final picker = find.byTooltip('Модель и глубина рассуждений');
    expect(find.text('Первая'), findsOneWidget);
    expect(find.text('Низкая'), findsOneWidget);
    await t.tap(picker);
    await t.pumpAndSettle();
    await t.tap(find.text('Вторая'));
    await t.pumpAndSettle();
    expect(find.text('Средняя'), findsOneWidget);
    await t.tap(picker);
    await t.pumpAndSettle();
    await t.tap(find.text('Глубина рассуждений · Высокая'));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text('Высокая')).dy, greaterThan(t.getTopLeft(find.text('Вторая')).dy));
    await t.enterText(find.byType(TextField), 'Проверка');
    await t.pump();
    await t.tap(find.byTooltip('Отправить'));
    await t.pumpAndSettle();
    expect(sent.single['model'], 'second');
    expect(sent.single['effort'], 'high');
    expect(sent.single['text'], 'Проверка');
    expect(t.takeException(), isNull);
  });

  for (final size in [const Size(320, 750), const Size(390, 844), const Size(1280, 800)]) {
    testWidgets(
      'conversation fits ${size.width.toInt()}px with larger text and keyboard',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final c = controller();
        addTearDown(c.dispose);
        c.conversation.model = 'gpt-6-astra';
        c.conversation.effort = 'xhigh';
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
        expect(find.byTooltip('Контекст: нет данных'), findsOneWidget);
        final contextRing = find.byKey(const ValueKey('context-ring'));
        final arc = find.descendant(of: contextRing, matching: find.byType(CircularProgressIndicator));
        expect(arc, findsOneWidget);
        expect(find.text('Контекст'), findsNothing);
        expect(t.getSize(contextRing).height, greaterThanOrEqualTo(48));
        expect(t.getSize(find.byType(ProjectIcon)), Size.zero);
        expect(find.textContaining('Токены:'), findsNothing);
        final toolbar = find.byKey(const ValueKey('single-row-tools'));
        final fast = find.byKey(const ValueKey('fast-mode-toggle'));
        final picker = find.descendant(of: toolbar, matching: find.byType(PopupMenuButton<String>));
        final send = find.byKey(const ValueKey('composer-send'));
        final lineY = t.getCenter(fast).dy;
        for (final item in [picker, find.byTooltip('Прикрепить файл'), find.byTooltip('Выбрать команду'), find.byTooltip('Режим цели'), send]) {
          expect(t.getCenter(item).dy, closeTo(lineY, 1));
          expect(t.getRect(item).left, greaterThanOrEqualTo(0));
          expect(t.getRect(item).right, lessThanOrEqualTo(size.width));
        }
        final model = find.descendant(of: picker, matching: find.text('gpt-6-astra'));
        final effort = find.descendant(of: picker, matching: find.text('Очень высокая'));
        expect(t.getBottomLeft(model).dy, lessThanOrEqualTo(t.getTopLeft(effort).dy));
        expect(t.getTopLeft(model).dx, closeTo(t.getTopLeft(effort).dx, 1));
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
