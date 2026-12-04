import 'dart:io' show SocketException;
import 'project_groups.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../platform/transport.dart' as transport;
import 'api_client.dart';
import 'models.dart';
import 'chat_image_cache.dart';
import 'completion_badges.dart';
import '../platform/home_link.dart';
import 'conversation_controller.dart';
import 'task_notification_controller.dart';
import 'update_controller.dart';

enum ConnectionState {
  offline,
  connecting,
  syncing,
  connected,
  loginRequired,
  codexUnavailable,
}

class AppController extends ChangeNotifier {
  AppController({
    ApiClient? api,
    TaskNotificationController? notifications,
    ChatImageCache? imageCache,
    UpdateController? updates,
  }) : api = api ?? ApiClient(),
       notifications = notifications ?? TaskNotificationController() {
    this.updates = updates ?? UpdateController(api: this.api);
    this.updates.addListener(notifyListeners);
    this.notifications.onThreadViewed = (id) {
      if (completionBadges.viewed(id)) scheduleMicrotask(() { if (!_disposed) notifyListeners(); });
    };
    conversation = ConversationController(
      this.api,
      imageCache: imageCache,
      onError: reportError,
      onTurnFinished: () {
        unawaited(refreshUsage());
        unawaited(loadThreads());
      },
    );
  }
  final ApiClient api;
  final completionBadges = CompletionBadges();
  final TaskNotificationController notifications;
  late final UpdateController updates;
  late final ConversationController conversation;
  ConnectionState connection = ConnectionState.offline;
  bool authenticated = false;
  bool busy = false;
  bool dark = false;
  bool initialized = false;
  static const defaultAddress = 'http://127.0.0.1:47821';
  String address = defaultAddress;
  bool hasSavedComputer = false;
  ProjectGroups projectGroups = ProjectGroups([]);
  List<JsonMap> get projects => projectGroups.uniqueProjects;
  set projects(List<JsonMap> value) => projectGroups = ProjectGroups(value);

  Set<String> collapsedGroups = {};
  Future<void> toggleGroup(String key) async {
    if (!collapsedGroups.remove(key)) collapsedGroups.add(key);
    notifyListeners();
    final prefKey = 'collapsed_groups:${api.storageOrigin}';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(prefKey, collapsedGroups.toList());
  }

  int _projectsGeneration = 0;
  int _limitsRevision = 0;
  List<JsonMap> threads = [];
  List<JsonMap> models = [];
  JsonMap status = {};
  JsonMap accountUsage = {};
  String? threadCursor;
  bool archivedThreads = false;
  bool loadingThreads = false;
  String? threadListError;
  int _threadListGeneration = 0;
  int _threadEventRevision = 0;
  final Map<String, Map<String, (int, dynamic)>> _threadChanges = {};
  final Map<String, String> _threadActions = {};
  bool get threadActionsSupported => status['threadActions'] == true;
  bool threadActionBusy(String id) => _threadActions.containsKey(id);
  final ValueNotifier<String?> error = ValueNotifier(null);
  WebSocketChannel? _socket;
  Uri? _connectedEndpoint;
  Uri? get connectedEndpoint => _connectedEndpoint;
  StreamSubscription<dynamic>? _subscription;
  Timer? _retry;
  Timer? _heartbeat;
  DateTime? lastGatewayContact;
  SharedPreferences? _preferences;
  String get _contactKey => 'gateway_last_contact:${api.storageOrigin}';

  void _restoreContact(SharedPreferences preferences) {
    _preferences = preferences;
    final millis = preferences.getInt(_contactKey);
    lastGatewayContact = millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }

  void _recordContact() {
    final now = DateTime.now();
    lastGatewayContact = now;
    final prefs = _preferences;
    if (prefs != null && now.millisecondsSinceEpoch - (prefs.getInt(_contactKey) ?? 0) >= 60000) {
      unawaited(prefs.setInt(_contactKey, now.millisecondsSinceEpoch));
    }
  }
  int _retryCount = 0;
  int _connectionGeneration = 0;
  String? _epoch;
  int _sequence = 0;
  bool _syncing = false;
  String? openingThread;
  int _selectionRequest = 0;
  bool _disposed = false;
  bool _foreground = true;
  bool _usageLoading = false;
  Future<void>? _runtimeStartup;
  bool get startingRuntime => _runtimeStartup != null;
  int _accountGeneration = 0;
  bool _needsSession = false;
  final List<JsonMap> _buffer = [];
  int get maxFileBytes =>
      (status['maxFileBytes'] as num?)?.toInt() ?? 25 * 1024 * 1024;
  String get connectionLabel => switch (connection) {
    ConnectionState.offline => 'Нет связи',
    ConnectionState.connecting => startingRuntime ? 'Запуск помощника' : 'Подключение',
    ConnectionState.syncing => 'Восстановление чата',
    ConnectionState.connected => 'Подключено',
    ConnectionState.loginRequired => 'Требуется вход',
    ConnectionState.codexUnavailable => 'Помощник недоступен',
  };
  bool get usable => authenticated && connection == ConnectionState.connected;

  Future<void> initialize() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      dark = preferences.getBool('dark') ?? false;
      conversation.display.load(preferences);
      final token = await transport.loadToken();
      final saved = preferences.getString('server_address') ?? HomeLink.paired?.home.origin;
      hasSavedComputer = saved != null;
      address = saved ?? defaultAddress;
      api.configure(address, token);
      _restoreContact(preferences);
      if (token != null) {
        try { await api.chooseRoute(); await _loadSession(); }
        catch (error) {
          if (error is! SocketException && error is! http.ClientException && error is! TimeoutException) rethrow;
          authenticated = true;
          _needsSession = true;
          _disconnected();
        }
      }
    } catch (exception) {
      if (exception is ApiError && exception.status == 401) {
        connection = ConnectionState.loginRequired;
      } else {
        reportError(exception);
      }
    } finally {
      initialized = true;
      notifyListeners();
    }
  }

  Future<void> connectHomeHttps() async {
    if (api.homeLink != null) await api.chooseRoute();
    if (!(api.base.scheme == 'http' && const {'127.0.0.1', 'localhost', '::1'}.contains(api.base.host)) && api.base.scheme != 'https') {
      throw const ApiError('Получайте сертификат через сопряжённое подключение или доверенный HTTPS.');
    }
    final info = asMap(await api.request('GET', '/api/lan'));
    if (info['url'] is! String || info['certificate'] is! String) {
      throw const ApiError('Домашний HTTPS ещё не настроен на компьютере.');
    }
    final token = api.token;
    if (token == null) throw const ApiError('Сначала войдите в шлюз.');
    final next = HomeLink.from(info, api.storageOrigin);
    await next.select();
    final previous = HomeLink.paired;
    final previousAddress = api.base.origin;
    try {
      HomeLink.paired = next;
      api.configure(next.home.origin, token);
      await api.request('GET', '/api/status');
      await next.save();
    } catch (_) {
      HomeLink.paired = previous;
      api.configure(previousAddress, token);
      rethrow;
    }
    address=next.home.origin;
    final prefs=await SharedPreferences.getInstance();
    await prefs.setString('server_address',address);
    hasSavedComputer = true;
    await _configureNotifications();
    await connectEvents();
    notifyListeners();
  }

  Future<void> login(String server, String token) async {
    if (busy) return;
    if (token.trim().isEmpty) {
      reportError(const ApiError('Введите ключ доступа с компьютера.'));
      return;
    }
    busy = true;
    try {
      _needsSession = false;
      updates.reset();
      await notifications.clear();
      _stopConnection();
      _accountGeneration++;
      _threadListGeneration++;
      _threadChanges.clear();
      _threadActions.clear();
      archivedThreads = false;
      threadCursor = null;
      _epoch = null;
      _sequence = 0;
      _buffer.clear();
      _syncing = false;
      _selectionRequest++;
      openingThread = null;
      completionBadges.reset();
      conversation.reset();
      projects = [];
      threads = [];
      models = [];
      accountUsage = {};
      connection = ConnectionState.connecting;
      notifyListeners();
      if (api.token != null && (api.base.origin != server || api.token != token)) {
        await conversation.images.clearAccount();
      }
      api.configure(server, token);
      await api.chooseRoute();
      await api.login(token);
      address = api.base.origin;
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString('server_address', address);
      hasSavedComputer = true;
      _restoreContact(preferences);
      await _loadSession();
    } catch (exception) {
      if (!authenticated) api.configure(address, null);
      reportError(exception);
      if (connection != ConnectionState.loginRequired) connection = ConnectionState.offline;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> _loadSession() async {
    status = asMap(await api.request('GET', '/api/status'));
    conversation.queueSupported = status['queuedMessages'] == true;
    conversation.immediateInputSupported = status['immediateInput'] == true;
    final prefs = await SharedPreferences.getInstance();
    completionBadges.attach(prefs, conversation.images.scope);
    collapsedGroups = (prefs.getStringList('collapsed_groups:${api.storageOrigin}') ?? []).toSet();
    authenticated = true;
    unawaited(updates.check());
    await _configureNotifications();
    await ensureRuntime().catchError(reportError);
    if (status['codex'] == 'ready') {
      await loadProjects().catchError(reportError);
      models = asMaps(asMap(await api.request('GET', '/api/models'))['data']);
      await loadThreads();
      _reconcileImageCache();
      _syncCompletionBadges();
    }
    _needsSession = false;
    unawaited(refreshUsage());
    await connectEvents();
  }

  void _syncCompletionBadges() {
    if (authenticated && status['taskNotifications'] == true) {
      unawaited(completionBadges.sync(api, () => notifications.visibleThread, notifyListeners)
        .catchError((Object error) => debugPrint('CodexLink: completion journal unavailable (${error.runtimeType})')));
    }
  }

  Future<void>? _cacheReconciliation;
  void _reconcileImageCache() {
    _cacheReconciliation ??= _removeArchivedImages().catchError((Object error) {
      // The next successful reconnect retries this maintenance.
      debugPrint('CodexLink: image cache check failed (${error.runtimeType})');
    }).whenComplete(() => _cacheReconciliation = null);
  }

  Future<void> _removeArchivedImages() async {
    final account = _accountGeneration;
    final cache = conversation.images;
    final scope = cache.scope;
    final ids = (await cache.cachedThreads()).toList();
    for (var i = 0; i < ids.length; i += 100) {
      if (_disposed || account != _accountGeneration || !authenticated) return;
      final batch = ids.skip(i).take(100).toList();
      final archived = await api.request('POST','/api/threads/archive-status',body:{'threadIds':batch});
      if (_disposed || account != _accountGeneration || !authenticated) return;
      if (archived is List) {
        for (final id in archived.whereType<String>().where(batch.contains)) {
          if (_disposed || account != _accountGeneration || scope != cache.scope) return;
          await cache.clearThread(id);
        }
      }
    }
  }

  Future<void> ensureRuntime() {
    if (status['onDemandRuntime'] != true || status['codex'] == 'ready') {
      return Future.value();
    }
    return _runtimeStartup ??= _startRuntime();
  }

  Future<void> _startRuntime() async {
    final origin = api.base.origin;
    connection = ConnectionState.connecting;
    status['codex'] = 'starting';
    notifyListeners();
    try {
      final result = asMap(await api.request('POST', '/api/runtime/start'));
      if (_disposed || !authenticated || api.base.origin != origin) return;
      status.addAll(result);
      status['codexError'] = null;
      threadListError = null;
    } catch (exception) {
      if (!_disposed && authenticated && api.base.origin == origin) {
        status['codex'] = 'unavailable';
        status['codexError'] = exception.toString();
        connection = ConnectionState.codexUnavailable;
        threadListError = exception.toString();
      }
      rethrow;
    } finally {
      _runtimeStartup = null;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _configureNotifications() => notifications.configure(
    api.base,
    api.token,
    status['taskNotifications'] == true,
  );

  Future<void> loadThreads({bool more = false}) async {
    if (!authenticated || (more && (loadingThreads || threadCursor == null))) {
      return;
    }
    final generation = ++_threadListGeneration;
    final eventRevision = _threadEventRevision;
    loadingThreads = true;
    threadListError = null;
    notifyListeners();
    try {
      await ensureRuntime();
      final result = asMap(
        await api.request(
          'GET',
          '/api/threads',
          query: {
            if (more && threadCursor != null) 'cursor': threadCursor!,
            'archived': '$archivedThreads',
          },
        ),
      );
      if (generation != _threadListGeneration || !authenticated || _disposed) {
        return;
      }
      final data = asMaps(result['data']);
      for (final row in data) {
        final change = _threadChanges[row['id']];
        if (change != null) {
          for (final field in change.entries) {
            if (field.value.$1 > eventRevision) row[field.key] = field.value.$2;
          }
        }
      }
      data.removeWhere(
        (row) => row['archived'] != null && row['archived'] != archivedThreads,
      );
      if (more) {
        threads.addAll(
          data.where(
            (t) => !threads.any((existing) => existing['id'] == t['id']),
          ),
        );
      } else {
        threads = data;
      }
      threadCursor = result['nextCursor'] as String?;
    } catch (exception) {
      if (generation == _threadListGeneration) {
        threadListError = '$exception';
        reportError(exception);
      }
    } finally {
      if (generation == _threadListGeneration && !_disposed) {
        loadingThreads = false;
        notifyListeners();
      }
    }
  }

  Future<void> renameThread(String id, String value) async {
    if (!usable || status['threadRename'] != true || threadActionBusy(id)) {
      throw const ApiError('Переименование сейчас недоступно.');
    }
    final name = value.trim();
    if (name.isEmpty) throw const ApiError('Введите название чата.');
    final account = _accountGeneration;
    final start = _threadEventRevision;
    final operation = newRequestId();
    _threadActions[id] = operation;
    notifyListeners();
    try {
      await api.request('PUT', '/api/threads/${Uri.encodeComponent(id)}/name', body: {'name': name});
      if (_disposed || account != _accountGeneration || !authenticated) return;
      if ((_threadChanges[id]?['name']?.$1 ?? 0) <= start) {
        _patchThread(id, {'name': name});
        conversation.handleEvent('thread/name/updated', {'threadId': id, 'threadName': name});
      }
    } finally {
      if (!_disposed && _threadActions[id] == operation) {
        _threadActions.remove(id);
        notifyListeners();
      }
    }
  }

  Future<void> changeThreadLifecycle(String id, String action) async {
    if (!usable ||
        !threadActionsSupported ||
        !const {'archive', 'unarchive', 'close'}.contains(action)) {
      throw const ApiError('Операция недоступна. Обновите шлюз и дождитесь подключения.');
    }
    if (threadActionBusy(id)) return;
    if (conversation.threadId == id &&
        (conversation.sending ||
            conversation.uncertain ||
            conversation.permissionsBusy ||
            conversation.queueActionBusy)) {
      throw const ApiError('Дождитесь отправки и проверьте результат перед изменением чата.');
    }
    final generation = _accountGeneration;
    final requestId = newRequestId();
    final eventRevision = _threadEventRevision;
    _threadActions[id] = requestId;
    notifyListeners();
    try {
      final response = asMap(
        await api.request(
          'POST',
          '/api/threads/$id/$action',
          body: {'requestId': requestId},
        ),
      );
      if (_disposed || generation != _accountGeneration || !authenticated) {
        return;
      }
      if ((_threadChanges[id]?['closedByClient']?.$1 ?? 0) > eventRevision) {
        return;
      }
      _applyThreadLifecycle(
        id,
        action == 'unarchive'
            ? 'unarchived'
            : response['state'] as String? ?? action,
      );
    } catch (error) {
      if (_disposed || generation != _accountGeneration || !authenticated) {
        return;
      }
      // Reconcile an ambiguous response without replaying a lifecycle mutation.
      if (action != 'unarchive' &&
          (error is! ApiError ||
              error.status == null ||
              error.status! >= 500)) {
        try {
          final receipt = asMap(
            await api.request('GET', '/api/operations/$requestId'),
          );
          if (_disposed || generation != _accountGeneration || !authenticated) {
            return;
          }
          if (receipt['state'] == 'accepted') {
            if ((_threadChanges[id]?['closedByClient']?.$1 ?? 0) >
                eventRevision) {
              return;
            }
            _applyThreadLifecycle(
              id,
              asMap(receipt['result'])['state'] as String,
            );
            return;
          }
        } catch (_) {
          /* Preserve the original failure and keep the row. */
        }
      }
      rethrow;
    } finally {
      if (!_disposed &&
          generation == _accountGeneration &&
          _threadActions[id] == requestId) {
        _threadActions.remove(id);
        notifyListeners();
      }
    }
  }

  ChatStatus statusForThread(String id, {JsonMap? row, required bool archived}) {
    final current = conversation.threadId == id ? conversation : null;
    final status = asMap(row?['status'] ?? current?.thread['status']);
    final flags = status['activeFlags'];
    final active = status['type'] == 'active';
    final pending = row?['hasPendingQuestion'] ?? _threadChanges[id]?['hasPendingQuestion']?.$2;
    return ChatStatus(
      running: !archived && (current?.activeTurnId != null || (active && (row != null || current?.externalWriter == true))),
      busy: threadActionBusy(id),
      hasQuestion: !archived && (pending == true ||
          (active && flags is List && flags.contains('waitingOnUserInput')) ||
          (current != null && !current.loading && current.pendingQuestions.isNotEmpty)),
      unread: completionBadges.has(id),
      externalWriter: !archived && (row?['externalWriter'] == true || current?.externalWriter == true),
    );
  }

  void _patchThread(String id, JsonMap fields) {
    final changes = _threadChanges.putIfAbsent(id, () => {});
    final revision = ++_threadEventRevision;
    for (final field in fields.entries) {
      changes[field.key] = (revision, field.value);
    }
    if (_threadChanges.length > 1024) {
      _threadChanges.remove(_threadChanges.keys.first);
    }
    for (final row in threads.where((row) => row['id'] == id)) {
      row.addAll(fields);
    }
  }

  void _applyThreadLifecycle(String id, String state) {
    if (state == 'archived' || state == 'unarchived') {
      final archived = state == 'archived';
      if (archived) unawaited(conversation.images.clearThread(id).catchError(reportError));
      _patchThread(id, {
        'archived': archived,
        'externalWriter': false,
        'status': {'type': 'notLoaded'},
        'closePending': false,
        'closedByClient': archived,
      });
      if (archived != archivedThreads) {
        threads.removeWhere((t) => t['id'] == id);
      }
      conversation.detach(id, archived: archived);
    } else if (state == 'closing' || state == 'closed') {
      _patchThread(id, {
        'closePending': state == 'closing',
        'closedByClient': true,
        if (state == 'closed') 'status': {'type': 'notLoaded'},
      });
      conversation.detach(id);
    }
    notifyListeners();
  }

  Future<void> loadProjects() async {
    final generation = ++_projectsGeneration;
    final result = asMaps(await api.request('GET', '/api/projects'));
    if (_disposed || !authenticated || generation != _projectsGeneration) {
      return;
    }
    projects = result;
    notifyListeners();
  }

  Future<JsonMap> createProject(
    String name,
    String path,
    String requestId,
  ) async {
    final result = asMap(
      await api.request(
        'POST',
        '/api/projects',
        body: {'name': name, 'path': path, 'requestId': requestId},
      ),
    );
    final project = asMap(result['project']);
    projects = [...projectGroups.projects.where((p) => p['id'] != project['id']), project];
    notifyListeners();
    return project;
  }

  Future<JsonMap> directories({
    String? path,
    bool hidden = false,
    String search = '',
    int offset = 0,
  }) async => asMap(
    await api.request(
      'GET',
      '/api/directories',
      query: {
        'path': ?path,
        'hidden': '$hidden',
        'search': search,
        'offset': '$offset',
      },
    ),
  );

  Future<String> createDirectory(String parentPath, String name) async =>
      asMap(
            await api.request(
              'POST',
              '/api/directories',
              body: {'parentPath': parentPath, 'name': name},
            ),
          )['path']
          as String;

  Future<void> refreshChatList() async {
    await Future.wait([loadThreads(), loadProjects().catchError(reportError)]);
  }

  Future<void> showArchivedThreads(bool value) async {
    archivedThreads = value;
    threads = [];
    threadCursor = null;
    await loadThreads();
  }

  Future<void> selectThread(String id) async {
    final request = ++_selectionRequest;
    openingThread = id;
    _syncing = true;
    _buffer.clear();
    notifyListeners();
    try {
      await conversation.select(id, archived: archivedThreads);
      if (request != _selectionRequest || _disposed) return;
      _patchThread(id, {'externalWriter': conversation.externalWriter});
      for (final event in _buffer) {
        _dispatch(event);
      }
      _buffer.clear();
    } finally {
      if (request == _selectionRequest && !_disposed) {
        _syncing = false;
        openingThread = null;
        notifyListeners();
      }
    }
  }

  Future<void> createThread({String? project, String? path}) async {
    if (project == null && path == null) {
      throw const ApiError('Выберите проект или папку на компьютере.');
    }
    busy = true;
    notifyListeners();
    try {
      final response = asMap(
        await api.request(
          'POST',
          '/api/threads',
          body: {'projectId': ?project, 'path': ?path},
        ),
      );
      archivedThreads = false;
      await selectThread(asMap(response['thread'])['id'] as String);
      await loadThreads();
      final created = asMap(response['thread']);
      if (!threads.any((t) => t['id'] == created['id'])) {
        threads.insert(0, created);
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> connectEvents() async {
    if (_disposed || !authenticated || !_foreground) return;
    _stopConnection();
    final generation = _connectionGeneration;
    connection = ConnectionState.connecting;
    notifyListeners();
    try { await api.chooseRoute(); }
    catch (error) {
      if (_currentConnection(generation)) { _reportConnectionError(error); _disconnected(); }
      return;
    }
    if (!_currentConnection(generation)) return;
    final endpoint = api.activeEndpoint;
    final socket = api.events(_epoch, _sequence);
    _socket = socket;
    _subscription = socket.stream.listen(
      (raw) {
        if (!_currentConnection(generation)) return;
        _recordContact();
        try {
          _event(asMap(jsonDecode(raw as String)));
        } catch (exception) {
          reportError(exception);
        }
      },
      onError: (Object exception) {
        if (_currentConnection(generation)) _disconnected();
      },
      onDone: () {
        if (_currentConnection(generation)) _disconnected();
      },
    );
    try {
      await socket.ready.timeout(const Duration(seconds: 15));
      if (!_currentConnection(generation)) return;
      _connectedEndpoint = endpoint;
      _retryCount = 0;
      _recordContact();
      notifyListeners();
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(const Duration(seconds: 15), (timer) {
        if (!_currentConnection(generation)) return;
        if (DateTime.now().difference(lastGatewayContact!) >
            const Duration(seconds: 45)) {
          _disconnected();
          return;
        }
        socket.sink.add('{"type":"ping"}');
        final link = api.homeLink;
        if (link != null && link.active != link.home && timer.tick.isEven) {
          unawaited(_preferHome(link, generation));
        }
      });
    } catch (exception) {
      if (_currentConnection(generation)) _disconnected();
    }
  }

  Future<void> _preferHome(HomeLink link, int generation) async {
    try {
      await link.select();
      if (_currentConnection(generation) && link.active == link.home) {
        await connectEvents();
        await _configureNotifications();
      }
    } on SocketException {
      // The active socket has its own keepalive and reconnect handling.
    }
  }

  void _event(JsonMap event) {
    final method = event['method'] as String? ?? '';
    if (method == 'stream/pong') return;
    if (method == 'stream/resync') {
      _epoch = event['epoch'] as String?;
      _sequence = (event['seq'] as num?)?.toInt() ?? 0;
      _syncing = true;
      _buffer.clear();
      connection = ConnectionState.syncing;
      notifyListeners();
      return;
    }
    if (method == 'stream/replay') {
      _epoch = event['epoch'] as String?;
      return;
    }
    if (method == 'stream/ready') {
      _epoch = event['epoch'] as String?;
      _sequence = max(_sequence, (event['seq'] as num?)?.toInt() ?? 0);
      if (_syncing) {
        unawaited(_resync());
      } else {
        connection = status['codex'] == 'ready'
            ? ConnectionState.connected
            : ConnectionState.codexUnavailable;
        notifyListeners();
      }
      return;
    }
    final sequence = (event['seq'] as num?)?.toInt();
    if (sequence != null) {
      if (sequence <= _sequence) return;
      _sequence = sequence;
    }
    if (_syncing) {
      if (_buffer.length >= 2048) {
        _buffer.clear();
        unawaited(connectEvents());
        return;
      }
      _buffer.add(event);
    } else {
      _dispatch(event);
    }
  }

  Future<void> _resync() async {
    final generation = _connectionGeneration;
    try {
      final currentStatus = asMap(await api.request('GET', '/api/status'));
      if (!_currentConnection(generation)) return;
      status = currentStatus;
      conversation.queueSupported = status['queuedMessages'] == true;
      conversation.immediateInputSupported = status['immediateInput'] == true;
      unawaited(_configureNotifications());
      if (status['onDemandRuntime'] == true &&
          (status['codex'] == 'idle' || status['codex'] == 'starting')) {
        await ensureRuntime().catchError(reportError);
      }
      if (!_currentConnection(generation)) return;
      if (status['codex'] == 'ready') {
        await conversation.reload();
        await loadThreads();
        _reconcileImageCache();
      _syncCompletionBadges();
      }
      if (!_currentConnection(generation)) return;
      for (final event in _buffer) {
        _dispatch(event);
      }
      _buffer.clear();
      _syncing = false;
      connection = status['codex'] == 'ready'
          ? ConnectionState.connected
          : ConnectionState.codexUnavailable;
      notifyListeners();
    } catch (exception) {
      if (!_currentConnection(generation)) return;
      _reportConnectionError(exception);
      _disconnected();
    }
  }

  void _dispatch(JsonMap event) {
    final method = event['method'] as String? ?? '';
    final parameters = asMap(event['params']);
    if (method == 'settings/chatPermissions/updated') {
      _sharedPermissionRevision++;
      status = {...status, 'chatPermissions': parameters};
      notifyListeners();
    } else if (method == 'runtime/stopped') {
      status['codex'] = 'unavailable';
      connection = ConnectionState.codexUnavailable;
      conversation.runtimeStopped();
      notifyListeners();
    } else if (method == 'runtime/ready') {
      status['codex'] = 'ready';
      connection = ConnectionState.connected;
      unawaited(conversation.reload().catchError(reportError));
      unawaited(_refreshRuntimeLists().catchError(reportError));
      notifyListeners();
    } else if (method == 'project/changed') {
      unawaited(loadProjects().catchError(reportError));
    } else if (method == 'account/rateLimits/updated') {
      _limitsRevision++;
      accountUsage = {
        ...accountUsage,
        'rateLimits': parameters,
        'limitsUpdatedAt': DateTime.now().toUtc().toIso8601String(),
        'limitsError': null,
      };
      notifyListeners();
    } else if (method == 'account/updated') {
      _accountGeneration++;
      _threadActions.clear();
      _threadChanges.clear();
      accountUsage = {};
      unawaited(refreshUsage());
    }
    final id = parameters['threadId'] as String?;
    if (id != null) {
      if (method == 'thread/questions/changed' || method == 'thread/question/dismissed') {
        _patchThread(id, {'hasPendingQuestion': parameters['hasPendingQuestion'] == true});
        notifyListeners();
      } else if (method == 'thread/control/changed') {
        _patchThread(id, {'externalWriter': parameters['externalWriter'] == true});
        notifyListeners();
      } else if (method == 'thread/lifecycle/changed') {
        _applyThreadLifecycle(id, parameters['state'] as String? ?? '');
      } else if (method == 'thread/closed' ||
          method == 'thread/archived' ||
          method == 'thread/unarchived') {
        _applyThreadLifecycle(id, method.substring('thread/'.length));
      } else if (method == 'thread/status/changed' ||
          method == 'thread/name/updated' ||
          method == 'turn/started' ||
          method == 'turn/completed') {
        final fields = <String, dynamic>{};
        if (method == 'thread/status/changed') {
          fields['status'] = parameters['status'];
          if (asMap(parameters['status'])['type'] == 'notLoaded') {
            fields['closePending'] = false;
          }
        }
        if (method == 'thread/name/updated') {
          fields['name'] = parameters['threadName'] ?? parameters['name'];
        }
        if (method == 'turn/started') fields['status'] = {'type': 'active'};
        if (method == 'turn/completed') {
          fields['status'] = {'type':'idle'};
          final turn=asMap(parameters['turn']);
          final turnId=turn['id'];
          if(turnId is String) {
            completionBadges.record(id,turnId,turn['status'] as String? ?? '',
              visible:notifications.visibleThread);
          }
        }
        _patchThread(id, fields);
        notifyListeners();
      }
    }
    conversation.handleEvent(method, parameters);
  }

  Future<void> _refreshRuntimeLists() async {
    await loadProjects().catchError(reportError);
    final value = asMap(await api.request('GET', '/api/models'));
    if (!authenticated || _disposed) return;
    models = asMaps(value['data']);
    await loadThreads();
    await refreshUsage();
  }

  void _disconnected() {
    if (_disposed ||
        !authenticated ||
        connection == ConnectionState.loginRequired) {
      return;
    }
    _stopConnection();
    connection = ConnectionState.offline;
    notifyListeners();
    if (!_foreground) return;
    final generation = _connectionGeneration;
    final seconds = min(30, 1 << min(_retryCount++, 5));
    _retry = Timer(
      Duration(milliseconds: seconds * 1000 + Random().nextInt(500)),
      () async {
        if (!_currentConnection(generation)) return;
        connection = ConnectionState.connecting;
        notifyListeners();
        try {
          await api.chooseRoute();
          if (!_currentConnection(generation)) return;
          if (_needsSession) { await _loadSession(); return; }
          final currentStatus = asMap(await api.request('GET', '/api/status'));
          if (!_currentConnection(generation)) return;
          status = currentStatus;
          conversation.queueSupported = status['queuedMessages'] == true;
          conversation.immediateInputSupported =
              status['immediateInput'] == true;
          unawaited(_configureNotifications());
          await connectEvents();
        } catch (exception) {
          if (!_currentConnection(generation)) return;
          _reportConnectionError(exception);
          _disconnected();
        }
      },
    );
  }

  Future<void> foreground() async {
    _foreground = true;
    if (authenticated && status['codex'] == 'ready') _reconcileImageCache();
    notifications.foreground(true);
    if (!authenticated) return;
    unawaited(updates.check());
    // A sleeping app may miss events or outlive the replay buffer. Reconcile
    // the selected task with a fresh snapshot before allowing interaction.
    _epoch = null;
    _sequence = 0;
    if (_needsSession) {
      try { await api.chooseRoute(); await _loadSession(); }
      catch (error) { _reportConnectionError(error); _disconnected(); }
      return;
    }
    await connectEvents();
    unawaited(refreshUsage());
  }

  void background() {
    if (!_foreground || _disposed) return;
    _foreground = false;
    notifications.foreground(false);
    _stopConnection();
    if (authenticated) connection = ConnectionState.offline;
    notifyListeners();
  }

  bool _currentConnection(int generation) =>
      !_disposed &&
      authenticated &&
      _foreground &&
      generation == _connectionGeneration;

  void _stopConnection() {
    // Cancelling a timer does not cancel HTTP work already started by it.
    // Invalidate that work before closing the old socket or scheduling retry.
    _connectionGeneration++;
    final contact = lastGatewayContact;
    if (_connectedEndpoint != null && contact != null && _preferences != null) {
      unawaited(_preferences!.setInt(_contactKey, contact.millisecondsSinceEpoch));
    }
    _connectedEndpoint = null;
    _retry?.cancel();
    _retry = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_socket?.sink.close());
    _socket = null;
    if (_syncing) {
      _epoch = null;
      _sequence = 0;
    }
    _syncing = false;
    _buffer.clear();
  }

  void _reportConnectionError(Object exception) {
    if (exception is SocketException || exception is TimeoutException ||
        exception is http.ClientException ||
        exception is WebSocketChannelException) {
      // Offline/reconnecting state already describes a temporary transport
      // failure. Keep automatic retries from producing repeated snackbars.
      debugPrint('CodexLink connection interrupted: $exception');
      return;
    }
    reportError(exception);
  }

  Future<void> refreshUsage({bool force = false}) async {
    if (!authenticated ||
        _usageLoading ||
        (status['onDemandRuntime'] == true && status['codex'] != 'ready')) {
      return;
    }
    _usageLoading = true;
    final accountGeneration = _accountGeneration;
    final limitsRevision = _limitsRevision;
    try {
      final origin = api.base.origin;
      final result = asMap(
        await api.request(
          'GET',
          '/api/account/usage',
          query: {'refresh': '$force'},
        ),
      );
      if (!authenticated ||
          origin != api.base.origin ||
          _disposed ||
          accountGeneration != _accountGeneration) {
        return;
      }
      accountUsage = {
        ...result,
        if (limitsRevision != _limitsRevision) ...{
          'rateLimits': accountUsage['rateLimits'],
          'limitsUpdatedAt': accountUsage['limitsUpdatedAt'],
          'limitsError': accountUsage['limitsError'],
        },
      };
      notifyListeners();
    } catch (exception) {
      if (!authenticated ||
          _disposed ||
          accountGeneration != _accountGeneration) {
        return;
      }
      accountUsage = {...accountUsage, 'error': exception.toString()};
      notifyListeners();
    } finally {
      _usageLoading = false;
      if (!_disposed &&
          authenticated &&
          accountGeneration != _accountGeneration) {
        unawaited(refreshUsage(force: true));
      }
    }
  }

  int _sharedPermissionRevision = 0;
  JsonMap get sharedPermissions => asMap(status['chatPermissions']);

  Future<List<JsonMap>> sharedPermissionOptions() async {
    final account = _accountGeneration;
    final revision = _sharedPermissionRevision;
    final result = asMap(await api.request('GET', '/api/settings/permissions'));
    if (_disposed || account != _accountGeneration || !authenticated) return [];
    if (revision == _sharedPermissionRevision) {
      status = {...status, 'chatPermissions': asMap(result['current'])};
      notifyListeners();
    }
    return asMaps(result['options']);
  }

  Future<void> saveSharedPermissions(String preset) async {
    final account = _accountGeneration;
    final revision = _sharedPermissionRevision;
    final result = asMap(await api.request('PUT', '/api/settings/permissions', body: {'preset': preset}));
    if (_disposed || account != _accountGeneration || !authenticated || revision != _sharedPermissionRevision) return;
    status = {...status, 'chatPermissions': result};
    notifyListeners();
  }

  Future<void> toggleTheme() async {
    dark = !dark;
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('dark', dark);
  }

  Future<void> logout() async {
    _needsSession = false;
    updates.reset();
    _threadActions.clear();
    _threadChanges.clear();
    await notifications.clear();
    await transport.saveToken(null);
    await conversation.images.clearAccount();
    api.token = null;
    authenticated = false;
    _threadListGeneration++;
    _accountGeneration++;
    _selectionRequest++;
    openingThread = null;
    completionBadges.reset();
    conversation.reset();
    projects = [];
    threads = [];
    models = [];
    accountUsage = {};
    _epoch = null;
    _sequence = 0;
    _buffer.clear();
    _syncing = false;
    _stopConnection();
    connection = ConnectionState.loginRequired;
    notifyListeners();
  }

  Future<void> importHomeLink(HomeLink link) async {
    await link.select();
    await transport.saveToken(null);
    await link.save();
    api.configure(link.home.origin, null);
    address = link.home.origin;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_address', address);
    hasSavedComputer = true;
    _restoreContact(prefs);
    notifyListeners();
  }

  Future<void> forgetComputer() async {
    final contactKey = _contactKey;
    await logout();
    final prefs = await SharedPreferences.getInstance();
    await HomeLink.forget();
    await prefs.remove('server_address');
    await prefs.remove(contactKey);
    api.configure(defaultAddress, null);
    address = defaultAddress;
    lastGatewayContact = null;
    hasSavedComputer = false;
    notifyListeners();
  }

  void reportError(Object exception) {
    error.value = exception.toString();
    if (exception is ApiError && exception.status == 401) {
      connection = ConnectionState.loginRequired;
      authenticated = false;
      updates.reset();
      unawaited(notifications.clear());
      _stopConnection();
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    completionBadges.reset();
    _stopConnection();
    notifications.dispose();
    updates.removeListener(notifyListeners);
    updates.dispose();
    conversation.dispose();
    error.dispose();
    api.close();
    super.dispose();
  }
}
