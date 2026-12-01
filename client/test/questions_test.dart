import 'dart:async';
import 'dart:convert';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/conversation_controller.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/data/questions.dart';
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:codex_link/ui/question_prompt.dart';
import 'package:codex_link/ui/task_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response reply(Object value, [int status = 200]) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

const questionData = [
  {
    'id': 'choice',
    'header': 'Вариант',
    'question': 'Как выполнить задачу?',
    'isOther': false,
    'isSecret': false,
    'options': [
      {'label': 'Поэтапно (рекомендуется)', 'description': 'Сначала проверить главный сценарий, затем выпустить.'},
      {'label': 'За один раз', 'description': 'Сразу представить полное решение.'},
    ],
  },
  {
    'id': 'other',
    'header': 'Объём работ',
    'question': 'Какие платформы нужны?',
    'isOther': true,
    'isSecret': false,
    'options': [
      {'label': 'Телефон', 'description': 'Сначала мобильная версия.'},
    ],
  },
  {
    'id': 'secret',
    'header': 'Секретное поле',
    'question': 'Личный ответ',
    'isOther': false,
    'isSecret': true,
    'options': null,
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ConversationController c;
  late ApiClient api;
  setUp(() => SharedPreferences.setMockInitialValues({}));
  void setup(Future<http.Response> Function(http.Request) handler) {
    api = ApiClient(client: MockClient(handler));
    c = ConversationController(api, onError: (_) {}, onTurnFinished: () {})
      ..threadId = 't';
  }

  tearDown(() {
    c.dispose();
    api.close();
  });
  JsonMap approval({bool blocking = true}) => {
    'id': 'pending',
    'method': 'item/tool/requestUserInput',
    'params': {
      'threadId': 't',
      'isBlocking': blocking,
      'questions': questionData,
    },
  };
  QuestionDraft draft({bool native = false}) => c.questionDraft('q', [
    CodexQuestion(
      id: native ? 'q' : '0',
      title: 'Какой вариант выбрать?',
      options: [(label: 'Поэтапно', description: '')],
    ),
  ], approvalId: native ? 'pending' : null)..selections[native ? 'q' : '0'] = 0;
  Future<void> show(WidgetTester t, Widget child) =>
      t.pumpWidget(MaterialApp(home: Scaffold(body: child)));

  testWidgets(
    'question_options_show_descriptions_validate_all_answers_and_hide_secrets',
    (t) async {
      final posts = <JsonMap>[];
      setup((r) async {
        posts.add(asMap(jsonDecode(r.body)));
        return http.Response('', 204);
      });
      c.approvals = [approval()];
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await show(
        t,
        ApprovalCard(
          approval: c.approvals.single,
          controller: c,
          onError: (e) => fail('$e'),
        ),
      );
      await t.tap(find.byTooltip('Ответить на вопрос'));
      await t.pumpAndSettle();
      expect(find.text('Сначала проверить главный сценарий, затем выпустить.'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Отправить ответ'))
            .onPressed,
        isNull,
      );
      expect(find.byKey(const ValueKey('question-choice-other')), findsNothing);
      await t.tap(find.byKey(const ValueKey('question-choice-option-0')));
      await t.pump();
      await t.ensureVisible(find.byKey(const ValueKey('question-other-other')));
      await t.tap(find.byKey(const ValueKey('question-other-other')));
      await t.pump();
      await t.enterText(
        find.byKey(const ValueKey('question-other-text')),
        'Телефон и браузер',
      );
      await t.ensureVisible(find.byKey(const ValueKey('question-secret-text')));
      final secret = t.widget<TextField>(
        find.byKey(const ValueKey('question-secret-text')),
      );
      expect(secret.obscureText, isTrue);
      expect(secret.enableSuggestions, isFalse);
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Отправить ответ'))
            .onPressed,
        isNull,
      );
      await t.enterText(
        find.byKey(const ValueKey('question-secret-text')),
        'private fixture',
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 280);
      t.view.physicalSize = const Size(320, 640);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await t.tap(find.text('Отправить ответ'));
      await t.pumpAndSettle();
      expect(posts, [
        {
          'result': {
            'answers': {
              'choice': {
                'answers': ['Поэтапно (рекомендуется)'],
              },
              'other': {
                'answers': ['Телефон и браузер'],
              },
              'secret': {
                'answers': ['private fixture'],
              },
            },
          },
        },
      ]);
      expect(find.byType(QuestionDialog), findsNothing);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    },
  );

  testWidgets(
    'question_failure_keeps_answers_when_dismissed_and_prevents_duplicate_submit',
    (t) async {
      var count = 0;
      final pending = Completer<http.Response>();
      setup((_) {
        count++;
        return count == 1
            ? Future.value(reply({'detail': 'Временно недоступно'}, 503))
            : pending.future;
      });
      c.approvals = [approval()];
      final d = draft(native: true);
      await show(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => QuestionDialog(controller: c, response: d),
            ),
            child: const Text('Открыть'),
          ),
        ),
      );
      await t.tap(find.text('Открыть'));
      await t.pumpAndSettle();
      await t.tap(find.text('Отправить ответ'));
      await t.pumpAndSettle();
      expect(find.text('Временно недоступно'), findsOneWidget);
      expect(d.answer(d.questions.single), 'Поэтапно');
      await t.tap(find.text('Ответить позже'));
      await t.pumpAndSettle();
      await t.tap(find.text('Открыть'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<ListTile>(find.byKey(const ValueKey('question-q-option-0')))
            .selected,
        isTrue,
      );
      await t.tap(find.text('Отправить ответ'));
      await t.pump();
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Отправка…'))
            .onPressed,
        isNull,
      );
      await c.submitQuestion(d);
      expect(count, 2);
      pending.complete(http.Response('', 204));
      await t.pumpAndSettle();
      expect(d.sent, isTrue);
      expect(c.approvals, isEmpty);
    },
  );

  testWidgets('question_resolved_remotely_disables_open_dialog', (t) async {
    var calls = 0;
    setup((_) async {
      calls++;
      return reply({});
    });
    c.approvals = [approval()];
    final d = draft(native: true);
    await show(t, QuestionDialog(controller: c, response: d));
    c.handleEvent('approval/resolved', {'id': 'pending'});
    await t.pumpAndSettle();
    expect(find.text('Вопрос уже закрыт. Проверьте последние сообщения в чате.'), findsOneWidget);
    expect(
      t
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Отправить ответ'))
          .onPressed,
      isNull,
    );
    await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
    expect(calls, 0);
  });

  test(
    'native_expiry_response_removes_stale_prompt_without_losing_other_requests',
    () async {
      setup(
        (_) async => reply({'code': 'approval_expired', 'detail': 'Устарело'}, 409),
      );
      c.approvals = [
        approval(),
        {...approval(), 'id': 'second'},
      ];
      final d = draft(native: true);
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      expect(c.approvals.map((a) => a['id']), ['second']);
      expect(c.questionAvailable(d), isFalse);
    },
  );

  test('question_reload_preserves_in_memory_draft_and_runtime_exit_expires_native_request', () async {
    setup(
      (r) async => reply(
        r.url.path.endsWith('/items')
            ? {'data': []}
            : r.url.path.endsWith('/goal')
            ? {}
            : {
                'thread': {'id': 't'},
                'approvals': [approval()],
              },
      ),
    );
    c.approvals = [approval()];
    final d = draft(native: true);
    d.text['q'] = 'private memory';
    await c.reload();
    expect(
      identical(c.questionDraft('q', d.questions, approvalId: 'pending'), d),
      isTrue,
    );
    expect(d.answer(d.questions.single), 'Поэтапно');
    expect(c.questionAvailable(d), isTrue);
    c.runtimeStopped();
    expect(c.questionAvailable(d), isFalse);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  for (final active in [false, true]) {
    test(
      'async_question_${active ? 'steers_active_turn' : 'starts_idle_turn'}_preserving_composer',
      () async {
        final calls = <http.Request>[];
        setup((r) async {
          calls.add(r);
          return reply({});
        });
        c.activeTurnId = active ? 'running' : null;
        c.draft = 'Первоначальный черновик';
        c.goalMode = true;
        c.goal = {'status': 'active', 'objective': 'Текущая цель'};
        c.references = [
          {'type': 'file', 'path': '/project/a.txt'},
        ];
        c.model = 'keep-model';
        c.effort = 'high';
        final d = draft();
        await c.submitQuestion(d);
        expect(calls.map((r) => r.url.path), [
          active
              ? '/api/threads/t/turns/running/steer'
              : '/api/threads/t/turns',
        ]);
        final body = asMap(jsonDecode(calls.single.body));
        expect(
          QuestionReply.parse(body['text']).single.id,
          '["request_user_input_async","q",0]',
        );
        expect(QuestionReply.parse(body['text']).single.answer, 'Поэтапно');
        expect(body.keys.toSet(), {'requestId', 'text'});
        expect(body['requestId'], isNotEmpty);
        expect(c.draft, 'Первоначальный черновик');
        expect(c.goalMode, isTrue);
        expect(c.goal?['objective'], 'Текущая цель');
        expect(c.references, [
          {'type': 'file', 'path': '/project/a.txt'},
        ]);
        expect(d.sent, isTrue);
        await c.submitQuestion(d);
        expect(calls.length, 1);
      },
    );
  }

  test(
    'async_unknown_submission_reconciles_without_replaying_or_changing_answer',
    () async {
      final calls = <http.Request>[];
      var state = 'pending';
      setup((r) async {
        calls.add(r);
        return r.method == 'POST' ? reply({}, 502) : reply({'state': state});
      });
      final d = draft();
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      final requestId = d.requestId;
      expect(requestId, isNotNull);
      expect(d.sent, isFalse);
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      expect(d.requestId, requestId);
      expect(calls.last.url.path, '/api/operations/$requestId');
      state = 'accepted';
      await c.submitQuestion(d);
      expect(d.sent, isTrue);
      expect(d.requestId, isNull);
      expect(calls.where((r) => r.method == 'POST').length, 1);
    },
  );

  test(
    'async_turn_change_preserves_answer_and_never_falls_back_to_new_turn',
    () async {
      final paths = <String>[];
      setup((r) async {
        paths.add(r.url.path);
        return reply({'code': 'turn_changed', 'detail': 'Шаг изменился'}, 409);
      });
      c.activeTurnId = 'previous';
      final d = draft();
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      expect(paths, ['/api/threads/t/turns/previous/steer']);
      expect(d.requestId, isNull);
      expect(d.answer(d.questions.single), 'Поэтапно');
      expect(d.sent, isFalse);
    },
  );

  test(
    'async_unknown_and_failed_operations_never_resend_until_explicit_retry',
    () async {
      var state = 'unknown';
      var posts = 0;
      setup((r) async {
        if (r.method == 'POST') {
          posts++;
          return reply({}, posts == 1 ? 502 : 200);
        }
        return reply({'state': state});
      });
      final d = draft();
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      final id = d.requestId;
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      expect(d.requestId, id);
      expect(posts, 1);
      state = 'failed';
      await expectLater(c.submitQuestion(d), throwsA(isA<ApiError>()));
      expect(d.requestId, isNull);
      expect(posts, 1);
      expect(d.answer(d.questions.single), 'Поэтапно');
      await c.submitQuestion(d);
      expect(posts, 2);
      expect(d.sent, isTrue);
    },
  );

  test(
    'question_drafts_are_isolated_by_thread_and_logout_clears_them',
    () async {
      setup(
        (r) async => reply(
          r.url.path.endsWith('/items')
              ? {'data': []}
              : r.url.path.endsWith('/goal')
              ? {}
              : {
                  'thread': {'id': 't'},
                },
        ),
      );
      final original = draft();
      await c.select('other');
      expect(c.questionAvailable(original), isFalse);
      final other = draft();
      expect(identical(original, other), isFalse);
      await c.select('t');
      expect(
        identical(c.questionDraft('q', original.questions), original),
        isTrue,
      );
      expect(original.answer(original.questions.single), 'Поэтапно');
      c.reset();
      c.threadId = 't';
      expect(c.questionDraft('q', original.questions).selections, isEmpty);
    },
  );

  testWidgets(
    'async_question_bar_allows_custom_answer_and_disappears_after_submission',
    (t) async {
      final posts = <JsonMap>[];
      setup((r) async {
        posts.add(asMap(jsonDecode(r.body)));
        return reply({});
      });
      final item = ConversationItem('async', 'turn', {
        'type': 'agentMessage',
        'text': '',
        'delivery': 'async',
        'questions': [
          {
            'title': 'Какой стиль нужен?',
            'options': ['Кратко (рекомендуется)', 'Подробно'],
          },
        ],
      });
      c.items.add(item);
      await show(t, QuestionBar(controller: c));
      expect(find.text('Какой стиль нужен?'), findsOneWidget);
      await t.tap(find.byTooltip('Ответить на вопрос'));
      await t.pumpAndSettle();
      expect(find.text('Кратко (рекомендуется)'), findsOneWidget);
      await t.tap(find.text('Другой ответ'));
      await t.pump();
      await t.enterText(find.byType(TextField), 'Свой стиль');
      await t.pump();
      await t.tap(find.text('Отправить ответ'));
      await t.pumpAndSettle();
      expect(
        QuestionReply.parse(posts.single['text']).single.id,
        '["request_user_input_async","async",0]',
      );
      expect(QuestionReply.parse(posts.single['text']).single.answer, 'Свой стиль');
      expect(find.byKey(const ValueKey('question-bar')), findsNothing);
    },
  );

  testWidgets('nonblocking_question_keeps_task_running_indicator', (t) async {
    setup((_) async => reply({}));
    c.activeTurnId = 'running';
    c.approvals = [approval(blocking: false)];
    await show(t, TaskActivity(controller: c, connected: true));
    expect(find.text('Выполняется'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    c.approvals = [approval()];
    await show(t, TaskActivity(controller: c, connected: true));
    await t.pumpAndSettle();
    expect(find.text('Ожидает ответа или разрешения'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
