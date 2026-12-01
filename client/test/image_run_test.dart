import 'dart:async';

import 'package:codex_link/data/api_client.dart';
import 'package:codex_link/data/app_controller.dart' as app;
import 'package:codex_link/data/chat_image_cache.dart';
import 'package:codex_link/data/models.dart';
import 'package:codex_link/ui/assistant_markdown.dart';
import 'package:codex_link/ui/chat_image.dart';
import 'package:codex_link/ui/conversation_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Images extends ChatImageCache {
  _Images(super.api);
  Size? dimensions;
  final pending = Completer<ChatImageData>();
  @override
  ChatImageData? known(String thread, Uri uri, {required bool local}) =>
      dimensions == null
      ? null
      : ChatImageData(null, null, false, dimensions: dimensions);
  @override
  Future<ChatImageData> load(
    String thread,
    Uri uri, {
    required bool local,
    required bool persist,
  }) => pending.future;
}

void main() {
  testWidgets(
    'adjacent image events make lazy rows and wrap without crossing text',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(420, 930);
      addTearDown(t.view.resetPhysicalSize);
      final api = ApiClient();
      final c = app.AppController(api: api, imageCache: _Images(api));
      addTearDown(c.dispose);
      final chat = c.conversation..threadId = 'group';
      ConversationItem picture(int i) => ConversationItem('p$i', 'turn', {
        'type': 'imageView',
        'media': {'id': 'p$i', 'name': 'Фото $i'},
      });
      chat.items.addAll([
        picture(1),
        picture(2),
        picture(3),
        ConversationItem('text', 'turn', {
          'type': 'agentMessage',
          'text': 'Между фотографиями',
        }),
        picture(4),
      ]);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ConversationScreen(appController: c, onCreate: () async {}),
          ),
        ),
      );
      Finder f(int i) =>
          find.byWidgetPredicate((w) => w is ChatImage && w.name == 'Фото $i');
      Offset at(int i) => t.getTopLeft(f(i));
      expect(at(1).dy, at(2).dy);
      expect(at(2).dx, greaterThan(at(1).dx));
      expect(at(3).dy, greaterThan(at(2).dy));
      expect(at(4).dy, greaterThan(at(3).dy));
      expect(find.text('Открыть изображение'), findsNothing);
      t.view.physicalSize = const Size(820, 930);
      await t.pump();
      expect(at(1).dy, at(3).dy);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Markdown image-only paragraphs wrap together and respect a caption',
    (t) async {
      final api = ApiClient();
      final c = app.AppController(api: api, imageCache: _Images(api));
      addTearDown(c.dispose);
      final chat = c.conversation..threadId = 'markdown';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 330,
              child: AssistantMarkdown(
                text: 'Образцы\n![A](a.png)\n\n![B](b.png)\n\n![C](c.png)\n\nПодпись\n\n![D](d.png)',
                streaming: false,
                controller: chat,
                onError: (_) {},
              ),
            ),
          ),
        ),
      );
      Finder pic(String name) =>
          find.byWidgetPredicate((w) => w is ChatImage && w.name == name);
      final a = t.getTopLeft(pic('A')),
          b = t.getTopLeft(pic('B')),
          cc = t.getTopLeft(pic('C')),
          d = t.getTopLeft(pic('D'));
      expect(a.dy, b.dy);
      expect(b.dx, greaterThan(a.dx));
      expect(cc.dy, greaterThan(a.dy));
      expect(d.dy, greaterThan(cc.dy));
      expect(find.text('Подпись', findRichText: true), findsOneWidget);
    },
  );
  testWidgets(
    'a known preview reserves its exact proportions before bytes return',
    (t) async {
      final api = ApiClient();
      final cache = _Images(api)..dimensions = const Size(600, 180);
      final c = app.AppController(api: api, imageCache: cache);
      addTearDown(c.dispose);
      final chat = c.conversation..threadId = 'geometry';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300,
                child: ChatImage(
                  controller: chat,
                  uri: api.uri('/api/media/example'),
                  name: 'Карта',
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        t.getSize(find.byKey(const ValueKey('image-loading'))),
        const Size(300, 90),
      );
      expect(
        t.widget<AnimatedSize>(find.byType(AnimatedSize)).duration,
        Duration.zero,
      );
    },
  );
}
