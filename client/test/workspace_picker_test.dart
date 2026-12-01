import 'dart:convert';
import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/app_controller.dart';
import 'package:codex_link/ui/workspace_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  http.Response response(Object data, [int status = 200]) => http.Response(jsonEncode(data), status, headers: {'content-type':'application/json; charset=utf-8'});
  Widget harness(AppController app, void Function(WorkspaceTarget?) selected) => MaterialApp(home: Scaffold(body: Builder(builder: (context) =>
    TextButton(onPressed: () async => selected(await showWorkspacePicker(context, app)), child: const Text('Выбрать проект')))));

  testWidgets('Codex project selection uses native identity and root', (t) async {
    final app = AppController(api: ApiClient(client: MockClient((r) async => response([
      {'id':'native-id','name':'Настоящий проект','roots':[{'path':'/host/code'}]},
    ]))))..authenticated = true;
    addTearDown(app.dispose);
    WorkspaceTarget? selected;
    await t.pumpWidget(harness(app, (value) => selected = value));
    await t.tap(find.text('Выбрать проект')); await t.pumpAndSettle();
    expect(find.text('Настоящий проект'), findsOneWidget);
    await t.tap(find.text('Настоящий проект')); await t.pumpAndSettle();
    expect(selected?.projectId, 'native-id'); expect(selected?.path, '/host/code');
  });

  testWidgets('host directory picker navigates parents and confirms cwd', (t) async {
    final paths = <String?>[];
    final app = AppController(api: ApiClient(client: MockClient((r) async {
      if (r.url.path == '/api/projects') return response([]);
      final path = r.url.queryParameters['path'] ?? '/host'; paths.add(path);
      if (path == '/missing') return response({'detail':'Папка не существует'}, 404);
      return response({'path':path, 'homePath':'/host', 'parentPath': path == '/host' ? '/' : '/host',
        'entries': path == '/host' ? [{'name':'code','path':'/host/code'}] : []});
    })))..authenticated = true;
    addTearDown(app.dispose);
    WorkspaceTarget? selected;
    await t.pumpWidget(harness(app, (value) => selected = value));
    await t.tap(find.text('Выбрать проект')); await t.pumpAndSettle();
    await t.tap(find.text('Выбрать папку на компьютере')); await t.pumpAndSettle();
    await t.tap(find.text('code')); await t.pumpAndSettle();
    expect(find.text('/host/code'), findsOneWidget);
    await t.tap(find.byTooltip('На уровень выше')); await t.pumpAndSettle();
    expect(paths.last, '/host');
    await t.enterText(find.widgetWithText(TextField, 'Путь на компьютере'), '/missing');
    await t.tap(find.byTooltip('Перейти к папке')); await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Выбрать эту папку')).onPressed, isNull);
    await t.tap(find.byTooltip('Домашняя папка')); await t.pumpAndSettle();
    await t.tap(find.text('code')); await t.pumpAndSettle();
    await t.tap(find.text('Выбрать эту папку')); await t.pumpAndSettle();
    expect(selected?.projectId, isNull); expect(selected?.path, '/host/code');
    expect(t.takeException(), isNull);
  });

  testWidgets('creating project saves to Codex before starting its thread', (t) async {
    JsonMap? submitted;
    final app = AppController(api: ApiClient(client: MockClient((r) async {
      if (r.url.path == '/api/projects' && r.method == 'GET') return response([]);
      if (r.url.path == '/api/projects') {
        submitted = asMap(jsonDecode(r.body));
        return response({'project':{'id':'created-in-codex','name':submitted!['name'],'roots':[{'path':submitted!['path']}]}});
      }
      return response({'path':'/host/new','parentPath':'/host','entries':[]});
    })))..authenticated = true;
    addTearDown(app.dispose);
    WorkspaceTarget? selected;
    await t.pumpWidget(harness(app, (value) => selected = value));
    await t.tap(find.text('Выбрать проект')); await t.pumpAndSettle();
    await t.tap(find.text('Создать проект')); await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Название проекта'), 'Обновить проекты');
    await t.tap(find.text('Выбрать папку проекта')); await t.pumpAndSettle();
    await t.tap(find.text('Выбрать эту папку')); await t.pumpAndSettle();
    await t.tap(find.text('Создать и открыть чат')); await t.pumpAndSettle();
    expect(submitted?['name'], 'Обновить проекты'); expect(submitted?['path'], '/host/new');
    expect(submitted?['requestId'], matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(selected?.projectId, 'created-in-codex'); expect(app.projects.single['id'], 'created-in-codex');
  });
}
