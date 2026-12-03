import 'dart:io';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/apk_build.dart';
import 'package:codex_link/data/conversation_controller.dart';
import 'package:codex_link/ui/apk_card.dart';
import 'package:codex_link/ui/assistant_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'only a workspace APK link becomes a card, including a path with spaces',
    (t) async {
      final requests = <http.Request>[];
      final api = ApiClient(
        client: MockClient((r) async {
          requests.add(r);
          return http.Response('', 404);
        }),
      )..configure('http://127.0.0.1:47821', 'paired');
      final chat = ConversationController(
        api,
        onError: (e) => fail('$e'),
        onTurnFinished: () {},
      )..threadId = 'one';
      addTearDown(chat.dispose);
      addTearDown(api.close);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssistantMarkdown(
              controller: chat,
              streaming: false,
              onError: (e) => fail('$e'),
              text: 'Сборка [для телефона](<C:/demo/my app.apk>). [Сайт](https://external.test/a.apk)\n\n`[пример](other.apk)`',
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(ApkCard), findsOneWidget);
      expect(find.byTooltip('Скачать APK в «Загрузки»'), findsOneWidget);
      expect(t.widget<ApkCard>(find.byType(ApkCard)).name, 'my app.apk');
      expect(requests, hasLength(1));
      expect(requests.single.url.queryParameters['apkPreview'], 'true');
      expect(
        requests.single.url.queryParameters['path']!.toLowerCase(),
        'c:/demo/my app.apk',
      );
      expect(requests.single.headers['authorization'], 'Bearer paired');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  test('package metadata and installation state update without requesting installation', () async {
    final native = <String>[];
    var installed = 1;
    const channel = MethodChannel('codexlink/packages');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      native.add(call.method);
      if (call.method == 'preview') {
        return {
          'package': 'example.app',
          'name': 'Палитра',
          'version': '2.0',
          'code': 2,
          'installedVersion': '1.0',
          'installedCode': 1,
        };
      }
      if (call.method == 'status') {
        return {'installedCode': installed, 'installedVersion': '$installed.0'};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final api = ApiClient(
      client: MockClient(
        (_) async => http.Response.bytes(
          [1, 2],
          200,
          headers: {
            'content-type': 'application/vnd.codexlink.apk-preview+zip',
          },
        ),
      ),
    );
    addTearDown(api.close);
    final model = ApkBuild.forFile(api, api.uri('/api/attachments/example'));
    void observe() {}
    model.addListener(observe);
    addTearDown(() => model.removeListener(observe));
    await model.prepare();
    expect(model.title, 'Палитра');
    expect(model.actionLabel, 'Обновить');
    installed = 2;
    await model.refreshStatus();
    expect(model.actionLabel, 'Переустановить');
    expect(model.statusLabel, 'Установлено · 2.0');
    expect(native, ['preview', 'status']);
  });
  test(
    'saving an APK transfers the original bytes and leaves installation alone',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'codexlink-download-test',
      );
      addTearDown(() => temp.delete(recursive: true));
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      const native = MethodChannel('codexlink/packages');
      final calls = <String>[];
      final bytes = [80, 75, 0, 3, 255];
      File? staged;
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call.method);
        if (call.method == 'allowDownloads') return true;
        if (call.method == 'saveToDownloads') {
          expect(call.arguments['name'], 'Сборка 1.apk');
          staged = File(call.arguments['path'] as String);
          expect(await staged!.readAsBytes(), bytes);
          return 'Сборка 1 (1).apk';
        }
        fail('Unexpected: ${call.method}');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final api = ApiClient(
        client: MockClient((r) async {
          expect(r.headers['authorization'], 'Bearer device');
          expect(r.url.queryParameters.containsKey('apkPreview'), isFalse);
          return http.Response.bytes(bytes, 200);
        }),
      )..configure('http://127.0.0.1:47821', 'device');
      addTearDown(api.close);
      final model = ApkBuild.forFile(
        api,
        api.uri('/api/threads/test/file', {
          'path': 'build/Сборка 1.apk',
          'download': 'true',
        }),
      );
      model.installedCode = 7;
      model.code = 6;
      expect(await model.download('Имя ссылки'), 'Сборка 1 (1).apk');
      expect(calls, ['allowDownloads', 'saveToDownloads']);
      expect(model.installedCode, 7);
      expect(model.busy, isFalse);
      expect(await staged!.exists(), isFalse);
    },
  );
}
