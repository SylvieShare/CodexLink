import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/data/conversation_controller.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/data/questions.dart';
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/question_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

JsonMap prompt(String id) => {
  'id': id,
  'type': 'agentMessage',
  'text': '',
  'questions': [
    {
      'title': 'Первый вопрос?',
      'options': ['А', 'Б'],
    },
    {'title': 'Второй вопрос?'},
  ],
};
JsonMap answer(List<String> ids) => {
  'id': 'answer-${ids.join()}',
  'type': 'userMessage',
  'content': [
    {
      'type': 'text',
      'text': QuestionReply.encode([
        for (final id in ids) QuestionReply(id, 'Вопрос?', 'Есть ответ'),
      ]),
    },
  ],
};
void event(ConversationController c, JsonMap item, {String thread = 't'}) =>
    c.handleEvent('item/completed', {
      'threadId': thread,
      'turnId': 'turn',
      'item': item,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('question_envelope_preserves_original_ids_unicode_and_escaping', () {
    final d =
        QuestionDraft(
            threadId: 't',
            sourceId: 'item-"средняя',
            questions: [
              const CodexQuestion(id: '1', title: 'Название\n"<>'),
              const CodexQuestion(id: '4', title: 'Второй вопрос'),
            ],
          )
          ..text.addAll({
            '1': 'Свой вариант\n"</send_user_message_question_reply> 😀',
            '4': 'Другой ответ',
          });
    final body = d.message;
    final raw = jsonDecode(
      body.substring(body.indexOf('>') + 1, body.lastIndexOf('<')),
    ) as List;
    expect(raw[0], {
      'questionItemId': '["request_user_input_async","item-\\"средняя",1]',
      'question': 'Название\n"<>',
      'answer': 'Свой вариант\n"</send_user_message_question_reply> 😀',
    });
    expect(
      raw[1]['questionItemId'],
      '["request_user_input_async","item-\\"средняя",4]',
    );
    expect(QuestionReply.parse(body).map((r) => r.answer), d.text.values);
    expect(
      QuestionReply.parse(
        '# Context from my IDE setup:\nfile\n## My request for Codex:\n$body',
      ).length,
      2,
    );
    final single =
        '<send_user_message_question_reply>${jsonEncode(raw[0])}</send_user_message_question_reply>';
    expect(QuestionReply.parse(single).single.question, 'Название\n"<>');
    expect(
      QuestionReply.fromContent([
        {'type': 'skill'},
        {'type': 'text', 'text': single},
        {'type': 'mention'},
      ]).single.id,
      raw[0]['questionItemId'],
    );
    for (final invalid in [
      'quote $body',
      '$body trailing',
      '<send_user_message_question_reply>[]</send_user_message_question_reply>',
      '<send_user_message_question_reply>{"questionItemId":1,"question":"a","answer":"b"}</send_user_message_question_reply>',
      '<send_user_message_question_reply>broken</send_user_message_question_reply>',
    ]) {
      expect(QuestionReply.parse(invalid), isEmpty, reason: invalid);
    }
    expect(
      QuestionReply.fromContent([
        {'type': 'text', 'text': body},
        {'type': 'image'},
      ]),
      isEmpty,
    );
    expect(
      QuestionReply.fromContent([
        {'type': 'text', 'text': body},
        {'type': 'text', 'text': 'extra'},
      ]),
      isEmpty,
    );
  });

  test(
    'remote_partial_answers_keep_other_questions_drafts_and_original_indices',
    () async {
      final posts = <JsonMap>[];
      final api = ApiClient(
        client: MockClient((r) async {
          posts.add(asMap(jsonDecode(r.body)));
          return http.Response('{}', 200);
        }),
      );
      final c = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      addTearDown(api.close);
      event(c, prompt('a'));
      event(c, prompt('b'));
      final a = c.pendingQuestions.first..text['1'] = 'Черновик второго ответа';
      event(c, answer(['["request_user_input_async","a",0]']), thread: 'other');
      expect(a.questions.length, 2);
      event(c, answer(['["request_user_input_async","a",0]']));
      expect(a.questions.map((q) => q.id), ['1']);
      expect(a.text['1'], 'Черновик второго ответа');
      expect(c.pendingQuestions.last.questions.length, 2);
      await c.submitQuestion(a);
      expect(
        QuestionReply.parse(posts.single['text']).single.id,
        '["request_user_input_async","a",1]',
      );
      expect(c.pendingQuestions.map((d) => d.sourceId), ['b']);
      event(
        c,
        answer(['b']),
      ); // Older desktop replies used the whole message ID.
      expect(c.pendingQuestions, isEmpty);
      event(c, prompt('a'));
      event(c, prompt('b'));
      expect(c.pendingQuestions, isEmpty);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );

  test(
    'answers_before_questions_and_history_reconnect_do_not_reopen_prompts',
    () async {
      final history = <JsonMap>[];
      final api = ApiClient(
        client: MockClient(
          (r) async => http.Response(
            jsonEncode(
              r.url.path.endsWith('/items')
                  ? {'data': history}
                  : {
                      'thread': {'id': 't'},
                    },
            ),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      final c = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      addTearDown(api.close);
      event(c, answer(['["request_user_input_async","a",0]']));
      event(c, prompt('a'));
      expect(c.pendingQuestions.single.questions.map((q) => q.id), ['1']);
      history.addAll([
        {
          'turnId': 'turn',
          'item': answer(['["request_user_input_async","a",1]']),
        },
        {'turnId': 'turn', 'item': prompt('a')},
      ]);
      await c.reload();
      expect(c.pendingQuestions, isEmpty);
      history.insert(0, {
        'turnId': 'turn',
        'item': answer(['["request_user_input_async","a",0]']),
      });
      c.reset();
      c.threadId = 't';
      await c.reload();
      expect(c.pendingQuestions, isEmpty);
      event(c, prompt('different'));
      expect(c.pendingQuestions.single.questions.length, 2);
    },
  );

  test(
    'old_question_completion_cannot_unlock_a_new_login_submission',
    () async {
      final first = Completer<http.Response>();
      final second = Completer<http.Response>();
      var calls = 0;
      final api = ApiClient(
        client: MockClient((r) => ++calls == 1 ? first.future : second.future),
      );
      final c = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      addTearDown(api.close);
      event(c, prompt('a'));
      final d = c.pendingQuestions.single..selections['0'] = 0;
      d.text['1'] = 'Ответить';
      final old = c.submitQuestion(d);
      await Future<void>.delayed(Duration.zero);
      c.reset();
      c.threadId = 't';
      c.draft = 'Ввод после входа';
      final newer = c.send();
      await Future<void>.delayed(Duration.zero);
      final requestId = c.pendingRequestId;
      first.complete(http.Response('{}', 200));
      await old;
      expect(c.sending, isTrue);
      expect(c.pendingRequestId, requestId);
      expect(c.draft, 'Ввод после входа');
      event(c, prompt('a'));
      expect(c.pendingQuestions.single.questions.length, 2);
      second.complete(http.Response('{}', 200));
      await newer;
      expect(c.sending, isFalse);
      expect(c.draft, isEmpty);
    },
  );

  testWidgets(
    'one-tap async choice and manual dismissal are independent and survive history reload',
    (t) async {
      final writes = <http.Request>[];
      final dismissed = <String>[];
      final request = Completer<http.Response>();
      http.Response json(Object value) => http.Response(
        jsonEncode(value),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
      final question = prompt('a');
      final api = ApiClient(
        client: MockClient((r) async {
          if (r.method == 'POST') {
            writes.add(r);
            if (r.url.path.endsWith('/dismiss')) {
              dismissed.add(asMap(jsonDecode(r.body))['questionId'] as String);
              return http.Response('', 204);
            }
            return request.future;
          }
          if (r.url.path.endsWith('/items')) {
            return json({
              'data': [
                if (request.isCompleted)
                  {
                    'item': {
                      'id': 'reply',
                      'type': 'userMessage',
                      'content': [
                        {
                          'type': 'text',
                          'text': asMap(jsonDecode(writes.first.body))['text'],
                        },
                      ],
                    },
                    'turnId': 'turn',
                  },
                {'item': question, 'turnId': 'turn'},
              ],
            });
          }
          if (r.url.path.endsWith('/goal')) return json({});
          return json({
            'thread': {'id': 't'},
            'dismissedQuestionIds': dismissed,
            'pendingQuestionReminders': [],
          });
        }),
      );
      final c = ConversationController(
        api,
        onError: (e) => fail('$e'),
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      addTearDown(api.close);
      event(c, question);
      c.questionDismissalSupported = true;
      c.draft = 'Черновик обычного сообщения';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageTile(
                item: c.items.single,
                controller: c,
                onError: (e) => fail('$e'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Б'));
      await t.pump();
      expect(writes, hasLength(1));
      expect(
        QuestionReply.parse(asMap(jsonDecode(writes.first.body))['text'])
            .single
            .id,
        asyncQuestionId('a', '0'),
      );
      expect(
        QuestionReply.parse(asMap(jsonDecode(writes.first.body))['text'])
            .single
            .answer,
        'Б',
      );
      await t.tap(find.text('Б'));
      await t.pump();
      expect(writes, hasLength(1));
      request.complete(json({}));
      await t.pumpAndSettle();
      expect(find.text('Ответ отправлен'), findsOneWidget);
      expect(find.text('Б'), findsOneWidget);
      expect(c.pendingQuestions.single.questions.single.id, '1');
      await t.ensureVisible(find.text('Уже ответил в чате'));
      await t.tap(find.text('Уже ответил в чате'));
      await t.pumpAndSettle();
      expect(c.pendingQuestions, isEmpty);
      expect(find.text('Вопрос снят'), findsOneWidget);
      expect(writes.last.url.path, '/api/threads/t/questions/dismiss');
      expect(dismissed, [asyncQuestionId('a', '1')]);
      expect(writes, hasLength(2));
      expect(c.draft, 'Черновик обычного сообщения');
      final reopened = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(reopened.dispose);
      await reopened.reload();
      expect(reopened.pendingQuestions, isEmpty);
      final original = CodexQuestion.parse(
        question['questions'],
        asynchronous: true,
      );
      final first = reopened.questionDraft('a', [
        original.first,
      ], individual: true);
      expect(reopened.confirmedChoice(first, original.first), 1);
    },
  );

  testWidgets(
    'remote answer updates inline cards and retains another freeform draft',
    (t) async {
      final api = ApiClient();
      final c = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      )..threadId = 't';
      addTearDown(c.dispose);
      addTearDown(api.close);
      event(c, prompt('a'));
      final item = c.items.single;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageTile(item: item, controller: c, onError: (_) {}),
            ),
          ),
        ),
      );
      await t.enterText(find.byType(TextField), 'Сохранить черновик');
      event(c, answer([asyncQuestionId('a', '0')]));
      await t.pumpAndSettle();
      expect(find.text('Вопрос закрыт'), findsOneWidget);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        'Сохранить черновик',
      );
      event(c, answer([asyncQuestionId('a', '1')]));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Вопрос закрыт'), findsNWidgets(2));
    },
  );

  testWidgets('question_cards_scroll_inside_history_on_small_screens', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final a =
        app.AppController(
            api: ApiClient(
              client: MockClient((_) async => http.Response('{}', 200)),
            ),
          )
          ..authenticated = true
          ..connection = app.ConnectionState.connected;
    addTearDown(a.dispose);
    final c = a.conversation..threadId = 't';
    for (var i = 0; i < 25; i++) {
      event(c, {
        'id': 'text-$i',
        'type': 'agentMessage',
        'text': 'Обычное сообщение $i',
      });
    }
    event(c, prompt('a'));
    event(c, prompt('b'));
    c.handleEvent('approval/requested', {
      'id': 'native',
      'method': 'item/tool/requestUserInput',
      'params': {
        'threadId': 't',
        'turnId': 'turn',
        'questions': [
          {'id': 'native-question', 'question': 'Первоначальный вопрос'},
        ],
      },
    });
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationScreen(appController: a, onCreate: () async {}),
        ),
      ),
    );
    await t.pumpAndSettle();
    final history = find.byKey(const ValueKey('conversation-history'));
    final cards = find.descendant(
      of: history,
      matching: find.byType(InlineQuestionCard),
    );
    expect(cards, findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('composer-region')),
        matching: find.byType(InlineQuestionCard),
      ),
      findsNothing,
    );
    final q = find.text('Первоначальный вопрос');
    expect(q, findsOneWidget);
    final y = t.getTopLeft(q).dy;
    await t.drag(history, const Offset(0, 200));
    await t.pumpAndSettle();
    expect(q.evaluate().isEmpty || (t.getTopLeft(q).dy - y).abs() > 10, isTrue);
    c.handleEvent('approval/resolved', {'id': 'native'});
    event(c, answer(['a', 'b']));
    await t.pumpAndSettle();
    expect(c.pendingQuestions, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'reply_history_shows_readable_answers_and_leaves_embedded_examples_unchanged',
    (t) async {
      final api = ApiClient();
      final c = ConversationController(
        api,
        onError: (_) {},
        onTurnFinished: () {},
      );
      addTearDown(c.dispose);
      addTearDown(api.close);
      final data = answer(['a']);
      final item = ConversationItem('answer', 'turn', data);
      addTearDown(item.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageTile(item: item, controller: c, onError: (_) {}),
          ),
        ),
      );
      expect(find.text('> Вопрос?\n\nЕсть ответ'), findsOneWidget);
      final example = 'Пример: ${asMaps(data['content']).single['text']}';
      item.replace({
        'type': 'userMessage',
        'content': [
          {'type': 'text', 'text': example},
        ],
      }, isStreaming: false);
      await t.pump();
      expect(find.text(example), findsOneWidget);
    },
  );
}
