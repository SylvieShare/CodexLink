import 'package:codex_link/ui/thread_list_tile.dart';
import 'package:codex_link/data/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('running_thread_uses_an_indicator_without_tinting_the_row', (t) async {
    for (final brightness in Brightness.values) {
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: Scaffold(
            body: Column(
              children: [
                ThreadListTile(
                  id: 'active',
                  title: 'Редактирование',
                  status: const ChatStatus(running: true),


                  onOpen: () {},
                  onArchive: () {},
                  onClose: () {},
                ),
                ThreadListTile(
                  id: 'idle',
                  title: 'История',
                  status: const ChatStatus(),


                  onOpen: () {},
                  onArchive: () {},
                  onClose: null,
                ),
              ],
            ),
          ),
        ),
      );
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      final active = t.widget<Material>(
        find.byKey(const ValueKey('thread-surface-active')),
      );
      final idle = t.widget<Material>(
        find.byKey(const ValueKey('thread-surface-idle')),
      );
      expect(active.color, idle.color);
      expect(active.color, Colors.transparent);
      expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsNothing);
      expect(find.textContaining('Сегодня'), findsNothing);
      expect(active.shape, isA<RoundedRectangleBorder>());
      expect(
        (active.shape as RoundedRectangleBorder).side.style,
        BorderStyle.none,
      );
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('a pending question takes priority over running and unread indicators', (t) async {
    Future<void> draw(bool pending) => t.pumpWidget(MaterialApp(home:Scaffold(
      body:ThreadListTile(id:'q',title:'Палитра',status:ChatStatus(running:true,unread:true,externalWriter:true,hasQuestion:pending),onOpen:(){},onArchive:null,onClose:null))));
    await draw(true);
    expect(find.byTooltip('Ожидает вашего ответа'), findsOneWidget);
    expect(find.byKey(const ValueKey('thread-progress-q')), findsNothing);
    expect(find.byTooltip('Чатом управляет другой клиент'), findsOneWidget);
    expect(find.text('Палитра'), findsOneWidget);
    await draw(false);
    expect(find.byTooltip('Ожидает вашего ответа'), findsNothing);
    expect(find.byKey(const ValueKey('thread-progress-q')), findsOneWidget);
  });

  {
    testWidgets('native_long_press_actions_cancel_and_live_state', (t) async {
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final calls = <String>[];
      var running = true;
      var busy = false;
      var archived = false;
      late StateSetter update;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return ThreadListTile(
                  id: 'one',
                  title: 'Название чата',
                  status: ChatStatus(running: running, busy: busy),
                  archived: archived,

                  onOpen: () => calls.add('open'),
                  onRename: (name) async => calls.add('rename:$name'),
                  onArchive: () => calls.add(archived ? 'restore' : 'archive'),
                  onClose: () => calls.add('close'),
                );
              },
            ),
          ),
        ),
      );
      final tile = find.byKey(const ValueKey('thread-open-one'));
      await t.drag(tile, const Offset(150, 0));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls, isEmpty);
      expect(find.text('Архивировать чат'), findsNothing);
      await t.longPress(tile);
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls, isEmpty);
      expect(find.text('Архивировать чат'), findsOneWidget);
      expect(find.text('Закрыть чат'), findsOneWidget);
      await t.tap(find.text('Отмена'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, isEmpty);
      await t.longPress(tile);
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      await t.tap(find.text('Архивировать чат'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls, ['archive']);
      await t.longPress(tile);
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      await t.tap(find.text('Закрыть чат'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls, ['archive', 'close']);
      await t.longPress(tile);
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      update(() {
        running = false;
        archived = true;
      });
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(find.text('Закрыть чат'), findsNothing);
      expect(find.text('Архивировать чат'), findsNothing);
      await t.tap(find.text('Восстановить чат'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls, ['archive', 'close', 'restore']);
      await t.longPress(tile);
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      await t.tap(find.text('Переименовать'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      await t.enterText(find.byType(TextField), '  Новое имя  ');
      await t.pump();
      await t.tap(find.text('Сохранить'));
      await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
      expect(calls.last,'rename:Новое имя');
      update(() => busy = true);
      await t.pump();
      await t.longPress(tile);
      await t.pump();
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, ['archive', 'close', 'restore', 'rename:Новое имя']);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('vertical_scroll_does_not_reveal_or_trigger_thread_actions', (
    t,
  ) async {

    var actions = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 250,
            child: ListView(
              children: [
                for (var i = 0; i < 15; i++)
                  ThreadListTile(
                    id: '$i',
                    title: 'Чат $i',
                    status: const ChatStatus(),


                    onOpen: () => actions++,
                    onArchive: () => actions++,
                    onClose: null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    final scroll = t.state<ScrollableState>(find.byType(Scrollable));
    final before = scroll.position.pixels;
    await t.drag(find.byType(ListView), const Offset(0, -150));
    await t.pump(); await t.pump(const Duration(milliseconds: 350)); await t.pump();
    expect(scroll.position.pixels, greaterThan(before));

    expect(actions, 0);
    expect(t.takeException(), isNull);
  });
}
