import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';

import '../data/api_client.dart';
import '../data/app_controller.dart' as app;
import '../data/chat_display_preferences.dart';
import '../data/conversation_controller.dart';
import '../data/models.dart';
import '../data/questions.dart';
import 'question_prompt.dart';
import 'queued_input_bar.dart';
import 'composer_status_bar.dart';
import 'file_preview.dart';
import 'apk_card.dart';
import 'gateway_connection_button.dart';
import 'chat_status_indicator.dart';
import 'project_group_header.dart';
import 'assistant_markdown.dart';
import 'history_anchor.dart';
import 'image_run.dart';
import 'composer_commands.dart';
import 'task_activity.dart';
import 'usage_panels.dart';
import 'diff_view.dart';

class ConversationScreen extends StatefulWidget {
  const ConversationScreen({
    super.key,
    required this.appController,
    required this.onCreate,
    this.onBack,
  });
  final app.AppController appController;
  final Future<void> Function() onCreate;
  final VoidCallback? onBack;
  @override
  State<ConversationScreen> createState() => _ConversationScreenState();
}

class _ConversationScreenState extends State<ConversationScreen> with WidgetsBindingObserver {
  Timer? _controlRetry;
  bool _checkingControl = false;
  bool _routeVisible = false;
  bool _resumed = true;
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _returningToLatest = false;
  bool _edgeCheckPending = false;
  final _prefetchedCursors = <String>{};
  bool _goalBusy = false;
  final Key _historyCenter = UniqueKey();
  final _expandedActionIds = <String>{};
  String? _readingPivotId;
  String? _latestVisibleId;
  bool _follow = true;
  String? _lastThread;
  ConversationController get controller => widget.appController.conversation;
  @override
  void initState() {
    super.initState();
    _lastThread = controller.threadId;
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    widget.appController.addListener(_syncVisibility);
    controller.addListener(_changed);
    _scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _routeVisible = (ModalRoute.isCurrentOf(context) ?? true) && TickerMode.valuesOf(context).enabled;
    _syncVisibility();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _syncVisibility();
  }

  String? get _visibleThread {
    final opening = widget.appController.openingThread;
    if (!_routeVisible || !_resumed || !widget.appController.authenticated ||
        (opening != null && opening != controller.threadId)) {
      return null;
    }
    return controller.threadId;
  }

  bool get _shouldRetry => _visibleThread != null && widget.appController.usable &&
      !controller.canControl && !controller.detached && !controller.archived && !controller.loading;

  void _syncVisibility() {
    widget.appController.notifications.setVisibleThread(this, _visibleThread);
    if (!_shouldRetry) {
      _controlRetry?.cancel();
      _controlRetry = null;
    } else if (!_checkingControl && _controlRetry == null) {
      _controlRetry = Timer(const Duration(seconds: 2), _retry);
    }
  }

  Future<void> _retry() async {
    _controlRetry = null;
    if (!_shouldRetry) return;
    _checkingControl = true;
    try {
      await controller.retryControl();
    } catch (error) {
      // A missed probe should not interrupt reading or produce repeated snackbars.
      debugPrint('CodexLink: control check failed (${error.runtimeType})');
    } finally {
      _checkingControl = false;
      if (mounted) _syncVisibility();
    }
  }

  void _changed() {
    _syncVisibility();
    if (_lastThread == controller.threadId) return;
    _lastThread = controller.threadId;
    _expandedActionIds.clear();
    _prefetchedCursors.clear();
    _follow = true;
    _readingPivotId = null;
    _latestVisibleId = null;
  }

  void _onScroll() {
    if (_returningToLatest || !_scroll.hasClients || _scroll.positions.length != 1) return;
    final position = _scroll.position;
    if (_follow &&
        position.extentBefore > 1 &&
        position.userScrollDirection != ScrollDirection.idle) {
      setState(() {
        _readingPivotId = _latestVisibleId;
        _follow = false;
      });
    } else if (!_follow && position.extentBefore <= 1) {
      _returnToLatest();
      return;
    }
    if (!_follow) _loadOlderNearStart();
  }

  void _returnToLatest() {
    if (_returningToLatest) return;
    _returningToLatest = true;
    try {
      setState(() {
        _follow = true;
        _readingPivotId = null;
      });
      if (_scroll.hasClients && _scroll.positions.length == 1) {
        _scroll.jumpTo(0);
      }
    } finally {
      _returningToLatest = false;
    }
  }

  bool _metricsChanged(ScrollMetricsNotification event) {
    if (event.depth == 0 && !_follow && !_edgeCheckPending && event.metrics.extentBefore <= 1) {
      _edgeCheckPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _edgeCheckPending = false;
        if (mounted && !_follow && _scroll.hasClients && _scroll.positions.length == 1 &&
            _scroll.position.extentBefore <= 1) {
          _returnToLatest();
        }
      });
    }
    return false;
  }

  void _loadOlderNearStart() {
    if (_scroll.hasClients &&
        _scroll.positions.length == 1 &&
        _scroll.position.extentAfter < 240 &&
        !controller.loading &&
        !controller.loadingOlder &&
        controller.olderError == null &&
        controller.itemsCursor != null) {
      unawaited(controller.loadOlder());
    }
  }

  void _prefetchHistory(bool fewMessages) {
    final thread = controller.threadId;
    final cursor = controller.itemsCursor;
    if (cursor == null || controller.loading || controller.loadingOlder ||
        controller.olderError != null || _prefetchedCursors.contains(cursor) ||
        _prefetchedCursors.length >= 3) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || controller.threadId != thread || controller.itemsCursor != cursor ||
          controller.loading || controller.loadingOlder || controller.olderError != null ||
          !_scroll.hasClients || _scroll.positions.length != 1) {
        return;
      }
      if ((fewMessages || _scroll.position.extentAfter < 240) && _prefetchedCursors.add(cursor)) {
        unawaited(controller.loadOlder());
      }
    });
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      widget.appController.reportError(error);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, controller.display]),
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      final opening = widget.appController.openingThread;
      if (opening != null && opening != controller.threadId) {
        return const Center(child: CircularProgressIndicator());
      }
      if (controller.threadId == null) {
        return Column(
          children: [
            if (widget.onBack != null)
              Align(
                alignment: Alignment.centerLeft,
                child: BackButton(onPressed: widget.onBack),
              ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.auto_awesome_rounded,
                          size: 44,
                          color: colors.primary,
                        ),
                        const SizedBox(height: 24),
                        const Text(
                          'С чего начнём?',
                          style: TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -.8,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Откройте чат или начните новую задачу.\nРабота на компьютере продолжится, если вы закроете этот экран.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            height: 1.8,
                          ),
                        ),
                        const SizedBox(height: 28),
                        FilledButton.icon(
                          onPressed: widget.appController.usable
                              ? widget.onCreate
                              : null,
                          icon: const Icon(Icons.add),
                          label: const Text('Начать чат'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      }
      return LayoutBuilder(
        builder: (context, constraints) => Column(
          children: [
            _chatHeader(),
            const Divider(height: 1),
            if (!controller.canControl && (controller.archived || controller.detached))
              MaterialBanner(
                content: Text(controller.controlReason ?? 'Чат доступен для чтения.'),
                actions: [
                  TextButton(
                    onPressed: () => _perform(controller.archived ? controller.unarchive : () => controller.reload(reopen: true)),
                    child: Text(controller.archived ? 'Восстановить чат' : 'Открыть чат снова'),
                  ),
                ],
              )
            else if (!controller.canControl)
              Container(
                width: double.infinity,
                color: colors.surfaceContainerLow,
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Text(controller.controlReason ?? 'Восстанавливаем управление чатом…',
                    style: Theme.of(context).textTheme.bodySmall),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, bodyConstraints) => Column(
                  children: [
                    Expanded(
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          if (controller.items.isEmpty && !controller.loading)
                            Center(
                              child: Padding(
                                padding: const EdgeInsets.all(30),
                                child: Text(
                                  'Опишите задачу.\nМожно добавить файл или задать цель.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                    height: 1.8,
                                  ),
                                ),
                              ),
                            ),
                          Positioned.fill(child: LayoutBuilder(builder: (context, visible) {
                            // Paint the viewport behind the composer. Its measured height
                            // also reserves room below the latest row in this same frame.
                            final height = bodyConstraints.maxHeight;
                            final inset = (height - visible.maxHeight).clamp(0.0, height);
                            return OverflowBox(
                              alignment: Alignment.topCenter,
                              minHeight: height, maxHeight: height,
                              child: NotificationListener<ScrollMetricsNotification>(
                                onNotification: _metricsChanged,
                                child: _messageList(bodyConstraints.maxWidth, inset),
                              ),
                            );
                          })),
                          if (controller.loading && controller.items.isEmpty)
                            const Positioned(top:0,left:0,right:0,child:LinearProgressIndicator(minHeight: 2)),
                          Positioned(
                            right: 24,
                            bottom: 16,
                            child: IgnorePointer(
                              ignoring: _follow,
                              child: ExcludeSemantics(
                                excluding: _follow,
                                child: AnimatedSwitcher(
                                  duration: MediaQuery.disableAnimationsOf(context)
                                      ? Duration.zero : const Duration(milliseconds: 180),
                                  switchInCurve: Curves.easeOut,
                                  switchOutCurve: Curves.easeIn,
                                  child: _follow
                                      ? const SizedBox.shrink()
                                      : FilledButton.tonalIcon(
                                          onPressed: _returnToLatest,
                                          icon: const Icon(Icons.arrow_downward, size: 16),
                                          label: const Text('К последнему сообщению'),
                                        ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: bodyConstraints.maxHeight * .78,
                      ),
                      child: SingleChildScrollView(
                        key: const ValueKey('composer-region'),
                        reverse: true,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (controller.approvals.any(
                              (a) =>
                                  a['method'] != 'item/tool/requestUserInput',
                            ))
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 260,
                                ),
                                child: ListView(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    4,
                                    20,
                                    8,
                                  ),
                                  children: controller.approvals
                                      .where(
                                        (a) =>
                                            a['method'] !=
                                            'item/tool/requestUserInput',
                                      )
                                      .map(
                                        (a) => ApprovalCard(
                                          key: ValueKey(a['id']),
                                          approval: a,
                                          controller: controller,
                                          onError:
                                              widget.appController.reportError,
                                        ),
                                      )
                                      .toList(),
                                ),
                              ),
                            if (controller.uncertain)
                              Container(
                                padding: const EdgeInsets.fromLTRB(
                                  20,
                                  10,
                                  20,
                                  6,
                                ),
                                color: colors.tertiaryContainer,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Результат отправки неизвестен. Черновик сохранён. Проверьте последние сообщения и цель.',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                    Wrap(
                                      spacing: 8,
                                      children: [
                                        TextButton(
                                          onPressed: () =>
                                              _perform(controller.reconcile),
                                          child: const Text('Проверить результат'),
                                        ),
                                        TextButton(
                                          onPressed: () async {
                                            final confirmed =
                                                await showDialog<bool>(
                                                  context: context,
                                                  builder: (context) =>
                                                      AlertDialog(
                                                        title: const Text(
                                                          'Убедились, что запрос не выполнен?',
                                                        ),
                                                        content: const Text(
                                                          'Проверьте последние сообщения: повторная отправка может запустить задачу дважды.',
                                                        ),
                                                        actions: [
                                                          TextButton(
                                                            onPressed: () =>
                                                                Navigator.pop(
                                                                  context,
                                                                  false,
                                                                ),
                                                            child: const Text(
                                                              'Проверить ещё раз',
                                                            ),
                                                          ),
                                                          FilledButton(
                                                            onPressed: () =>
                                                                Navigator.pop(
                                                                  context,
                                                                  true,
                                                                ),
                                                            child: const Text(
                                                              'Восстановить черновик',
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                );
                                            if (confirmed == true) {
                                              controller.confirmNotSubmitted();
                                            }
                                          },
                                          child: const Text('Отправка не состоялась'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 940,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: (constraints.maxHeight * .27)
                                            .clamp(72, 200),
                                      ),
                                      child: SingleChildScrollView(
                                        key: const ValueKey(
                                          'composer-status-bars',
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (controller.goal != null &&
                                                controller.goal?['status'] !=
                                                    'complete')
                                              _goalCard(context),
                                            QueuedInputBar(
                                              controller: controller,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Composer(
                                      appController: widget.appController,
                                      onShowAttachments: () => _showFiles(context),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  List<JsonMap> _mediaFor(ConversationItem item) {
    if (item.type != 'mcpToolCall' && item.type != 'dynamicToolCall') return const [];
    final parts = item.type == 'mcpToolCall' ? asMap(item.data['result'])['content'] : item.data['contentItems'];
    return [for (final part in asMaps(parts)) if (asMap(part['media']).isNotEmpty) asMap(part['media'])];
  }

  bool _isAction(ConversationItem item) =>
      item.type.endsWith('ToolCall') ||
      const {
        'toolCall',
        'commandExecution',
        'webSearch',
        'contextCompaction',
      }.contains(item.type);

  Widget _messageList(double width, double composerInset) {
    final items = <ConversationItem>[];
    final pictures = <int,JsonMap>{};
    final identities = <String>[];
    void add(ConversationItem item,String id,[JsonMap? media]) {
      if(media!=null) pictures[items.length]=media;
      items.add(item);
      identities.add(id);
    }
    for (final item in controller.items) {
      if (controller.display.shows(item.type)) {
        final picture = item.type=='imageGeneration' || item.type=='imageView' ? asMap(item.data['media']) : null;
        add(item,item.id, picture!=null && picture.isNotEmpty ? picture : null);
      }
      for(final (i,media) in _mediaFor(item).indexed) {
        add(item,'media-${item.id}-$i',media);
      }
    }
    final boundary = identities.indexOf(_readingPivotId ?? '');
    _prefetchHistory(items.where((item) =>
        item.type == 'userMessage' || item.type == 'agentMessage' && item.text.trim().isNotEmpty).take(8).length < 8);
    _latestVisibleId = identities.lastOrNull;
    final rows = <({int start, int end, bool header, int columns})>[];
    final available = width.clamp(0,900).toDouble()-48;
    for (var start = 0; start < items.length;) {
      var end = start + 1;
      if (pictures.containsKey(start)) {
        while(end<items.length && pictures.containsKey(end) && items[end].turnId==items[start].turnId) {end++;}
        final columns=ImageRun.capacity(available,end-start);
        for(var i=start;i<end;i+=columns) {
          rows.add((start:i,end:(i+columns).clamp(i,end),header:false,columns:columns));
        }
      } else {
        if (_isAction(items[start])) {
          while (end < items.length && items[end].turnId == items[start].turnId &&
              !pictures.containsKey(end) && _isAction(items[end])) {end++;}
        }
        if (end-start == 1) {
          rows.add((start:start,end:end,header:false,columns:0));
        } else {
          rows.add((start:start,end:end,header:true,columns:0));
          if (items.getRange(start,end).any((item) => _expandedActionIds.contains(item.id))) {
            for(var i=start;i<end;i++) {rows.add((start:i,end:i+1,header:false,columns:0));}
          }
        }
      }
      start=end;
    }
    // While reading older messages, append newer rows on the other side of a
    // fixed sliver origin. Older history can also grow without moving this origin.
    final pivot = boundary < 0
        ? rows.length - 1
        : rows.lastIndexWhere((r) => r.start <= boundary && r.end > boundary);
    Key keyAt(int i) {
      final row = rows[i];
      if (row.columns>0) return ValueKey('gallery-${identities[row.start]}');
      if (!row.header) return ValueKey(items[row.start].id);
      final anchor = boundary >= row.start && boundary < row.end
          ? boundary
          : row.start;
      return ValueKey('actions-${items[anchor].id}');
    }

    Key wrapperKey(int index) => ValueKey(('history-row', keyAt(index)));
    final rowIndex = {for (var i = 0; i < rows.length; i++) wrapperKey(i): i};
    Widget rowContent(int index) {
      final row = rows[index];
      if (row.columns>0) {
        return Center(key:keyAt(index),child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:900),
          child:Padding(padding:const EdgeInsets.symmetric(horizontal:24,vertical:4),child:
            Align(alignment:Alignment.topLeft,child:ImageRun(columns:row.columns,images:[
              for(var i=row.start;i<row.end;i++) MediaPreview(key:ValueKey(identities[i]),controller:controller,
                media:pictures[i]!,onError:widget.appController.reportError),
            ])))));
      }
      if (!row.header) return _message(items[row.start]);
      final actions = items.getRange(row.start, row.end);
      final expanded = actions.any(
        (item) => _expandedActionIds.contains(item.id),
      );
      return Center(
        key: keyAt(index),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
            child: Semantics(
              expanded: expanded,
              button: true,
              child: ListTile(
                dense: true,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                tileColor: Theme.of(context).colorScheme.surfaceContainerLow,
                leading: const Icon(Icons.terminal_rounded, size: 19),
                title: Text('Действия · ${row.end - row.start}'),
                trailing: AnimatedRotation(
                  turns: expanded ? .25 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: const Icon(Icons.chevron_right),
                ),
                onTap: () => setState(() {
                  if (expanded) {
                    _expandedActionIds.removeAll(
                      actions.map((item) => item.id),
                    );
                  } else {
                    _expandedActionIds.add(items[row.start].id);
                  }
                }),
              ),
            ),
          ),
        ),
      );
    }

    Widget tail() => Padding(
      padding: EdgeInsets.only(bottom: composerInset),
      child: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 900),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final reminder in controller.unloadedQuestionReminders)
            Padding(padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
              child: QuestionReminder(controller: controller, id: reminder.key, title: reminder.value)),
          TaskActivity(controller: controller, onStop: widget.appController.usable && controller.canControl
              ? () => _perform(controller.stop) : null),
        ]),
      )),
    );
    Widget rowAt(int index) => Column(
      key: wrapperKey(index),
      mainAxisSize: MainAxisSize.min,
      children: [rowContent(index), if (index == rows.length - 1) tail()],
    );
    return KeyedSubtree(
      key: ValueKey(controller.threadId),
      child: NotificationListener<OverscrollNotification>(
        onNotification: (event) {
          if (event.depth == 0 && event.overscroll > 0) _loadOlderNearStart();
          return false;
        },
        child: CustomScrollView(
          key: const ValueKey('conversation-history'),
          controller: _scroll,
          reverse: true,
          center: _historyCenter,
          slivers: [
            SliverList.builder(
              itemCount: rows.length - pivot - 1,
              findChildIndexCallback: (key) {
                final i = rowIndex[key];
                return i != null && i > pivot ? i - pivot - 1 : null;
              },
              itemBuilder: (_, index) => rowAt(pivot + 1 + index),
            ),
            HistoryAnchor(
              key: _historyCenter,
              rowKey: pivot < 0 ? null : keyAt(pivot),
              keepTop: () =>
                  !_follow &&
                  _scroll.positions.length == 1 &&
                  _scroll.position.pixels >= 0,
              child: SliverToBoxAdapter(child: pivot < 0 ? tail() : rowAt(pivot)),
            ),
            SliverList.builder(
              itemCount: pivot < 0 ? 0 : pivot,
              findChildIndexCallback: (key) {
                final i = rowIndex[key];
                return i != null && i < pivot ? pivot - i - 1 : null;
              },
              itemBuilder: (_, index) => rowAt(pivot - index - 1),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: controller.olderError != null
                      ? TextButton.icon(
                          onPressed: controller.loadingOlder
                              ? null
                              : controller.loadOlder,
                          icon: const Icon(Icons.refresh),
                          label: const Text(
                            'Не удалось загрузить историю. Повторить',
                          ),
                        )
                      : controller.loadingOlder
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : controller.itemsCursor != null && _prefetchedCursors.length >= 3
                      ? TextButton(onPressed: controller.loadOlder, child: const Text('Загрузить предыдущие сообщения'))
                      : const SizedBox(height: 4),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _message(ConversationItem item) => ListenableBuilder(
    key: ValueKey(item.id),
    listenable: item,
    builder: (context, _) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 10,
                ),
                child: MessageTile(
                  item: item,
                  controller: controller,
                  onError: widget.appController.reportError,
                ),
              ),
            ),
          ),
  );

  Future<void> _goalAction(Future<void> Function() action) async {
    if (_goalBusy) return;
    setState(() => _goalBusy = true);
    try {
      await _perform(action);
    } finally {
      if (mounted) setState(() => _goalBusy = false);
    }
  }

  Widget _goalCard(BuildContext context) {
    final goal = controller.goal!;
    final enabled =
        controller.canControl && widget.appController.usable && !_goalBusy;
    return ComposerStatusBar(
      key: const ValueKey('active-goal-bar'),
      icon: Icons.flag_outlined,
      title: 'Цель · ${goalStatus(goal['status'] as String?)}',
      subtitle: goal['objective'] as String? ?? 'Цель',
      onTap: () => _showGoal(context),
      actions: [
        IconButton(
          tooltip: 'Изменить цель',
          onPressed: enabled ? () => _editGoal(context) : null,
          icon: const Icon(Icons.edit_outlined, size: 18),
        ),
        IconButton(
          tooltip: goal['status'] == 'active' ? 'Приостановить цель' : 'Продолжить работу над целью',
          onPressed: enabled
              ? () => _goalAction(
                  () => controller.setGoal(
                    status: goal['status'] == 'active' ? 'paused' : 'active',
                  ),
                )
              : null,
          icon: Icon(
            goal['status'] == 'active'
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
            size: 20,
          ),
        ),
        IconButton(
          tooltip: 'Удалить цель',
          onPressed: enabled ? () => _goalAction(controller.clearGoal) : null,
          icon: const Icon(Icons.delete_outline, size: 18),
        ),
      ],
    );
  }

  Future<void> _showGoal(BuildContext context) => showDialog<void>(
    context: context,
    builder: (dialogContext) => AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final goal = controller.goal;
        return AlertDialog(
          title: Text('Цель · ${goalStatus(goal?['status'] as String?)}'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(goal?['objective'] as String? ?? 'Цель удалена'),
                  const SizedBox(height: 18),
                  Text(
                    'Использовано ${compactNumber(goal?['tokensUsed'] as num?)} токенов${goal?['tokenBudget'] == null ? '' : ' / Бюджет ${compactNumber(goal?['tokenBudget'] as num?)}'}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            if (goal != null &&
                controller.canControl &&
                widget.appController.usable)
              TextButton(
                onPressed: () {
                  Navigator.pop(dialogContext);
                  _editGoal(this.context);
                },
                child: const Text('Изменить цель'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    ),
  );

  Future<void> _editGoal(BuildContext context) =>
      showGoalEditor(context, controller, widget.appController.reportError);

  Widget _chatHeader() {
    final app = widget.appController;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final id = controller.threadId;
        if (id == null) return const SizedBox.shrink();
        final row = app.threads
            .where((thread) => thread['id'] == id)
            .firstOrNull;
        final groups = app.projectGroups;
        final group = groups.forThread({...?row, ...controller.thread});
        final status = app.statusForThread(
          id,
          row: row,
          archived: controller.archived,
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            children: [
              if (widget.onBack != null) BackButton(onPressed: widget.onBack),
              Tooltip(
                message: group.name,
                child: ProjectIcon(
                  project: groups.projectFor(group),
                  api: app.api,
                  inChatHeader: true,
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        controller.title.replaceAll('\n', ' '),
                        key: const ValueKey('chat-title'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (status.visible) ...[
                      const SizedBox(width: 4),
                      ChatStatusIndicator(id: id, status: status),
                    ],
                  ],
                ),
              ),
              GatewayConnectionButton(controller: app),
              ContextUsage(controller: controller),
              WeeklyUsage(controller: app),
            ],
          ),
        );
      },
    );
  }

  Future<void> _showFiles(BuildContext context) async {
    await _perform(controller.reload);
    if (!context.mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 600),
      builder: (context) => SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Вложения чата',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 21),
                ),
              ),
              if (controller.files.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('Вложений пока нет.'),
                ),
              for (final file in controller.files)
                ListTile(
                  leading: Icon(
                    file['isImage'] == true
                        ? Icons.image_outlined
                        : Icons.description_outlined,
                  ),
                  title: Text(
                    file['name'] as String,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text('${compactNumber(file['size'] as num?)} Б'),
                  onTap: () => _perform(() => openAttachment(context, controller, file)),
                  trailing: IconButton(
                    tooltip: 'Удалить вложение',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('Удалить вложение?'),
                          content: const Text(
                            'Сообщения останутся в истории. Открыть файл снова не получится. Вложения активной задачи или цели можно удалить после завершения работы.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('Отмена'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: const Text('Удалить'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        await _perform(() => controller.deleteFile(file));
                      }
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controlRetry?.cancel();
    widget.appController.removeListener(_syncVisibility);
    widget.appController.notifications.setVisibleThread(this, null);
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }
}

class _ComposerSurface extends StatelessWidget {
  const _ComposerSurface({required this.goalMode, required this.child});
  final bool goalMode;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(24);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
          decoration: BoxDecoration(
            color: colors.surface.withValues(alpha: .64),
            borderRadius: radius,
            border: Border.all(color: goalMode ? colors.primary : colors.outlineVariant),
          ),
          child: child,
        ),
      ),
    );
  }
}

class Composer extends StatefulWidget {
  const Composer({super.key, required this.appController, this.onShowAttachments});
  final VoidCallback? onShowAttachments;
  final app.AppController appController;
  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  String? _threadId;
  bool _commands = false;
  String get _commandQuery {
    final text = _text.text;
    if (text.startsWith('/') && !text.contains('\n')) {
      return text.split(' ').first;
    }
    final cursor = _text.selection.baseOffset.clamp(0, text.length);
    final match = RegExp(r'(^|\s)@([^\s]*)$')
        .firstMatch(text.substring(0, cursor));
    return match == null ? '' : '@${match.group(2)}';
  }

  Future<void> _command(String command) async {
    final query = _commandQuery;
    if (query.startsWith('/') && _text.text.startsWith(query)) {
      _text.text = _text.text.substring(query.length).trimLeft();
    } else if (query.startsWith('@')) {
      final end = _text.selection.baseOffset.clamp(0, _text.text.length);
      _text.text = _text.text.replaceRange(end - query.length, end, '');
    }
    controller.setDraft(_text.text);
    setState(() => _commands = false);
    try {
      if (command == '/goal') {
        controller.setGoalMode(!controller.goalMode);
        _focus.requestFocus();
      } else if (command == '/mcp') {
        await showMcpCatalog(context, controller);
      } else {
        final reference = await selectComposerReference(
          context,
          controller,
          skill: command == '/skills',
          query: query.startsWith('@') ? query.substring(1) : '',
        );
        if (reference != null) controller.addReference(reference);
      }
    } catch (e) {
      widget.appController.reportError(e);
    }
  }

  ConversationController get controller => widget.appController.conversation;
  @override
  void initState() {
    super.initState();
    controller.addListener(_changed);
    _changed();
  }

  void _changed() {
    if (_threadId != controller.threadId || _text.text != controller.draft) {
      _threadId = controller.threadId;
      _text.value = TextEditingValue(
        text: controller.draft,
        selection: TextSelection.collapsed(offset: controller.draft.length),
      );
    }
    if (mounted) setState(() {});
  }

  Future<void> _send() async {
    if (!widget.appController.usable) return;
    final command = _commandQuery;
    if (command.isNotEmpty) {
      final target = command.startsWith('@') ? '@' : command;
      if (composerCommands.any((c) => c.$1 == target)) {
        await _command(target);
      } else {
        widget.appController.reportError(
          const ApiError('Неизвестная команда. Выберите /skills, /mcp, /goal или @файл.'),
        );
      }
      return;
    }
    await controller.send();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: _ComposerSurface(
        goalMode: controller.goalMode,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_commands || _commandQuery.isNotEmpty)
              CommandPalette(query: _commandQuery, onSelected: _command),
            if (controller.references.isNotEmpty)
              Wrap(
                spacing: 6,
                children: [
                  for (final reference in controller.references)
                    InputChip(
                      avatar: Icon(
                        reference['type'] == 'skill'
                            ? Icons.auto_awesome_outlined
                            : Icons.description_outlined,
                        size: 16,
                      ),
                      label: Text(reference['name'] as String),
                      tooltip: reference['path'] as String,
                      onDeleted: controller.sending
                          ? null
                          : () => controller.removeReference(reference),
                    ),
                ],
              ),
            if (controller.uploads.isNotEmpty)
              SizedBox(
                height: 64,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: controller.uploads.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final file = controller.uploads[index];
                    return ListenableBuilder(
                      listenable: file,
                      builder: (context, _) => Container(
                        width: 190,
                        padding: const EdgeInsets.fromLTRB(10, 6, 2, 6),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            if (file.uploaded?['isImage'] == true)
                              AttachmentPreview(
                                controller: controller,
                                id: file.uploaded!['id'] as String,
                                name: file.file.name,
                                compact: true,
                              )
                            else
                              const Icon(
                                Icons.insert_drive_file_outlined,
                                size: 18,
                              ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    file.file.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  if (file.running)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: LinearProgressIndicator(
                                        value: file.progress,
                                        minHeight: 3,
                                      ),
                                    ),
                                  if (!file.running)
                                    Text(
                                      file.error != null
                                          ? 'Ошибка загрузки · Повторить'
                                          : 'Готово',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: file.error == null
                                            ? colors.primary
                                            : colors.error,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (file.error != null)
                              IconButton(
                                tooltip: 'Загрузить снова',
                                onPressed: () =>
                                    controller.uploadAttachment(file),
                                icon: const Icon(Icons.refresh, size: 16),
                                visualDensity: VisualDensity.compact,
                              ),
                            IconButton(
                              tooltip: file.running ? 'Отменить загрузку' : 'Убрать вложение',
                              onPressed: () => controller.removeUpload(file),
                              icon: const Icon(Icons.close, size: 15),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            Focus(
              onKeyEvent: (node, event) {
                final desktop =
                    defaultTargetPlatform == TargetPlatform.linux ||
                    defaultTargetPlatform == TargetPlatform.windows ||
                    defaultTargetPlatform == TargetPlatform.macOS;
                if (desktop &&
                    event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.enter &&
                    !HardwareKeyboard.instance.isShiftPressed &&
                    !_text.value.composing.isValid) {
                  if (controller.canSend || _commandQuery.isNotEmpty) _send();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
                controller: _text,
                focusNode: _focus,
                readOnly: controller.sending || controller.uncertain,
                minLines: 2,
                maxLines: 6,
                maxLength: 200000,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: controller.goalMode
                      ? 'Опишите цель и отправьте сообщение…'
                      : controller.activeTurnId == null
                      ? 'Опишите задачу · / команда · @ файл'
                      : 'Добавьте уточнение к текущей задаче…',
                  filled: false,
                  counterText: '',
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 12,
                  ),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                onChanged: (text) {
                  controller.setDraft(text);
                  setState(() {});
                },
              ),
            ),
            _toolbar(colors),
          ],
        ),
      ),
    );
  }

  Widget _toolbar(ColorScheme colors) => LayoutBuilder(
    builder: (context, box) {
      final actionWidth = box.maxWidth < 320 ? 40.0 : 48.0;
      final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final showSendLabel =
          box.maxWidth >= 440 * scale.clamp(1, double.infinity);
      final sendLabel = _commandQuery.isNotEmpty
          ? 'Открыть'
          : controller.goalMode || controller.activeTurnId == null
          ? 'Отправить'
          : 'Дополнить';
      final onSend =
          widget.appController.usable &&
              (controller.canSend || _commandQuery.isNotEmpty)
          ? _send
          : null;
      final sendIcon = controller.sending
          ? const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.arrow_upward_rounded, size: 19);
      Widget action(Widget child) =>
          SizedBox(width: actionWidth, height: 48, child: child);
      final fast = IconButton(
        key: const ValueKey('fast-mode-toggle'),
        tooltip: !controller.serviceTierKnown
            ? 'Скорость неизвестна. Обновите чат'
            : controller.fastMode
            ? 'Быстрый режим включён · Вернуть обычную скорость'
            : 'Скорость: ${controller.serviceTier == 'flex' ? 'гибкая' : 'обычная'} · Включить быстрый режим',
        isSelected: controller.fastMode,
        onPressed: widget.appController.usable && controller.canChangeSpeed
            ? () async {
                try {
                  await controller.setFastMode(!controller.fastMode);
                } catch (error) {
                  widget.appController.reportError(error);
                }
              }
            : null,
        style: IconButton.styleFrom(
          foregroundColor: colors.onSurfaceVariant,
          backgroundColor: controller.fastMode
              ? colors.primaryContainer
              : Colors.transparent,
        ),
        icon: controller.speedBusy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.bolt_outlined, size: 22),
        selectedIcon: Icon(Icons.bolt_rounded, size: 22, color: colors.primary),
      );
      final attachment = IconButton(
        tooltip: 'Прикрепить файл',
        onLongPress: widget.onShowAttachments,
        onPressed: controller.sending
            ? null
            : () async {
                try {
                  await controller.pickFiles(widget.appController.maxFileBytes);
                } catch (error) {
                  widget.appController.reportError(error);
                }
              },
        icon: const Icon(Icons.add_circle_outline_rounded, size: 23),
      );
      final row = Row(
        key: const ValueKey('single-row-tools'),
        children: [
          action(fast),
          Expanded(child: _modelPicker(context)),
          action(attachment),
          action(
            IconButton(
              tooltip: 'Выбрать команду',
              onPressed: controller.canControl
                  ? () => setState(() => _commands = !_commands)
                  : null,
              icon: const Icon(Icons.terminal_rounded, size: 20),
            ),
          ),
          action(
            IconButton(
              tooltip: controller.goalMode
                  ? 'Отменить режим цели'
                  : 'Режим цели',
              isSelected: controller.goalMode,
              onPressed:
                  controller.canControl &&
                      !controller.sending &&
                      !controller.uncertain
                  ? () {
                      controller.setGoalMode(!controller.goalMode);
                      _focus.requestFocus();
                    }
                  : null,
              style: IconButton.styleFrom(
                backgroundColor: controller.goalMode
                    ? colors.primaryContainer
                    : Colors.transparent,
                foregroundColor: controller.goalMode
                    ? colors.onPrimaryContainer
                    : colors.onSurfaceVariant,
              ),
              icon: const Icon(Icons.flag_outlined, size: 21),
              selectedIcon: const Icon(Icons.flag_rounded, size: 21),
            ),
          ),
          if (showSendLabel)
            FilledButton.icon(
              key: const ValueKey('composer-send'),
              onPressed: onSend,
              icon: sendIcon,
              label: Text(sendLabel, style: const TextStyle(fontSize: 13)),
            )
          else
            action(
              IconButton.filled(
                key: const ValueKey('composer-send'),
                tooltip: sendLabel,
                onPressed: onSend,
                icon: sendIcon,
              ),
            ),
        ],
      );
      // Keep all actions in the same row even in a very narrow split-screen pane.
      final minWidth = 5 * actionWidth + 64;
      if (box.maxWidth < minWidth) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: minWidth, child: row),
        );
      }
      return row;
    },
  );

  Widget _modelPicker(BuildContext context) {
    final selected = widget.appController.models
        .where(
          (m) => controller.model == null
              ? m['isDefault'] == true
              : (m['model'] ?? m['id']) == controller.model,
        )
        .firstOrNull;
    final efforts = asMaps(selected?['supportedReasoningEfforts']);
    return PopupMenuButton<String>(
      tooltip: 'Модель и глубина рассуждений',
      enabled: controller.activeTurnId == null,
      onSelected: (value) {
        setState(() {
          if (value.startsWith('effort:')) {
            controller.effort = value.substring(7);
          } else {
            controller.model = value;
            final model = widget.appController.models.firstWhere(
              (m) => (m['model'] ?? m['id']) == value,
            );
            controller.effort = model['defaultReasoningEffort'] as String?;
          }
        });
      },
      itemBuilder: (context) => [
        for (final model in widget.appController.models)
          PopupMenuItem(
            value: model['model'] as String? ?? model['id'] as String,
            child: Text(
              model['displayName'] as String? ??
                  model['model'] as String? ??
                  'Модель по умолчанию',
            ),
          ),
        const PopupMenuDivider(),
        for (final effort in efforts)
          PopupMenuItem(
            value: 'effort:${effort['reasoningEffort']}',
            child: Text(
              'Глубина рассуждений · ${reasoningLabel(effort['reasoningEffort'] as String?)}',
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      selected?['displayName'] as String? ??
                          selected?['model'] as String? ??
                          controller.model ??
                          'Модель по умолчанию',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down_rounded, size: 14),
                ],
              ),
              Text(
                reasoningLabel(
                  controller.effort ??
                      selected?['defaultReasoningEffort'] as String?,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    controller.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }
}

class MessageTile extends StatelessWidget {
  const MessageTile({
    super.key,
    required this.item,
    required this.controller,
    required this.onError,
  });
  final ConversationItem item;
  final ConversationController controller;
  final void Function(Object) onError;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: item,
    builder: (context, _) {
      final colors = Theme.of(context).colorScheme;
      if (item.type == 'userMessage') {
        final replies = QuestionReply.fromContent(item.data['content']);
        final parts = <({String? text, Widget? image, String? path})>[];
        void addText(String text) => parts.add((text:text,image:null,path:null));
        void addImage(Widget image,[String? path]) => parts.add((text:null,image:image,path:path));
        final files = <JsonMap>[];
        final references = <JsonMap>[];
        for (final part in asMaps(item.data['content'])) {
          if (asMap(part['media']).isNotEmpty) {
            addImage(MediaPreview(controller:controller,media:asMap(part['media']),onError:onError));
            continue;
          }
          if (part['type'] == 'localImage' && part['path'] is String) {
            final path=part['path'] as String;
            addImage(ConversationImage(controller:controller,source:Uri.file(path, windows: RegExp(r'^[a-zA-Z]:').hasMatch(path)),
                name:path.replaceAll('\\','/').split('/').last, onError:onError),path);
            continue;
          }
          if (part['type'] == 'skill') {
            references.add(part);
            continue;
          }
          if (part['type'] != 'text') continue;
          final text = replies.isEmpty
              ? part['text'] as String? ?? ''
              : replies.map((reply) => reply.displayText).join('\n\n');
          if (replies.isNotEmpty) {
            addText(text);
            continue;
          }
          if (text.contains('<codexlink_files>')) {
            try {
              references.addAll(
                asMaps(
                  jsonDecode(
                    text
                        .split('<codexlink_files>')
                        .last
                        .split('</codexlink_files>')
                        .first,
                  ),
                ),
              );
            } on FormatException {
              addText(text);
            }
          } else if (text.contains('<codexlink_attachments>')) {
            final raw = text
                .split('<codexlink_attachments>')
                .last
                .split('</codexlink_attachments>')
                .first;
            try {
              for(final file in asMaps(jsonDecode(raw))) {
                files.add(file);
                if(file['isImage']==true) {
                  addImage(AttachmentPreview(controller:controller,
                    id:file['attachmentId'] as String,name:file['name'] as String));
                }
              }
            } on FormatException {
              addText(text);
            }
          } else {
            addText(text);
          }
        }
        final body=<Widget>[];
        final run=<Widget>[];
        final textRun=<String>[];
        void flushImages() {
          if(run.isEmpty)return;
          body.add(ImageRun(images:List.of(run)));
          run.clear();
        }
        void flushText() {
          if(textRun.isEmpty)return;
          body.add(SelectableText(textRun.join('\n\n'),style:const TextStyle(fontSize:15,height:1.6)));
          textRun.clear();
        }
        for(final part in parts) {
          if(part.image!=null) {
            if(part.path!=null && files.any((f)=>f['path']==part.path)) continue;
            flushText();run.add(part.image!);
          } else if(part.text?.trim().isNotEmpty==true) {
            flushImages();textRun.add(part.text!);
          }
        }
        flushText();flushImages();
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 720),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: colors.secondaryContainer.withValues(alpha: .55),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (references.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final reference in references)
                        if (reference['type'] != 'skill' && isInstallableApk(reference['path'] as String? ?? ''))
                          ApkCard(api: controller.api, uri: workspaceFileUri(controller, reference['path'] as String, download: true),
                              name: reference['name'] as String? ?? 'Приложение')
                        else
                        ActionChip(
                          avatar: Icon(
                            reference['type'] == 'skill'
                                ? Icons.auto_awesome_outlined
                                : Icons.description_outlined,
                            size: 14,
                          ),
                          label: Text(reference['name'] as String? ?? 'Файлы по ссылке'),
                          onPressed: reference['type'] == 'skill'
                              ? null
                              : () => openConversationLink(
                                  context,
                                  controller,
                                  reference['path'] as String,
                                  onError,
                                ),
                        ),
                    ],
                  ),
                ...body,
                if (files.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: files
                          .map(
                            (file) => isInstallableApk(file['name'] as String? ?? '')
                                ? ApkCard(api: controller.api, uri: controller.api.uri('/api/attachments/${file['attachmentId']}'),
                                    name: file['name'] as String)
                                : ActionChip(
                              avatar: const Icon(Icons.attach_file, size: 14),
                              label: Text(
                                file['name'] as String? ?? 'Вложение',
                                overflow: TextOverflow.ellipsis,
                              ),
                              onPressed: () async {
                                try {
                                  await openAttachment(context, controller, {
                                    'id': file['attachmentId'],
                                    'name': file['name'],
                                  });
                                } catch (error) {
                                  onError(error);
                                }
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ),
              ],
            ),
          ),
        );
      }
      if (item.type == 'codexlinkQuestion') {
        return NativeQuestionCard(controller: controller, approval: asMap(item.data['approval']));
      }
      if (item.type == 'agentMessage') {
        final questions = CodexQuestion.parse(item.data['questions'], asynchronous: true);
        if (questions.isNotEmpty) {
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (item.text.trim().isNotEmpty && !questions.any((q) => q.title.trim() == item.text.trim()))
              AssistantMarkdown(text:item.text, streaming:item.streaming, controller:controller, onError:onError),
            for (final q in questions)
              InlineQuestionCard(key:ValueKey(asyncQuestionId(item.id,q.id)), controller:controller,
                draft:controller.questionDraft(item.id,[q],individual:true), questions:[q]),
          ]);
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: AssistantMarkdown(
                text: item.text, streaming: item.streaming, controller: controller, onError: onError,
              ),
            ),
            IconButton(
              tooltip: 'Копировать ответ',
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: item.text)),
              icon: const Icon(Icons.copy_rounded, size: 14),
              visualDensity: VisualDensity.compact,
            ),
          ],
        );
      }
      if (item.type == 'imageGeneration' || item.type == 'imageView') {
        final media = asMap(item.data['media']);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (media.isNotEmpty)
              MediaPreview(
                controller: controller,
                media: media,
                onError: onError,
              )
            else if (item.data['mediaError'] != null ||
                item.data['failure'] != null)
              Text(
                (item.data['mediaError'] ??
                        asMap(item.data['failure'])['message'] ??
                        'Не удалось создать изображение')
                    .toString(),
              )
            else if (item.streaming || item.data['status'] == 'inProgress')
              const LinearProgressIndicator(minHeight: 2)
            else
              const Text('Изображение пока недоступно. Обновите чат.'),
          ],
        );
      }
      if (item.type == 'fileChange' || item.type == 'turnDiff') {
        final summary = item.type == 'turnDiff';
        final status = item.data['status'];
        return FileDiffCard(
          files: item.fileDiffs,
          changes: item,
          currentFiles: () => item.fileDiffs,
          title: summary
              ? (item.streaming ? 'Изменения за шаг · В работе' : 'Изменения за шаг')
              : status == 'failed'
              ? 'Не удалось изменить файл'
              : status == 'declined'
              ? 'Изменение файла отклонено'
              : 'Изменения файлов',
          running: item.streaming,
          isAggregate: summary && item.data['diff'] is String,
        );
      }
      if (item.type == 'reasoning') return const SizedBox.shrink();
      final title = chatActivityDisplay(item.type).title;
      final detail =
          item.data['command'] ??
          item.data['text'] ??
          item.data['tool'] ??
          item.data['query'] ??
          asMap(item.data['action'])['query'] ??
          asMap(item.data['action'])['url'] ??
          '';
      final rawOutput =
          item.data['aggregatedOutput'] ??
          item.data['changes'] ??
          item.data['result'] ??
          item.data['action'] ??
          item.data['text'] ??
          '';
      final textResult = item.type == 'mcpToolCall'
          ? asMaps(asMap(item.data['result'])['content'])
                .where((p) => p['type'] == 'text')
                .map((p) => p['text'] ?? '')
                .join('\n')
          : rawOutput;
      final results = <Object?>[
        if (item.data['arguments'] != null) item.data['arguments'],
        if (item.data['prompt'] != null) item.data['prompt'],
        if (textResult != '') textResult,
        if (item.type == 'mcpToolCall' &&
            asMap(item.data['result'])['structuredContent'] != null)
          asMap(item.data['result'])['structuredContent'],
        for (final part in asMaps(item.data['contentItems']))
          if (part['text'] is String) part['text'],
        if (item.data['agentsStates'] != null) item.data['agentsStates'],
        if (item.data['error'] != null) item.data['error'],
      ];
      final output = results
          .map(
            (value) => value is String
                ? value
                : const JsonEncoder.withIndent('  ').convert(value),
          )
          .join('\n\n');
      return Container(
        decoration: BoxDecoration(
          border: Border.all(
            color: colors.outlineVariant.withValues(alpha: .6),
          ),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            dense: true,
            leading: item.streaming
                ? const SizedBox(
                    width: 17,
                    height: 17,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                : Icon(
                    item.type == 'fileChange'
                        ? Icons.difference_outlined
                        : Icons.terminal_rounded,
                    size: 18,
                  ),
            title: Text(
              title,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            subtitle: detail.toString().isEmpty
                ? null
                : Text(
                    detail.toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                child: SelectableText(
                  output,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> showGoalEditor(
  BuildContext context,
  ConversationController controller,
  void Function(Object) onError,
) => showDialog<void>(
  context: context,
  builder: (_) => GoalDialog(controller: controller, onError: onError),
);

class GoalDialog extends StatefulWidget {
  const GoalDialog({
    super.key,
    required this.controller,
    required this.onError,
  });
  final ConversationController controller;
  final void Function(Object) onError;
  @override
  State<GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<GoalDialog> {
  late final _objective = TextEditingController(
    text: widget.controller.goal?['objective'] as String? ?? '',
  );
  late final _budget = TextEditingController(
    text: widget.controller.goal?['tokenBudget']?.toString() ?? '',
  );
  bool _saving = false;
  Future<void> _save() async {
    final budget = _budget.text.trim().isEmpty
        ? null
        : int.tryParse(_budget.text.trim());
    if (_objective.text.trim().isEmpty ||
        (_budget.text.trim().isNotEmpty && (budget == null || budget <= 0))) {
      widget.onError(const ApiError('Введите цель. Бюджет можно пропустить или указать целым положительным числом.'));
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.controller.setGoal(
        objective: _objective.text.trim(),
        status: widget.controller.goal == null ? 'active' : null,
        budget: budget,
        budgetSpecified: true,
      );
      if (mounted) Navigator.pop(context);
    } catch (error) {
      widget.onError(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.controller.goal == null ? 'Задать цель' : 'Изменить цель'),
    content: SizedBox(
      width: 430,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Помощник продолжит работу над целью. Оставьте бюджет пустым, чтобы снять ограничение.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 18),
            TextField(
              controller: _objective,
              minLines: 3,
              maxLines: 6,
              maxLength: 4000,
              decoration: const InputDecoration(labelText: 'Цель'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _budget,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Бюджет в токенах (необязательно)'),
            ),
            if (widget.controller.goal != null)
              const Padding(
                padding: EdgeInsets.only(top: 14),
                child: Text(
                  'Новая цель обнуляет счётчик расхода. При изменении только бюджета расход сохраняется.',
                  style: TextStyle(fontSize: 11),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      if (widget.controller.goal != null)
        TextButton(
          onPressed: _saving
              ? null
              : () async {
                  try {
                    await widget.controller.clearGoal();
                    if (context.mounted) Navigator.pop(context);
                  } catch (error) {
                    widget.onError(error);
                  }
                },
          child: const Text('Убрать цель'),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(
          _saving
              ? 'Сохранение…'
              : widget.controller.goal == null
              ? 'Начать работу'
              : 'Сохранить цель',
        ),
      ),
    ],
  );
  @override
  void dispose() {
    _objective.dispose();
    _budget.dispose();
    super.dispose();
  }
}

class ApprovalCard extends StatefulWidget {
  const ApprovalCard({
    super.key,
    required this.approval,
    required this.controller,
    required this.onError,
  });
  final JsonMap approval;
  final ConversationController controller;
  final void Function(Object) onError;
  @override
  State<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends State<ApprovalCard> {
  bool _busy = false;
  Future<void> _answer(JsonMap result) async {
    setState(() => _busy = true);
    try {
      await widget.controller.answer(widget.approval['id'] as String, result);
    } catch (error) {
      widget.onError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final method = widget.approval['method'] as String;
    final parameters = asMap(widget.approval['params']);
    final userInput = method == 'item/tool/requestUserInput';
    if (userInput) {
      return NativeQuestionCard(controller: widget.controller, approval: widget.approval);
    }
    final permissions = method == 'item/permissions/requestApproval';
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.tertiaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Требуется ваше разрешение', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SelectableText(
            (parameters['reason'] ??
                    parameters['command'] ??
                    (permissions
                        ? const JsonEncoder.withIndent('  ')
                              .convert(parameters['permissions'])
                        : 'Разрешить это действие?'))
                .toString(),
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: _busy
                    ? null
                    : () => _answer(
                        permissions
                            ? {
                                'permissions': parameters['permissions'],
                                'scope': 'turn',
                              }
                            : {'decision': 'accept'},
                      ),
                child: const Text('Разрешить один раз'),
              ),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _answer(
                        permissions
                            ? {'permissions': {}, 'scope': 'turn'}
                            : {'decision': 'decline'},
                      ),
                child: const Text('Отклонить'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
