import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import '../platform/home_link.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/app_controller.dart' as app;
import '../data/models.dart';
import 'conversation_screen.dart';
import 'gateway_connection_button.dart';
import 'project_group_header.dart';
import 'settings_screen.dart';
import 'project_appearance_dialog.dart';
import 'usage_panels.dart';
import 'workspace_picker.dart';
import 'task_notifications.dart';
import 'thread_list_tile.dart';
import 'update_dialog.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.controller});
  final app.AppController controller;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  bool _showConversation = false;
  MaterialPageRoute<void>? _conversationRoute;
  final _transitions = <String, AnimationController>{};
  static const _foldDuration = Duration(milliseconds: 220);
  final _threadScroll = ScrollController();
  bool _updatesOpen = false;
  app.AppController get controller => widget.controller;
  @override
  void initState() {
    super.initState();
    controller.error.addListener(_showError);
    controller.notifications.openedThread.addListener(_openNotification);
    controller.updates.notice.addListener(_showUpdateNotice);
    _showUpdateNotice();
    _threadScroll.addListener(_loadMoreThreads);
  }

  void _settings() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SettingsScreen(controller: controller),
    ));
  }

  Future<void> _showUpdates() async {
    if (_updatesOpen) return;
    _updatesOpen = true;
    try {
      await showUpdateDialog(context, controller.updates);
    } finally {
      _updatesOpen = false;
    }
  }

  void _showUpdateNotice() {
    final message = controller.updates.notice.value;
    if (!mounted || message == null || _updatesOpen) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !controller.authenticated || _updatesOpen) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 8),
          showCloseIcon: true,
          action: SnackBarAction(label: 'Посмотреть', onPressed: _showUpdates),
        ),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _openNotification() {
    if (!mounted || controller.notifications.openedThread.value == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final thread = controller.notifications.openedThread.value;
      if (!mounted || !controller.usable || thread == null) return;
      controller.notifications.openedThread.value = null;
      Navigator.of(context)
          .popUntil((route) => route == _conversationRoute || route.isFirst);
      unawaited(_select(thread));
    });
    // A system notification can be clicked while the page is already focused.
    // Post-frame callbacks alone do not request a new frame in an idle UI.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _toggleGroup(String key) async {
    final opening = controller.collapsedGroups.contains(key);
    if (MediaQuery.disableAnimationsOf(context)) {
      await _perform(() => controller.toggleGroup(key));
      return;
    }
    final animation = _transitions.putIfAbsent(key, () => AnimationController(
      vsync: this, duration: _foldDuration, value: opening ? 0 : 1,
    ));
    final motion = opening ? animation.forward() : animation.reverse();
    setState(() {});
    unawaited(_perform(() => controller.toggleGroup(key)));
    try {
      await motion.orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted) return;
    setState(() => _transitions.remove(key));
    animation.dispose();
  }

  void _loadMoreThreads() {
    if (!mounted ||
        !_threadScroll.hasClients ||
        controller.loadingThreads ||
        controller.threadCursor == null ||
        controller.threadListError != null) {
      return;
    }
    if (_threadScroll.position.extentAfter < 280) {
      unawaited(controller.loadThreads(more: true));
    }
  }

  void _showError() {
    final message = controller.error.value;
    if (!mounted || message == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 6),
          showCloseIcon: true,
        ),
      );
      controller.error.value = null;
    });
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      controller.reportError(error);
    }
  }

  Future<void> _select(String id) async {
    _enterConversation();
    await _perform(() => controller.selectThread(id));
  }

  void _enterConversation() {
    if (defaultTargetPlatform != TargetPlatform.android) {
      setState(() => _showConversation = true);
      return;
    }
    if (MediaQuery.sizeOf(context).width >= 960 || _conversationRoute != null) {
      return;
    }
    // A real route gives Android the previous page for predictive back. Keep
    // dialogs and the Diff reader on this same Navigator so back closes the top.
    final route = MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/conversation'),
      builder: (pageContext) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Scaffold(
          key: const ValueKey('android-conversation-page'),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  ConversationScreen(
                    appController: controller,
                    onBack: () => Navigator.of(pageContext).maybePop(),
                    onCreate: _create,
                  ),
                  _notificationToasts(constraints),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    _conversationRoute = route;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (_conversationRoute == route) _conversationRoute = null;
      }),
    );
  }

  Future<void> _create({bool goal = false}) async {
    final target = await showWorkspacePicker(context, controller);
    if (target == null || !mounted) return;
    try {
      await controller.createThread(
        project: target.projectId,
        path: target.path,
      );
      if (!mounted) return;
      _enterConversation();
      if (goal && controller.conversation.threadId != null) {
        controller.conversation.setGoalMode(true);
      }
    } catch (error) {
      controller.reportError(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadMoreThreads());
    if (controller.notifications.openedThread.value != null) {
      _openNotification();
    }
    if (!controller.initialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!controller.authenticated) {
      if (_conversationRoute != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !controller.authenticated) {
            Navigator.of(context).popUntil((route) => route.isFirst);
          }
        });
      }
      return ConnectionPage(controller: controller);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 960;
        return PopScope(
          canPop: wide || !_showConversation,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop && !wide && _showConversation) {
              setState(() => _showConversation = false);
            }
          },
          child: Scaffold(
            body: SafeArea(
              child: Stack(
                children: [
                  Row(
                    children: [
                      if (wide || !_showConversation)
                        SizedBox(
                          width: wide ? 288 : constraints.maxWidth,
                          child: _sidebar(context, compact: !wide),
                        ),
                      if (wide) const VerticalDivider(width: 1),
                      if (wide || _showConversation)
                        Expanded(
                          child: ConversationScreen(
                            appController: controller,
                            onBack: wide
                                ? null
                                : () =>
                                      setState(() => _showConversation = false),
                            onCreate: _create,
                          ),
                        ),
                    ],
                  ),
                  _notificationToasts(constraints),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _notificationToasts(BoxConstraints constraints) => Positioned(
    top: 12,
    right: 12,
    width: (constraints.maxWidth - 24).clamp(0, 360).toDouble(),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (constraints.maxHeight - 24).clamp(0, double.infinity),
      ),
      child: SingleChildScrollView(
        child: TaskNotificationToasts(controller: controller.notifications),
      ),
    ),
  );

  Widget _sidebar(BuildContext context, {required bool compact}) {
    final entries = controller.projectGroups.entries(controller.threads, controller.collapsedGroups.difference(_transitions.keys.toSet()));
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        children: [
          if (compact)
            _mobileHeader(context)
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 12, 18),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: colors.primary,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.terminal_rounded,
                      color: colors.onPrimary,
                      size: 23,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'CodexLink',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.6,
                      ),
                    ),
                  ),
                  GatewayConnectionButton(controller: controller),
                  WeeklyUsage(controller: controller),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: controller.busy || !controller.usable
                      ? null
                      : _create,
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Создать чат'),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: controller.busy || !controller.usable
                      ? null
                      : () => _create(goal: true),
                  icon: const Icon(Icons.flag_outlined),
                  label: const Text('Новая цель'),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 10, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      controller.archivedThreads ? 'Архив чатов' : 'Чаты компьютера',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: controller.archivedThreads ? 'Активные чаты' : 'Открыть архив',
                    onPressed: () => _perform(
                      () => controller.showArchivedThreads(
                        !controller.archivedThreads,
                      ),
                    ),
                    icon: Icon(
                      controller.archivedThreads
                          ? Icons.inbox_outlined
                          : Icons.archive_outlined,
                      size: 19,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Обновить список',
                    onPressed: () => _perform(controller.refreshChatList),
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                  ),
                ],
              ),
            ),
          ],
          if (controller.loadingThreads)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: RefreshIndicator(
              onRefresh: controller.refreshChatList,
              child: controller.threads.isEmpty
                  ? CustomScrollView(
                      key: const ValueKey('thread-list'),
                      controller: _threadScroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                controller.startingRuntime
                                    ? 'Запуск службы на компьютере…'
                                    : controller.loadingThreads
                                    ? 'Чтение чатов компьютера…'
                                    : controller.threadListError ??
                                          'Чаты не найдены',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      key: const ValueKey('thread-list'),
                      controller: _threadScroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      itemCount:
                          entries.length +
                          (controller.threadCursor == null ? 0 : 1),
                      itemBuilder: (context, index) {
                        if (index == entries.length) {
                          if (controller.threadListError != null) {
                            return TextButton.icon(
                              onPressed: () =>
                                  controller.loadThreads(more: true),
                              icon: const Icon(Icons.refresh),
                              label: const Text('Не удалось загрузить. Повторить'),
                            );
                          }
                          return Padding(
                            padding: const EdgeInsets.all(16),
                            child: Center(
                              child: controller.loadingThreads
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const SizedBox(height: 20),
                            ),
                          );
                        }
                        final entry = entries[index];
                        final thread = entry.thread;
                        final group = entry.group;
                        final project = controller.projectGroups.projectFor(group);
                        final rail = projectRailColor(project, colors);
                        if (thread == null) {
                          return Padding(
                            padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
                            child: ProjectGroupHeader(
                            key: ValueKey('group-${group.key}'), name: group.name,
                            project: project, api: controller.api, color: rail,
                            expanded: !controller.collapsedGroups.contains(group.key),
                            onTap: () => _toggleGroup(group.key),
                            onEdit: project == null ? null : () async {
                              final changed = await editProjectAppearance(context, controller.api, project);
                              if (changed == true && mounted) await _perform(controller.loadProjects);
                            },
                          ));
                        }
                        final title = threadTitle(thread);
                        final status = asMap(thread['status']);
                        final active = status['type'] == 'active';
                        final flags = status['activeFlags'];
                        final id = thread['id'] as String;
                        final anim = _transitions[group.key];
                        return SizeTransition(
                          key: ValueKey('thread-row-$id'),
                          sizeFactor: anim?.drive(CurveTween(curve: Curves.easeInOutCubic))
                              ?? kAlwaysCompleteAnimation,
                          alignment: Alignment.topCenter,
                          child: IgnorePointer(ignoring: controller.collapsedGroups.contains(group.key),
                            child: ProjectRail(color: rail, child: Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: ThreadListTile(
                            id: id,
                            title: title,
                            running: active,
                            unread: controller.completionBadges.has(id),
                            externalWriter: thread['externalWriter'] == true,
                            closing: thread['closePending'] == true,
                            hasQuestion: !controller.archivedThreads && (thread['hasPendingQuestion'] == true ||
                                (active && flags is List && flags.contains('waitingOnUserInput')) ||
                                (controller.conversation.threadId == id && !controller.conversation.loading &&
                                    controller.conversation.pendingQuestions.isNotEmpty)),
                            archived: controller.archivedThreads,
                            busy: controller.threadActionBusy(id),
                            onOpen: () => _select(id),
                            onRename: controller.usable && controller.status['threadRename'] == true
                                ? (name) => controller.renameThread(id, name) : null,
                            onArchive:
                                controller.usable &&
                                    controller.threadActionsSupported
                                ? () => _perform(
                                    () => controller.changeThreadLifecycle(
                                      id,
                                      controller.archivedThreads
                                          ? 'unarchive'
                                          : 'archive',
                                    ),
                                  )
                                : null,
                            onClose:
                                controller.usable &&
                                    controller.threadActionsSupported
                                ? () => _perform(
                                    () => controller.changeThreadLifecycle(
                                      id,
                                      'close',
                                    ),
                                  )
                                : null,
                          ),
                        ))));
                      },
                    ),
            ),
          ),
          if (!compact) const Divider(height: 1),
          if (!compact) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 12, 10),
              child: Row(
                children: [
                  const Spacer(),
                  IconButton(
                    tooltip: controller.dark ? 'Светлая тема' : 'Тёмная тема',
                    onPressed: controller.toggleTheme,
                    icon: Icon(
                      controller.dark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                    ),
                  ),
                  IconButton(tooltip: 'Настройки', onPressed: _settings,
                      icon: const Icon(Icons.settings_outlined, size: 18)),
                  IconButton(
                    tooltip: 'Проверить обновления',
                    onPressed: _showUpdates,
                    icon: Badge(
                      isLabelVisible: controller.updates.hasUpdate,
                      child: const Icon(
                        Icons.system_update_alt_rounded,
                        size: 18,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Уведомления о задачах',
                    onPressed: () => showTaskNotificationSettings(
                      context,
                      controller.notifications,
                    ),
                    icon: const Icon(Icons.notifications_outlined, size: 18),
                  ),
                  IconButton(
                    tooltip: 'Отключиться',
                    onPressed: () => _perform(controller.logout),
                    icon: const Icon(Icons.logout_rounded, size: 18),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mobileHeader(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  controller.archivedThreads ? 'Архив чатов' : 'CodexLink',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton.filledTonal(
                tooltip: 'Создать чат',
                onPressed: controller.busy || !controller.usable
                    ? null
                    : _create,
                icon: const Icon(Icons.add_rounded),
              ),
              PopupMenuButton<String>(
                tooltip: 'Действия с чатами',
                onSelected: (value) {
                  switch (value) {
                    case 'goal':
                      _create(goal: true);
                    case 'archive':
                      _perform(
                        () => controller.showArchivedThreads(
                          !controller.archivedThreads,
                        ),
                      );
                    case 'refresh':
                      _perform(controller.refreshChatList);
                    case 'theme':
                      controller.toggleTheme();
                    case 'notifications':
                      showTaskNotificationSettings(
                        context,
                        controller.notifications,
                      );
                    case 'settings':
                      _settings();
                    case 'updates':
                      _showUpdates();
                    case 'logout':
                      _perform(controller.logout);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'goal',
                    enabled: !controller.busy && controller.usable,
                    child: const Text('Новая цель'),
                  ),
                  PopupMenuItem(
                    value: 'archive',
                    child: Text(
                      controller.archivedThreads ? 'Активные чаты' : 'Открыть архив',
                    ),
                  ),
                  const PopupMenuItem(value: 'settings', child: Text('Настройки')),
                  const PopupMenuItem(value: 'refresh', child: Text('Обновить список')),
                  PopupMenuItem(
                    value: 'theme',
                    child: Text(controller.dark ? 'Светлая тема' : 'Тёмная тема'),
                  ),
                  const PopupMenuItem(
                    value: 'notifications',
                    child: Text('Уведомления о задачах'),
                  ),
                  const PopupMenuItem(value: 'logout', child: Text('Отключиться')),
                  PopupMenuItem(
                    value: 'updates',
                    child: Text(
                      controller.updates.hasUpdate ? 'Проверить обновления · доступно обновление' : 'Проверить обновления',
                    ),
                  ),
                ],
              ),
              GatewayConnectionButton(controller: controller),
              WeeklyUsage(controller: controller),
            ],
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    controller.updates.notice.removeListener(_showUpdateNotice);
    for (final anim in _transitions.values) { anim.dispose(); }
    _threadScroll.dispose();
    controller.error.removeListener(_showError);
    controller.notifications.openedThread.removeListener(_openNotification);
    super.dispose();
  }
}

class ConnectionPage extends StatefulWidget {
  const ConnectionPage({super.key, required this.controller});
  final app.AppController controller;
  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

class _ConnectionPageState extends State<ConnectionPage> {
  late final TextEditingController _address = TextEditingController(
    text: widget.controller.address,
  );
  final _token = TextEditingController();
  bool _visible = false;
  bool _editingAddress = false;
  bool _changingProfile = false;

  Future<void> _pairFile() async {
    setState(() => _changingProfile = true);
    try {
      final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['json'],
          dialogTitle: 'Файл подключения с компьютера');
      if (picked.isEmpty || !mounted) return;
      final size = await picked.first.length();
      if (size == null || size < 1 || size > 32768) throw const ApiError('Выберите codexlink-pairing.json с компьютера.');
      final fields = asMap(jsonDecode(utf8.decode(await picked.first.readAsBytes())));
      if (!mounted) return;
      await widget.controller.importHomeLink(HomeLink.from(fields, Uri.parse(fields['url'] as String).origin));
      if (!mounted) return;
      _address.text = widget.controller.address;
      _token.clear();
      _editingAddress = false;
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _changingProfile = false);
    }
  }

  Future<void> _forget() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Забыть компьютер?'),
        content: const Text('Телефон удалит сохранённый адрес и сертификат. Для защищённого подключения снова понадобится файл сопряжения с ПК.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Забыть')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _changingProfile = true);
    try {
      await widget.controller.forgetComputer();
      if (!mounted) return;
      _token.clear();
      _address.text = widget.controller.address;
      _editingAddress = false;
      _visible = false;
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _changingProfile = false);
    }
  }

  void _keyHelp() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Где взять ключ на компьютере'),
      content: const SelectableText(
        'Откройте access-token.txt в папке данных шлюза и введите ключ на телефоне. '
        'Путь к папке задан в CODEXLINK_DATA.\n\n'
        r'Для установки с ярлыком CodexLink в Windows вставьте в адресную строку Проводника:'
        '\n' r'%LOCALAPPDATA%\SylvieShare\CodexLink\state',
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final saved = widget.controller.hasSavedComputer && !_editingAddress;
    final busy = widget.controller.busy || _changingProfile;
    void submit() {
      if (!busy) widget.controller.login(saved ? widget.controller.address : _address.text, _token.text.trim());
    }
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Icon(
                      Icons.terminal_rounded,
                      size: 36,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(height: 30),
                  Text(
                    saved ? 'Домашний ПК' : 'Подключение к компьютеру',
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1.2,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    saved ? 'Введите ключ доступа, чтобы снова открыть чаты.' : 'Откройте чаты компьютера и продолжайте работу с телефона.',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 16,
                      height: 1.7,
                    ),
                  ),
                  const SizedBox(height: 36),
                  if (saved) SelectableText(widget.controller.address),
                  if (!saved) TextField(
                    enabled: !busy,
                    controller: _address,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Адрес шлюза',
                      prefixIcon: Icon(Icons.dns_outlined),
                    ),
                  ),
                  if (!saved) TextButton.icon(onPressed:busy ? null : _pairFile,icon:const Icon(Icons.verified_user_outlined),label:const Text('Выбрать файл подключения HTTPS')),
                  const SizedBox(height: 16),
                  TextField(
                    enabled: !busy,
                    controller: _token,
                    obscureText: !_visible,
                    autocorrect: false,
                    enableSuggestions: false,
                    onSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      labelText: 'Ключ доступа',
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        tooltip: _visible ? 'Скрыть ключ' : 'Показать ключ',
                        onPressed: () => setState(() => _visible = !_visible),
                        icon: Icon(
                          _visible
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: busy ? null : submit,
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                      ),
                      child: widget.controller.busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(saved ? 'Войти снова' : 'Подключиться'),
                    ),
                  ),
                  TextButton(onPressed: _keyHelp, child: const Text('Где взять ключ на компьютере')),
                  if (widget.controller.hasSavedComputer) ...[
                    TextButton(
                      onPressed: busy ? null : () => setState(() {
                        _editingAddress = !_editingAddress;
                        _address.text = widget.controller.address;
                        _token.clear();
                      }),
                      child: Text(saved ? 'Другой компьютер' : 'Вернуться к сохранённому ПК'),
                    ),
                    TextButton(onPressed: busy ? null : _forget, child: const Text('Забыть компьютер')),
                  ],
                  const SizedBox(height: 20),
                  TextButton.icon(
                    onPressed: () =>
                        showUpdateDialog(context, widget.controller.updates),
                    icon: const Icon(Icons.system_update_alt_rounded),
                    label: const Text('Проверить обновления'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _address.dispose();
    _token.dispose();
    super.dispose();
  }
}
