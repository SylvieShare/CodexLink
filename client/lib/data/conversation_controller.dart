import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/transport.dart' as transport;
import 'api_client.dart';
import 'chat_display_preferences.dart';
import 'chat_image_cache.dart';
import 'models.dart';
import 'questions.dart';

// Withdrawn uploads already live on the gateway; there is no local file to
// read or upload again. Keep their metadata in the existing composer model.
final class _UploadedFile extends PlatformFile {
  _UploadedFile(this.name, this.size, String id)
    : uri = Uri(scheme: 'codexlink-attachment', path: id);
  @override
  final String name;
  final int size;
  @override
  final Uri uri;
  @override
  get xFile => throw StateError('Вложение уже загружено на сервер.');
  @override
  int lengthSync() => size;
  @override
  Future<int> length() async => size;
  @override
  Future<Uint8List> readAsBytes() => throw StateError('Вложение уже загружено на сервер.');
  @override
  Stream<Uint8List> readAsByteStream() => throw StateError('Вложение уже загружено на сервер.');
}

class AttachmentUpload extends ChangeNotifier {
  AttachmentUpload(this.file, this.size, this.threadId);
  final PlatformFile file;
  final int size;
  final String threadId;
  JsonMap? uploaded;
  double progress = 0;
  String? error;
  bool running = false;
  bool removed = false;
  Completer<void> cancellation = Completer<void>();
  void changed() => notifyListeners();
  void cancel() {
    if (!cancellation.isCompleted) cancellation.complete();
  }
}

String newRequestId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class ConversationController extends ChangeNotifier {
  ConversationController(
    this.api, {
    required this.onError,
    required this.onTurnFinished,
    ChatImageCache? imageCache,
  }) : images = imageCache ?? ChatImageCache(api);
  final display = ChatDisplayPreferences();
  final ChatImageCache images;
  final ApiClient api;
  final void Function(Object) onError;
  final void Function() onTurnFinished;
  String? threadId;
  JsonMap thread = {};
  String? activeTurnId;
  String? model;
  String? effort;
  String? serviceTier;
  bool serviceTierKnown = false;
  bool speedBusy = false;
  bool get fastMode =>
      serviceTierKnown && (serviceTier == 'priority' || serviceTier == 'fast');
  bool get canChangeSpeed =>
      threadId != null &&
      serviceTierKnown &&
      canControl &&
      !archived &&
      !detached &&
      !loading &&
      !sending &&
      !uncertain &&
      !permissionsBusy &&
      !speedBusy;
  JsonMap? goal;
  JsonMap permissions = {};
  bool permissionsBusy = false;
  int _permissionEventVersion = 0;
  TokenUsage usage = const TokenUsage(null, null, null, null, null, null, null);
  final List<ConversationItem> items = [];
  final Map<String, ConversationItem> _byId = {};
  final Map<String, String> _turnDiffs = {};
  List<JsonMap> approvals = [];
  final Map<String, QuestionDraft> _questionDrafts = {};
  final Set<String> _answeredQuestionIds = {};
  final _replyItems = <String, String>{};
  final _dismissedQuestionIds = <String>{};
  final pendingQuestionReminders = <String, String>{};
  bool questionDismissalSupported = false;
  bool dismissingQuestion = false;
  List<JsonMap> files = [];
  bool queueSupported = false;
  bool immediateInputSupported = false;
  List<JsonMap> acceptedSteers = [];
  List<JsonMap> queuedInputs = [];
  JsonMap? pendingQueueAction;
  bool queueActionBusy = false;
  String? queueError;
  int _queueRevision = 0;
  Timer? _queueTimer;
  String draft = '';
  bool goalMode = false;
  String? _pendingGoalObjective;
  List<JsonMap> references = [];
  String? activity;
  final List<(String, JsonMap)> _duringReload = [];
  int _reloadBytes = 0;
  bool _reloadOverflow = false;
  bool canControl = true;
  bool archived = false;
  bool detached = false;
  bool externalWriter = false;
  bool _checkingControl = false;

  Future<void> retryControl() async {
    final id = threadId;
    if (id == null || canControl || archived || detached || loading || _checkingControl) return;
    _checkingControl = true;
    final generation = _generation;
    try {
      if (!externalWriter) {
        await reload();
        return;
      }
      final state = asMap(await api.request('GET', '/api/threads/$id/control'));
      if (_disposed || generation != _generation || threadId != id) return;
      if (state['externalWriter'] != true) {
        await reload();
      } else if (state['updatedAt'] != null && state['updatedAt'] != thread['updatedAt']) {
        final history = await _latestHistory(id, generation);
        if (history == null || _disposed || generation != _generation || threadId != id) return;
        _applyLatest(history);
        thread = {...thread, 'updatedAt': state['updatedAt']};
        notifyListeners();
      }
    } finally { _checkingControl = false; }
  }

  String? controlReason;
  bool loading = false;
  bool sending = false;
  bool loadingOlder = false;
  String? olderError;
  bool uncertain = false;
  String? itemsCursor;
  String? pendingRequestId;
  JsonMap? _pendingBody;
  String? _pendingPath;
  String? _pendingThread;
  final Map<String, List<AttachmentUpload>> _uploads = {};
  final Set<ConversationItem> _dirty = {};
  Timer? _flushTimer;
  Timer? _draftTimer;
  int _generation = 0;
  // History refreshes must not invalidate an in-flight submission. Only a
  // session reset (logout/login) makes its response belong to an old session.
  int _sessionGeneration = 0;
  int _selectionRequest = 0;
  bool _disposed = false;
  final ValueNotifier<int> streamRevision = ValueNotifier(0);
  List<AttachmentUpload> get uploads => _uploads[threadId] ?? const [];
  bool get hasUnreadyFiles => uploads.any((file) => file.uploaded == null);
  bool get canSend =>
      canControl &&
      !sending &&
      !permissionsBusy &&
      !speedBusy &&
      !loading &&
      !uncertain &&
      !hasUnreadyFiles &&
      (goalMode
          ? draft.trim().isNotEmpty
          : draft.trim().isNotEmpty ||
                uploads.isNotEmpty ||
                references.isNotEmpty);
  String get title => threadTitle(thread);
  String get permissionLabel => permissions['label'] as String? ?? 'Права неизвестны';
  bool get canChangePermissions =>
      canControl &&
      !archived &&
      !loading &&
      !sending &&
      !uncertain &&
      !permissionsBusy &&
      !speedBusy &&
      activeTurnId == null &&
      goal?['status'] != 'active';

  Future<List<JsonMap>> loadPermissionOptions() async {
    final id = threadId;
    if (id == null || !canChangePermissions) return [];
    permissionsBusy = true;
    final permissionVersion = _permissionEventVersion;
    final session = _sessionGeneration;
    notifyListeners();
    try {
      final result = asMap(
        await api.request('GET', '/api/threads/$id/permissions'),
      );
      if (_disposed || session != _sessionGeneration || id != threadId) {
        return [];
      }
      if (_permissionEventVersion == permissionVersion) {
        permissions = asMap(result['current']);
      }
      return asMaps(result['options']);
    } finally {
      if (!_disposed && session == _sessionGeneration && id == threadId) {
        permissionsBusy = false;
        notifyListeners();
      }
    }
  }

  Future<void> setFastMode(bool enabled) async {
    final id = threadId;
    if (id == null || !canChangeSpeed) return;
    final session = _sessionGeneration;
    final settingsVersion = _permissionEventVersion;
    speedBusy = true;
    notifyListeners();
    try {
      final result = asMap(
        await api.request(
          'PUT',
          '/api/threads/$id/speed',
          body: {'mode': enabled ? 'fast' : 'standard'},
        ),
      );
      if (!_disposed &&
          session == _sessionGeneration &&
          id == threadId &&
          settingsVersion == _permissionEventVersion) {
        serviceTierKnown = result['serviceTierKnown'] == true;
        serviceTier = result['serviceTier'] as String?;
      }
    } catch (error) {
      if (!_disposed && session == _sessionGeneration && id == threadId) {
        if (settingsVersion == _permissionEventVersion &&
            (error is! ApiError ||
                error.code == 'speed_unconfirmed' ||
                error.status == null)) {
          serviceTierKnown = false;
        }
        rethrow;
      }
    } finally {
      if (!_disposed && session == _sessionGeneration && id == threadId) {
        speedBusy = false;
        notifyListeners();
      }
    }
  }

  Future<void> setPermissionPreset(String preset, String expectedThread) async {
    if (expectedThread != threadId || !canChangePermissions) {
      throw const ApiError('Состояние чата изменилось. Завершите текущий шаг и приостановите цель перед сменой прав.');
    }
    permissionsBusy = true;
    final permissionVersion = _permissionEventVersion;
    final session = _sessionGeneration;
    notifyListeners();
    try {
      final result = asMap(
        await api.request(
          'PUT',
          '/api/threads/$expectedThread/permissions',
          body: {'preset': preset},
        ),
      );
      if (!_disposed &&
          session == _sessionGeneration &&
          threadId == expectedThread &&
          _permissionEventVersion == permissionVersion) {
        permissions = result;
      }
    } finally {
      if (!_disposed &&
          session == _sessionGeneration &&
          threadId == expectedThread) {
        permissionsBusy = false;
        notifyListeners();
      }
    }
  }

  String _draftKey(String id) => 'draft:${api.storageOrigin}:$id';
  void setGoalMode(bool value) {
    if (sending || uncertain || !canControl) return;
    goalMode = value;
    notifyListeners();
  }

  void setDraft(String text) {
    draft = text;
    _draftTimer?.cancel();
    final id = threadId;
    if (id != null) {
      _draftTimer = Timer(const Duration(milliseconds: 500), () async {
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString(_draftKey(id), text);
      });
    }
  }

  Future<void> select(String id, {bool archived = false}) async {
    if (sending ||
        uncertain ||
        dismissingQuestion ||
        permissionsBusy ||
        speedBusy ||
        queueActionBusy) {
      throw const ApiError('Дождитесь отправки и проверьте результат перед переходом в другой чат.');
    }
    final request = ++_selectionRequest;
    final previousKey = threadId == null ? null : _draftKey(threadId!);
    final previousDraft = draft;
    _draftTimer?.cancel();
    final preferences = await SharedPreferences.getInstance();
    if (!archived) {
      unawaited(images.prepare(id).catchError((Object error) {
      debugPrint('CodexLink: preview geometry not available (${error.runtimeType})');
    }));
    }
    if (_disposed || request != _selectionRequest) return;
    if (previousKey != null) await preferences.setString(previousKey, previousDraft);
    if (_disposed || request != _selectionRequest) return;
    threadId = id;
    serviceTier = null;
    serviceTierKnown = false;
    acceptedSteers = asMaps(
      jsonDecode(
        preferences.getString('${_draftKey(id)}:accepted-steers') ?? '[]',
      ),
    );
    queuedInputs = [];
    queueError = null;
    _queueRevision++;
    final pendingQueue = preferences.getString('${_draftKey(id)}:queue-action');
    pendingQueueAction = pendingQueue == null
        ? null
        : asMap(jsonDecode(pendingQueue));
    _answeredQuestionIds.clear();
    _replyItems.clear();
    _dismissedQuestionIds.clear();
    pendingQuestionReminders.clear();
    questionDismissalSupported = false;
    dismissingQuestion = false;
    goalMode = false;
    this.archived = archived;
    detached = false;
    canControl = !archived;
    externalWriter = false;
    controlReason = null;
    draft = preferences.getString(_draftKey(id)) ?? '';
    final savedReferences = preferences.getString(
      '${_draftKey(id)}:references',
    );
    references = savedReferences == null
        ? []
        : asMaps(jsonDecode(savedReferences));
    activity = null;
    _duringReload.clear();
    _clearItems();
    thread = {};
    activeTurnId = null;
    goal = null;
    permissions = {};
    usage = const TokenUsage(null, null, null, null, null, null, null);
    approvals = [];
    files = [];
    itemsCursor = null;
    loadingOlder = false;
    olderError = null;
    await reload(reopen: true);
  }

  Future<void> reload({bool reopen = false}) async {
    final id = threadId;
    if (id == null || (detached && !reopen)) return;
    final generation = ++_generation;
    loadingOlder = false;
    olderError = null;
    _duringReload.clear();
    _reloadBytes = 0;
    _reloadOverflow = false;
    loading = true;
    notifyListeners();
    try {
      final snapshot = asMap(
        await api.request(
          'GET',
          '/api/threads/$id',
          query: {'archived': '$archived', if (reopen) 'reopen': 'true'},
        ),
      );
      final history = await _latestHistory(id, generation);
      if (history == null || _disposed || generation != _generation) return;
      final target = asMap(await api.request('GET', '/api/threads/$id/goal'));
      if (generation != _generation || id != threadId) return;
      thread = asMap(snapshot['thread']);
      canControl = snapshot['canControl'] != false;
      externalWriter = snapshot['externalWriter'] == true;
      controlReason = snapshot['controlReason'] as String?;
      archived = snapshot['archived'] == true;
      detached = snapshot['closed'] == true;
      model = thread['model'] as String?;
      effort = thread['reasoningEffort'] as String?;
      activeTurnId = snapshot['activeTurnId'] as String?;
      usage = TokenUsage.fromJson(asMap(snapshot['usage']));
      goal = target['goal'] == null ? null : asMap(target['goal']);
      permissions = asMap(snapshot['permissions']);
      serviceTier = snapshot['serviceTier'] as String?;
      serviceTierKnown = snapshot['serviceTierKnown'] == true;
      approvals = asMaps(snapshot['approvals']);
      questionDismissalSupported = snapshot['dismissedQuestionIds'] is List;
      _dismissedQuestionIds.addAll((snapshot['dismissedQuestionIds'] as List? ?? []).whereType<String>().map(_questionId));
      pendingQuestionReminders.clear();
      for (final entry in asMaps(snapshot['pendingQuestionReminders'])) {
        if (entry['id'] case final String id) {
          pendingQuestionReminders[_questionId(id)] = entry['preview'] as String? ?? 'Вопрос из истории чата';
        }
      }
      files = asMaps(snapshot['attachments']);
      _applyLatest(history);
      for (final approval in approvals) { _insertQuestionItem(approval); }
      if (queueSupported) await refreshQueue();
    } finally {
      if (generation == _generation) {
        loading = false;
        final buffered = List.of(_duringReload);
        _duringReload.clear();
        for (final event in buffered) {
          handleEvent(event.$1, event.$2);
        }
        if (_reloadOverflow) {
          canControl = false;
          controlReason = 'Во время синхронизации накопилось слишком много событий. Повторите синхронизацию.';
          onError(ApiError(controlReason!));
        }
        notifyListeners();
      }
    }
  }

  void detach(String id, {bool archived = false}) {
    if (threadId != id) return;
    externalWriter = false;
    _generation++;
    _queueRevision++;
    _queueTimer?.cancel();
    detached = true;
    this.archived = archived;
    canControl = false;
    activeTurnId = null;
    activity = null;
    approvals = [];
    loading = false;
    controlReason = archived ? 'Чат в архиве. Восстановите его, чтобы продолжить.' : 'Чат закрыт или закрывается. Откройте его снова, чтобы продолжить.';
    notifyListeners();
  }

  Future<void> unarchive() async {
    final id = threadId;
    if (id == null) return;
    await api.request('POST', '/api/threads/$id/unarchive');
    archived = false;
    detached = false;
    await reload(reopen: true);
  }

  bool _hasHistoryPage = false;

  Future<({List<JsonMap> entries, String? cursor})?> _latestHistory(String id, int generation) async {
    final entries = <JsonMap>[];
    final cursors = <String>{};
    String? cursor;
    do {
      final result = asMap(await api.request('GET', '/api/threads/$id/items', query: {'cursor': ?cursor}));
      if (_disposed || generation != _generation || threadId != id) return null;
      final batch = asMaps(result['data']);
      entries.addAll(batch);
      cursor = result['nextCursor'] as String?;
      if (!_hasHistoryPage || _byId.isEmpty || batch.any((row) => _byId.containsKey(asMap(row['item'])['id']))) break;
    } while (cursor != null && cursors.add(cursor));
    return (entries: entries, cursor: cursor);
  }

  void _applyLatest(({List<JsonMap> entries, String? cursor}) page) {
    // Refreshing the tail must preserve how far the reader has paged back.
    if (!_hasHistoryPage || _byId.isEmpty) itemsCursor = page.cursor;
    _mergeHistory(page.entries, prepend: false);
    _hasHistoryPage = true;
  }

  Future<void> loadOlder() async {
    if (threadId == null || itemsCursor == null || loadingOlder || loading) {
      return;
    }
    final id = threadId!;
    final generation = _generation;
    final cursor = itemsCursor!;
    loadingOlder = true;
    olderError = null;
    notifyListeners();
    try {
      final result = asMap(
        await api.request(
          'GET',
          '/api/threads/$id/items',
          query: {'cursor': cursor},
        ),
      );
      if (threadId != id || generation != _generation) return;
      _mergeHistory(asMaps(result['data']), prepend: true);
      final next = result['nextCursor'] as String?;
      itemsCursor = next == cursor ? null : next;
    } catch (error) {
      if (threadId == id && generation == _generation) {
        olderError = '$error';
        onError(error);
      }
    } finally {
      if (threadId == id && generation == _generation) {
        loadingOlder = false;
        notifyListeners();
      }
    }
  }

  void _mergeHistory(List<JsonMap> entries, {required bool prepend}) {
    final added = <ConversationItem>[];
    for (final entry in entries.reversed) {
      final item = asMap(entry['item']);
      _consumeAcceptedSteer(item);
      _readQuestionReplies(item);
      final id = item['id'] as String?;
      if (id == null) continue;
      final existing = _byId[id];
      if (existing != null) {
        // History was requested before the latest live event. Never replace a
        // completed/longer live message with an older snapshot of that item.
        if (existing.text.length >= (item['text'] as String? ?? '').length &&
            existing.text.isNotEmpty) {
          if (item['questions'] is List && existing.data['questions'] == null) {
            existing.data['questions'] = item['questions'];
          }
          continue;
        }
        existing.replace(item, isStreaming: false);
      } else {
        final value = ConversationItem(
          id,
          entry['turnId'] as String? ?? '',
          item,
          streaming: false,
        );
        _byId[id] = value;
        added.add(value);
      }
    }
    if (prepend) {
      items.insertAll(0, added);
    } else {
      items.addAll(added);
    }
    final turns = added
        .where((item) => item.type == 'fileChange')
        .map((item) => item.turnId)
        .toSet();
    for (final turn in turns) {
      _updateDiffSummary(turn);
    }
  }

  void _updateDiffSummary(String turnId) {
    final changes = items
        .where(
          (item) =>
              item.turnId == turnId &&
              item.type == 'fileChange' &&
              item.data['status'] != 'failed' &&
              item.data['status'] != 'declined',
        )
        .expand((item) => asMaps(item.data['changes']))
        .toList();
    if (changes.isEmpty && !_turnDiffs.containsKey(turnId)) return;
    final id = 'codexlink-diff:$turnId';
    final data = <String, dynamic>{
      'id': id,
      'type': 'turnDiff',
      'changes': changes,
      if (_turnDiffs.containsKey(turnId)) 'diff': _turnDiffs[turnId],
    };
    final summary = _byId[id] ?? ConversationItem(id, turnId, data);
    summary.replace(data, isStreaming: activeTurnId == turnId);
    _byId[id] = summary;
    items.remove(summary);
    final last = items.lastIndexWhere((item) => item.turnId == turnId);
    items.insert(last < 0 ? items.length : last + 1, summary);
  }

  void handleEvent(String method, JsonMap parameters) {
    if (detached) return;
    if (loading &&
        (parameters['threadId'] == threadId ||
            method.startsWith('approval/'))) {
      if (_reloadOverflow) return;
      _reloadBytes += jsonEncode(parameters).length * 2;
      if (_duringReload.length >= 2048 || _reloadBytes > 8 * 1024 * 1024) {
        _duringReload.clear();
        _reloadOverflow = true;
        return;
      }
      _duringReload.add((method, parameters));
      return;
    }
    if (method == 'approval/resolved') {
      pendingQuestionReminders.remove('native:${parameters['id']}');
      approvals.removeWhere((a) => a['id'] == parameters['id']);
      notifyListeners();
      return;
    }
    if (method == 'approval/requested') {
      if (asMap(parameters['params'])['threadId'] == threadId) {
        approvals.removeWhere((a) => a['id'] == parameters['id']);
        approvals.add(parameters);
        _insertQuestionItem(parameters);
        notifyListeners();
      }
      return;
    }
    if (parameters['threadId'] != threadId) return;
    switch (method) {
      case 'thread/question/dismissed':
      case 'thread/question/resolved':
        if (parameters['questionId'] case final String raw) {
          _closeQuestion(_questionId(raw), manual: method == 'thread/question/dismissed');
          notifyListeners();
        }
      case 'thread/name/updated':
        thread = {...thread, 'name': parameters['threadName'] ?? parameters['name']};
        notifyListeners();
      case 'thread/queue/changed':
        _queueTimer?.cancel();
        _queueTimer = Timer(const Duration(milliseconds: 80), refreshQueue);
      case 'turn/started':
        activeTurnId = asMap(parameters['turn'])['id'] as String?;
        activity = 'Обработка';
        notifyListeners();
      case 'turn/completed':
        final turn = asMap(parameters['turn']);
        if (activeTurnId == turn['id']) activeTurnId = null;
        activity = null;
        for (final item in items.where(
          (item) => item.turnId == turn['id'] && item.streaming,
        )) {
          item.streaming = false;
          item.flush();
        }
        _updateDiffSummary(turn['id'] as String? ?? '');
        final failure = asMap(turn['error']);
        if (failure['message'] != null) {
          onError(ApiError(failure['message'] as String));
        }
        notifyListeners();
        onTurnFinished();
      case 'item/started':
      case 'item/completed':
        final data = asMap(parameters['item']);
        _consumeAcceptedSteer(data);
        _readQuestionReplies(data);
        final id = data['id'] as String?;
        if (id == null) break;
        if (method == 'item/started') {
          activity = switch (data['type']) {
            'agentMessage' => data['phase'] == 'commentary' ? 'Сообщает о ходе работы' : 'Пишет ответ',
            'commandExecution' => 'Выполняет команду',
            'fileChange' => 'Изменяет файлы',
            'mcpToolCall' => 'Вызывает инструмент',
            'imageGeneration' => 'Создаёт изображение',
            'webSearch' => 'Ищет',
            'reasoning' => 'Обдумывает ответ',
            _ => 'Обработка',
          };
        } else if (activeTurnId != null) {
          activity = 'Продолжает работу';
        }
        final existing = _byId[id];
        if (existing != null) {
          if (method == 'item/completed') {
            existing.replace(data, isStreaming: false);
          }
        } else {
          final value = ConversationItem(
            id,
            parameters['turnId'] as String? ?? '',
            data,
            streaming: method == 'item/started',
          );
          _byId[id] = value;
          items.add(value);
          notifyListeners();
        }
        streamRevision.value++;
        if (data['type'] == 'fileChange' && method == 'item/completed') {
          _updateDiffSummary(parameters['turnId'] as String? ?? '');
        }
        notifyListeners();
      case 'item/agentMessage/delta':
      case 'item/commandExecution/outputDelta':
        final id = parameters['itemId'] as String?;
        if (id == null) break;
        var item = _byId[id];
        if (item == null) {
          item = ConversationItem(id, parameters['turnId'] as String? ?? '', {
            'id': id,
            'type': method.contains('agentMessage')
                ? 'agentMessage'
                : 'commandExecution',
          }, streaming: true);
          _byId[id] = item;
          items.add(item);
          notifyListeners();
        }
        final field = method.contains('agentMessage')
            ? 'text'
            : 'aggregatedOutput';
        final delta = parameters['delta'] as String? ?? '';
        final offset = parameters['clientOffset'] as int?;
        final currentLength = item.fieldLength(field);
        if (offset == null || offset >= currentLength) {
          item.append(field, delta);
        } else if (offset + delta.length > currentLength) {
          item.append(field, delta.substring(currentLength - offset));
        }
        _dirty.add(item);
        _flushTimer ??= Timer(const Duration(milliseconds: 40), () {
          for (final value in _dirty) {
            value.flush();
          }
          _dirty.clear();
          _flushTimer = null;
          streamRevision.value++;
        });
      case 'thread/tokenUsage/updated':
        usage = TokenUsage.fromJson(asMap(parameters['tokenUsage']));
        notifyListeners();
      case 'thread/goal/updated':
        goal = asMap(parameters['goal']);
        notifyListeners();
      case 'thread/settings/updated':
        _permissionEventVersion++;
        permissions = asMap(parameters['permissions']);
        final settings = asMap(parameters['threadSettings']);
        if (settings.containsKey('serviceTier')) {
          serviceTier = settings['serviceTier'] as String?;
          serviceTierKnown = true;
        }
        notifyListeners();
      case 'thread/goal/cleared':
        goal = null;
        notifyListeners();
      case 'turn/diff/updated':
        final turnId = parameters['turnId'] as String?;
        if (turnId != null && parameters['diff'] is String) {
          _turnDiffs[turnId] = parameters['diff'] as String;
          _updateDiffSummary(turnId);
        }
        notifyListeners();
    }
  }

  Future<void> pickFiles(int maxFileBytes) async {
    final picked = await FilePicker.pickFiles(dialogTitle: 'Прикрепить файлы к сообщению');
    await addFiles(picked, maxFileBytes);
  }

  Future<void> addFiles(List<PlatformFile> picked, int maxFileBytes) async {
    final id = threadId;
    if (id == null || sending || uncertain) {
      for (final file in picked) {
        transport.releaseFile(file);
      }
      return;
    }
    for (final file in picked) {
      final size = await file.length();
      if (size == null || size <= 0 || size > maxFileBytes) {
        onError(ApiError('${file.name} Файл пуст или превышает ограничение по размеру.'));
        transport.releaseFile(file);
        continue;
      }
      final list = _uploads.putIfAbsent(id, () => []);
      if (list.length >= 10 ||
          list.fold<int>(0, (sum, f) => sum + f.size) + size >
              100 * 1024 * 1024) {
        onError(const ApiError('На одно сообщение допускается до 10 вложений общим размером до 100 МиБ.'));
        transport.releaseFile(file);
        continue;
      }
      final upload = AttachmentUpload(file, size, id);
      list.add(upload);
      notifyListeners();
      unawaited(uploadAttachment(upload));
    }
  }

  Future<void> uploadAttachment(AttachmentUpload file) async {
    if (file.running || file.removed || _disposed) return;
    final origin = api.base.origin;
    file.running = true;
    file.error = null;
    file.progress = 0;
    file.cancellation = Completer<void>();
    file.changed();
    try {
      final response = await transport.uploadFile(
        file: file.file,
        size: file.size,
        uri: api.uri('/api/attachments', {'threadId': file.threadId}),
        token: api.token,
        progress: (progress) {
          file.progress = progress;
          file.changed();
        },
        cancel: file.cancellation.future,
      );
      file.uploaded = asMap(ApiClient.decode(response));
      file.progress = 1;
      if (file.removed && !_disposed && origin == api.base.origin) {
        await api.request('DELETE', '/api/attachments/${file.uploaded!['id']}');
      }
    } catch (error) {
      file.error = error.toString();
    } finally {
      file.running = false;
      file.changed();
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> removeUpload(AttachmentUpload file) async {
    file.removed = true;
    file.cancel();
    transport.releaseFile(file.file);
    _uploads[file.threadId]?.remove(file);
    if (file.uploaded?['id'] case final String id) {
      try {
        await api.request('DELETE', '/api/attachments/$id');
      } catch (error) {
        onError(error);
      }
    }
    notifyListeners();
  }

  Future<bool> send({bool queue = false}) async {
    if (!canSend || threadId == null) return false;
    if (queue && (!queueSupported || goalMode)) return false;
    if (goalMode) return _sendGoal();
    final id = threadId!;
    final session = _sessionGeneration;
    final requestId = newRequestId();
    final body = <String, dynamic>{
      'requestId': requestId,
      'text': draft,
      'attachmentIds': uploads.map((f) => f.uploaded!['id']).toList(),
      'references': List<JsonMap>.of(references),
      if (activeTurnId == null && model != null) 'model': model,
      if (activeTurnId == null && effort != null) 'effort': effort,
    };
    final path = queue
        ? '/api/threads/$id/queue'
        : immediateInputSupported
        ? '/api/threads/$id/input/immediate'
        : activeTurnId == null
        ? '/api/threads/$id/turns'
        : '/api/threads/$id/turns/$activeTurnId/steer';
    pendingRequestId = requestId;
    _pendingBody = body;
    _pendingPath = path;
    _pendingThread = id;
    sending = true;
    notifyListeners();
    try {
      final result = asMap(await api.request('POST', path, body: body));
      if (_disposed || session != _sessionGeneration || threadId != id) {
        return true;
      }
      await _rememberAcceptedSteer(result);
      await _accepted(id);
      return true;
    } catch (error) {
      if (_disposed || session != _sessionGeneration || threadId != id) {
        return false;
      }
      // Transport failures and RPC timeouts leave acceptance unknown. Never auto-resend.
      uncertain =
          error is! ApiError ||
          error.status == null ||
          error.status! >= 500 ||
          error.status! < 400 ||
          error.status == 408;
      if (!uncertain) {
        pendingRequestId = null;
        _pendingBody = null;
        _pendingPath = null;
      }
      onError(error);
      return false;
    } finally {
      if (!_disposed && session == _sessionGeneration) {
        sending = false;
        notifyListeners();
      }
    }
  }

  Future<bool> _sendGoal() async {
    // Native Goal accepts an objective, not a turn's skill/image inputs. Keep
    // those selections intact instead of silently dropping them from a goal.
    if (uploads.isNotEmpty || references.isNotEmpty) {
      onError(const ApiError('Для постановки цели нужен текст. Сначала отправьте или уберите вложения и ссылки.'));
      return false;
    }
    final id = threadId!;
    final text = draft;
    final objective = text.trim();
    if (objective.length > 4000) {
      onError(const ApiError('Максимальная длина цели — 4,000 символов. Текст сохранён.'));
      return false;
    }
    sending = true;
    _pendingGoalObjective = objective;
    notifyListeners();
    try {
      await setGoal(objective: objective, status: 'active');
      await _acceptedGoal(id, objective);
      return true;
    } catch (error) {
      uncertain =
          error is! ApiError ||
          error.status == null ||
          error.status! >= 500 ||
          error.status == 408;
      if (!uncertain) _pendingGoalObjective = null;
      onError(error);
      return false;
    } finally {
      sending = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _acceptedGoal(String id, String objective) async {
    if (_disposed || threadId != id) return;
    if (draft.trim() == objective) {
      draft = '';
      goalMode = false;
    }
    _pendingGoalObjective = null;
    uncertain = false;
    _draftTimer?.cancel();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_draftKey(id), draft);
    if (!_disposed) notifyListeners();
  }

  Future<void> _accepted(String id) async {
    final sent = _pendingBody;
    if (draft == sent?['text']) draft = '';
    final sentReferences = asMaps(sent?['references']);
    references.removeWhere(
      (r) => sentReferences.any(
        (s) => s['type'] == r['type'] && s['path'] == r['path'],
      ),
    );
    await _saveReferences();
    _draftTimer?.cancel();
    uncertain = false;
    pendingRequestId = null;
    _pendingBody = null;
    _pendingPath = null;
    final sentFiles = (sent?['attachmentIds'] as List?) ?? const [];
    _uploads[id]?.removeWhere((file) {
      if (!sentFiles.contains(file.uploaded?['id'])) return false;
      transport.releaseFile(file.file);
      return true;
    });
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_draftKey(id), draft);
    notifyListeners();
    if (queueSupported) unawaited(refreshQueue());
  }

  Future<void> reconcile() async {
    if (_pendingGoalObjective case final String objective) {
      final result = asMap(
        await api.request('GET', '/api/threads/$threadId/goal'),
      );
      goal = result['goal'] == null ? null : asMap(result['goal']);
      if (goal?['objective'] == objective) {
        await _acceptedGoal(threadId!, objective);
      } else {
        onError(const ApiError('Результат отправки неизвестен. Проверьте цель перед повторной отправкой.'));
      }
      await reload();
      return;
    }
    if (pendingRequestId == null) return;
    final result = asMap(
      await api.request('GET', '/api/operations/$pendingRequestId'),
    );
    if (result['state'] == 'accepted') {
      await _rememberAcceptedSteer(asMap(result['result']));
      await _accepted(_pendingThread!);
    } else if (result['state'] == 'failed') {
      uncertain = false;
      pendingRequestId = null;
      onError(ApiError(result['message'] as String? ?? 'Операция не удалась. Черновик сохранён.'));
    } else {
      onError(const ApiError('Результат неизвестен. Проверьте последние сообщения перед повторной отправкой.'));
    }
    await reload();
  }

  Future<void> _rememberAcceptedSteer(JsonMap result) async {
    final turn = result['turnId'] as String?;
    final id = pendingRequestId;
    final body = _pendingBody;
    if (turn == null ||
        id == null ||
        body == null ||
        _pendingPath?.endsWith('/queue') == true ||
        items.any(
          (item) => item.type == 'userMessage' && item.data['clientId'] == id,
        ) ||
        acceptedSteers.any((item) => item['id'] == id)) {
      return;
    }
    final text = body['text'] as String? ?? '';
    acceptedSteers.add({
      'id': id,
      'turnId': turn,
      'text': text.isEmpty
          ? 'Вложения и ссылки'
          : String.fromCharCodes(text.runes.take(240)),
    });
    if (acceptedSteers.length > 16) acceptedSteers.removeAt(0);
    await _saveAcceptedSteers();
  }

  void _consumeAcceptedSteer(JsonMap item) {
    if (item['type'] != 'userMessage' || item['clientId'] == null) return;
    final count = acceptedSteers.length;
    acceptedSteers.removeWhere((pending) => pending['id'] == item['clientId']);
    if (count != acceptedSteers.length) unawaited(_saveAcceptedSteers());
  }

  Future<void> _saveAcceptedSteers() async {
    final id = threadId;
    if (id == null) return;
    final key = '${_draftKey(id)}:accepted-steers';
    final value = jsonEncode(acceptedSteers);
    final preferences = await SharedPreferences.getInstance();
    if (value == '[]') {
      await preferences.remove(key);
    } else {
      await preferences.setString(key, value);
    }
  }

  Future<void> retrySameRequest() async {
    if (_pendingBody == null || _pendingPath == null) return;
    final status = asMap(
      await api.request('GET', '/api/operations/$pendingRequestId'),
    );
    if (status['state'] == 'unknown') {
      throw const ApiError('Шлюз не сохранил результат. Проверьте сообщения перед повторной отправкой.');
    }
    await api.request('POST', _pendingPath!, body: _pendingBody);
    await _accepted(_pendingThread!);
  }

  void confirmNotSubmitted() {
    uncertain = false;
    _pendingGoalObjective = null;
    pendingRequestId = null;
    _pendingBody = null;
    _pendingPath = null;
    notifyListeners();
  }

  Future<void> stop() async {
    if (threadId != null && activeTurnId != null) {
      await api.request(
        'POST',
        '/api/threads/$threadId/turns/$activeTurnId/interrupt',
      );
    }
  }

  Future<void> setGoal({
    String? objective,
    String? status,
    int? budget,
    bool budgetSpecified = false,
  }) async {
    if (threadId == null || !canControl) return;
    final result = asMap(
      await api.request(
        'PUT',
        '/api/threads/$threadId/goal',
        body: {
          'objective': objective,
          'status': status,
          'tokenBudget': budget,
          'budgetSpecified': budgetSpecified,
        },
      ),
    );
    goal = result['goal'] == null ? null : asMap(result['goal']);
    notifyListeners();
  }

  Future<void> clearGoal() async {
    if (threadId == null) return;
    await api.request('DELETE', '/api/threads/$threadId/goal');
    goal = null;
    notifyListeners();
  }

  Future<void> _saveReferences() async {
    if (threadId == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '${_draftKey(threadId!)}:references',
      jsonEncode(references),
    );
  }

  void addReference(JsonMap reference) {
    if (references.any(
      (r) => r['type'] == reference['type'] && r['path'] == reference['path'],
    )) {
      return;
    }
    references.add(reference);
    unawaited(_saveReferences());
    notifyListeners();
  }

  void removeReference(JsonMap reference) {
    references.remove(reference);
    unawaited(_saveReferences());
    notifyListeners();
  }

  Future<List<JsonMap>> skills({bool refresh = false}) async {
    final result = asMap(
      await api.request(
        'GET',
        '/api/threads/$threadId/skills',
        query: {'refresh': '$refresh'},
      ),
    );
    return asMaps(result['data']).expand((e) => asMaps(e['skills'])).toList();
  }

  Future<List<JsonMap>> searchFiles(String query) async {
    final result = asMap(
      await api.request(
        'GET',
        '/api/threads/$threadId/file-search',
        query: {'query': query},
      ),
    );
    return asMaps(result['files'])
        .where((f) => f['match_type'] != 'directory')
        .take(50)
        .toList();
  }

  Future<JsonMap> mcp({String? cursor}) async => asMap(
    await api.request(
      'GET',
      '/api/threads/$threadId/mcp',
      query: {'cursor': ?cursor},
    ),
  );

  Future<void> answer(String id, JsonMap result) async {
    try {
      await api.request('POST', '/api/approvals/$id', body: {'result': result});
    } on ApiError catch (error) {
      if (error.code == 'approval_expired') {
        approvals.removeWhere((a) => a['id'] == id);
        if (!_disposed) notifyListeners();
      }
      rethrow;
    }
    approvals.removeWhere((a) => a['id'] == id);
    if (!_disposed) notifyListeners();
  }

  QuestionDraft questionDraft(
    String sourceId,
    List<CodexQuestion> questions, {
    String? approvalId, bool individual = false,
  }) {
    final key = jsonEncode([threadId, approvalId, sourceId, if (individual) questions.single.id]);
    if (!_questionDrafts.containsKey(key) && _questionDrafts.length >= 128) {
      _questionDrafts.remove(_questionDrafts.keys.first);
    }
    final response = _questionDrafts.putIfAbsent(
      key,
      () => QuestionDraft(
        threadId: threadId!,
        sourceId: sourceId,
        questions: questions,
        approvalId: approvalId,
      ),
    );
    response.resolve(_answeredQuestionIds);
    response.resolve(_dismissedQuestionIds);
    return response;
  }

  List<QuestionDraft> get pendingQuestions =>
      [
            for (final approval in approvals)
              if (approval['method'] == 'item/tool/requestUserInput')
                questionDraft(
                  approval['id'] as String,
                  CodexQuestion.parse(asMap(approval['params'])['questions']),
                  approvalId: approval['id'] as String,
                ),
            for (final item in items)
              if (item.type == 'agentMessage' &&
                  asMaps(item.data['questions']).isNotEmpty)
                questionDraft(
                  item.id,
                  CodexQuestion.parse(
                    item.data['questions'],
                    asynchronous: true,
                  ),
                ),
          ]
          .where((response) => !response.sent && response.questions.isNotEmpty)
          .toList();

  void _readQuestionReplies(JsonMap item) {
    if (item['type'] != 'userMessage') return;
    final replies = QuestionReply.fromContent(item['content']);
    for (final reply in replies) {
      if (item['id'] case final String id) _replyItems[reply.id] = id;
    }
    _resolveQuestionIds(replies.map((reply) => reply.id));
  }

  bool wasDismissed(QuestionDraft draft, CodexQuestion q) =>
      draft.dismissed || _dismissedQuestionIds.contains(draft.dismissalId(q));

  int? confirmedChoice(QuestionDraft draft, CodexQuestion q) {
    if (q.secret) return null;
    final key = draft.dismissalId(q);
    final item = _byId[_replyItems[key] ?? _replyItems[draft.sourceId]];
    if (item != null) {
      for (final reply in QuestionReply.fromContent(item.data['content'])) {
        if (reply.id != key && reply.id != draft.sourceId) continue;
        final index = q.options.indexWhere((o) => o.label == reply.answer);
        return index >= 0 ? index : null;
      }
    }
    return draft.confirmedSelections[q.id];
  }

  Iterable<MapEntry<String,String>> get unloadedQuestionReminders => archived || detached ? const [] : pendingQuestionReminders.entries.where((entry) {
    final id = entry.key;
    if (id.startsWith('native:')) return !_byId.containsKey('codexlink-question:${id.substring(7)}');
    final source = _asyncQuestionSource(id);
    return source != null && !_byId.containsKey(source) &&
        !_dismissedQuestionIds.contains(id) && !_answeredQuestionIds.contains(id);
  });

  void _insertQuestionItem(JsonMap approval) {
    if (approval['method'] != 'item/tool/requestUserInput' || approval['id'] is! String) return;
    final params = asMap(approval['params']);
    if (asMaps(params['questions']).isEmpty) return;
    final id = 'codexlink-question:${approval['id']}';
    if (_byId.containsKey(id)) return;
    final turn = params['turnId'] as String? ?? activeTurnId ?? '';
    final item = ConversationItem(id, turn, {'type':'codexlinkQuestion', 'approval':approval});
    _byId[id] = item;
    var anchor = items.lastIndexWhere((e) => e.turnId == turn && e.id == params['itemId']);
    if (anchor < 0 && turn.isNotEmpty) anchor = items.lastIndexWhere((e) => e.turnId == turn);
    items.insert(anchor < 0 ? items.length : anchor + 1,item);
  }

  void _resolveQuestionIds(Iterable<String> ids) {
    final resolved = ids.toSet();
    if (resolved.isEmpty) return;
    pendingQuestionReminders.removeWhere((id, _) {
      if (resolved.contains(id)) return true;
      if (id.startsWith('native:')) return false;
      return resolved.contains(_asyncQuestionSource(id));
    });
    _answeredQuestionIds.addAll(resolved);
    // Bound replay bookkeeping to the current thread and recent question IDs.
    while (_answeredQuestionIds.length > 8192) {
      _answeredQuestionIds.remove(_answeredQuestionIds.first);
    }
    for (final response in _questionDrafts.values) {
      if (response.threadId == threadId) response.resolve(resolved);
    }
  }

  static String? _asyncQuestionSource(String id) {
    try {
      final parts = jsonDecode(id);
      return parts is List && parts.length == 3 && parts[1] is String ? parts[1] as String : null;
    } on FormatException { return null; }
  }

  static String _questionId(String id) {
    if (id.startsWith('native:')) return id;
    try { return jsonEncode(jsonDecode(id)); } on FormatException { return id; }
  }

  void _closeQuestion(String id, {required bool manual}) {
    pendingQuestionReminders.remove(id);
    if (id.startsWith('native:')) {
      final approval = id.substring(7);
      approvals.removeWhere((a) => a['id'] == approval && a['method'] == 'item/tool/requestUserInput');
      for (final draft in _questionDrafts.values) {
        if (draft.threadId == threadId && draft.approvalId == approval) {
          draft.sent = true;
          if (manual) draft.dismissed = true;
          draft.text.clear();
          draft.selections.clear();
        }
      }
    } else {
      if (manual) _dismissedQuestionIds.add(id);
      _resolveQuestionIds([id]);
    }
  }

  bool canDismissQuestion(String id) => questionDismissalSupported && threadId != null &&
      !archived && !detached && !loading && !sending && !dismissingQuestion &&
      (!id.startsWith('native:') || canControl);

  Future<void> dismissQuestion(String expectedThread, String questionId) async {
    if (expectedThread != threadId || !canDismissQuestion(questionId)) throw const ApiError('Сейчас вопрос нельзя снять. Обновите состояние чата.');
    final id = threadId!;
    final session = _sessionGeneration;
    dismissingQuestion = true;
    notifyListeners();
    try {
      await api.request('POST','/api/threads/$id/questions/dismiss', body: {'questionId':questionId});
      if (!_disposed && session == _sessionGeneration && threadId == id) {
        _closeQuestion(questionId, manual: true);
      }
    } finally {
      if (!_disposed && session == _sessionGeneration && threadId == id) {
        dismissingQuestion = false;
        notifyListeners();
      }
    }
  }

  bool questionAvailable(QuestionDraft response) =>
      !_disposed &&
      !response.sent &&
      response.threadId == threadId &&
      canControl &&
      !archived &&
      (response.approvalId == null ||
          approvals.any((a) => a['id'] == response.approvalId));

  Future<void> submitQuestion(QuestionDraft response) async {
    if (response.busy || response.sent) return;
    if (!questionAvailable(response)) throw const ApiError('На вопрос уже ответили или он устарел.');
    if (sending || uncertain || loading || permissionsBusy || speedBusy || dismissingQuestion) {
      throw const ApiError('Дождитесь завершения синхронизации или отправки и ответьте на вопрос.');
    }
    if (!response.valid) throw const ApiError('Ответьте на каждый вопрос.');
    final session = _sessionGeneration;
    final answeredIds = response.approvalId == null
        ? response.questions
              .map((q) => asyncQuestionId(response.sourceId, q.id))
              .toList()
        : <String>[];
    final selected = { for (final q in response.questions)
      if (!q.secret && (response.selections[q.id] ?? -1) >= 0) q.id: response.selections[q.id]!,
    };
    response.busy = true;
    sending = true;
    notifyListeners();
    try {
      if (response.approvalId case final String id) {
        await answer(id, response.result);
      } else if (response.requestId case final String id) {
        final status = asMap(await api.request('GET', '/api/operations/$id'));
        if (status['state'] != 'accepted') {
          if (status['state'] == 'failed') response.requestId = null;
          throw ApiError(
            status['state'] == 'failed'
                ? 'Ответ не отправлен, текст сохранён. Проверьте состояние чата и повторите попытку.'
                : 'Проверьте историю чата перед повторной отправкой ответа.',
          );
        }
      } else {
        final requestId = newRequestId();
        final id = response.threadId;
        final turn = activeTurnId;
        response.requestId = requestId;
        try {
          await api.request(
            'POST',
            turn == null
                ? '/api/threads/$id/turns'
                : '/api/threads/$id/turns/$turn/steer',
            body: {'requestId': requestId, 'text': response.message},
          );
        } catch (error) {
          if (error is ApiError &&
              error.status != null &&
              error.status! >= 400 &&
              error.status! < 500 &&
              error.status != 408) {
            response.requestId = null;
          }
          rethrow;
        }
      }
      response.submitted = true;
      response.confirmedSelections.addAll(selected);
      response.sent = true;
      if (!_disposed &&
          session == _sessionGeneration &&
          threadId == response.threadId) {
        _resolveQuestionIds(answeredIds);
      }
      response.requestId = null;
      response.text.clear();
      response.selections.clear();
    } finally {
      response.busy = false;
      if (!_disposed && session == _sessionGeneration) {
        sending = false;
        notifyListeners();
      }
    }
  }

  Future<void> download(JsonMap file) => transport.downloadFile(
    api.uri('/api/attachments/${file['id']}'),
    api.token,
    file['name'] as String,
  );
  Future<void> deleteFile(JsonMap file) async {
    await api.request(
      'DELETE',
      '/api/attachments/${file['id']}',
      query: {'cleanup': 'true'},
    );
    files.removeWhere((f) => f['id'] == file['id']);
    notifyListeners();
  }

  void runtimeStopped() {
    _permissionEventVersion++;
    activeTurnId = null;
    activity = null;
    approvals = [];
    permissions = {};
    serviceTierKnown = false;
    notifyListeners();
  }

  Future<void> refreshQueue() async {
    final id = threadId;
    if (!queueSupported || id == null || _disposed) return;
    final revision = ++_queueRevision;
    final session = _sessionGeneration;
    try {
      final result = asMap(await api.request('GET', '/api/threads/$id/queue'));
      if (_disposed ||
          session != _sessionGeneration ||
          id != threadId ||
          revision != _queueRevision) {
        return;
      }
      queuedInputs = asMaps(result['data']);
      queueError = null;
    } catch (error) {
      if (_disposed ||
          session != _sessionGeneration ||
          id != threadId ||
          revision != _queueRevision) {
        return;
      }
      queueError = 'Очередь не синхронизирована. Нажмите для повтора';
    }
    notifyListeners();
  }

  Future<void> actOnQueuedInput(JsonMap input, {required bool sendNow}) async {
    final id = threadId;
    if (id == null ||
        !canControl ||
        queueActionBusy ||
        pendingQueueAction != null ||
        sending) {
      return;
    }
    final session = _sessionGeneration;
    final pending = <String, dynamic>{
      'requestId': newRequestId(),
      'kind': sendNow ? 'send' : 'withdraw',
      'submission': input,
    };
    pendingQueueAction = pending;
    final expectedTurn = activeTurnId;
    queueActionBusy = true;
    notifyListeners();
    try {
      await _saveQueueAction(id);
      if (_disposed || session != _sessionGeneration) return;
      final result = asMap(
        await api.request(
          'POST',
          '/api/threads/$id/queue/${input['id']}/${pending['kind']}',
          body: {
            'requestId': pending['requestId'],
            if (sendNow) 'expectedTurnId': expectedTurn,
          },
        ),
      );
      if (_disposed || session != _sessionGeneration || threadId != id) return;
      await _applyQueueResult(id, result);
    } catch (error) {
      if (_disposed || session != _sessionGeneration || threadId != id) return;
      if (error is ApiError &&
          error.status != null &&
          error.status! >= 400 &&
          error.status! < 500 &&
          error.status != 408) {
        pendingQueueAction = null;
        await _saveQueueAction(id);
      }
      onError(error);
    } finally {
      if (!_disposed && session == _sessionGeneration) {
        queueActionBusy = false;
        notifyListeners();
        await refreshQueue();
      }
    }
  }

  Future<void> _saveQueueAction(String id) async {
    final key = '${_draftKey(id)}:queue-action';
    final value = pendingQueueAction == null
        ? null
        : jsonEncode(pendingQueueAction);
    final preferences = await SharedPreferences.getInstance();
    if (value == null) {
      await preferences.remove(key);
    } else {
      await preferences.setString(key, value);
    }
  }

  Future<void> restoreUnconfirmedQueueCopy() async {
    if (threadId == null || pendingQueueAction == null || queueActionBusy) {
      return;
    }
    await _applyQueueResult(threadId!, {
      'state': 'withdrawn',
      'submission': pendingQueueAction!['submission'],
    });
  }

  Future<void> _applyQueueResult(String id, JsonMap result) async {
    if (result['state'] == 'unknown') return;
    if (result['state'] == 'withdrawn') {
      final input = asMap(result['submission']);
      final text = input['text'] as String? ?? '';
      setDraft([draft, text].where((value) => value.isNotEmpty).join('\n'));
      for (final reference in asMaps(input['references'])) {
        if (!references.any(
          (r) =>
              r['type'] == reference['type'] && r['path'] == reference['path'],
        )) {
          references.add(reference);
        }
      }
      final uploads = _uploads.putIfAbsent(id, () => []);
      for (final attachment in asMaps(input['attachments'])) {
        if (uploads.any((file) => file.uploaded?['id'] == attachment['id'])) {
          continue;
        }
        final size = (attachment['size'] as num?)?.toInt() ?? 0;
        uploads.add(
          AttachmentUpload(
            _UploadedFile(
              attachment['name'] as String? ?? 'Вложение',
              size,
              attachment['id'] as String,
            ),
            size,
            id,
          )..uploaded = attachment,
        );
      }
      await _saveReferences();
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_draftKey(id), draft);
    } else if (!['sent', 'queued'].contains(result['state'])) {
      return;
    }
    if (result['message'] case final String message) onError(ApiError(message));
    pendingQueueAction = null;
    await _saveQueueAction(id);
    notifyListeners();
  }

  Future<void> reconcileQueueAction() async {
    final id = threadId;
    final pending = pendingQueueAction;
    if (id == null || pending == null || queueActionBusy) return;
    final session = _sessionGeneration;
    queueActionBusy = true;
    notifyListeners();
    try {
      final result = asMap(
        await api.request('GET', '/api/operations/${pending['requestId']}'),
      );
      if (_disposed || session != _sessionGeneration || threadId != id) return;
      if (result['state'] == 'accepted') {
        await _applyQueueResult(id, asMap(result['result']));
      } else if (result['state'] == 'failed') {
        pendingQueueAction = null;
        await _saveQueueAction(id);
        onError(ApiError(result['message'] as String? ?? 'Не удалось завершить операцию. Проверьте очередь.'));
      }
      await reload();
      if (_disposed || session != _sessionGeneration || threadId != id) return;
      final messageId = asMap(pending['submission'])['clientUserMessageId'];
      // Native userMessage.clientId correlates an accepted steer even if its
      // response was lost or the gateway's in-memory operation receipt expired.
      if (messageId != null &&
          items.any(
            (item) =>
                item.type == 'userMessage' &&
                item.data['clientId'] == messageId,
          )) {
        pendingQueueAction = null;
        await _saveQueueAction(id);
      }
      if (pendingQueueAction != null) {
        onError(const ApiError('Результат неизвестен, текст сохранён. Проверьте последние сообщения.'));
      }
    } catch (error) {
      if (!_disposed && session == _sessionGeneration) onError(error);
    } finally {
      if (!_disposed && session == _sessionGeneration) {
        queueActionBusy = false;
        notifyListeners();
      }
    }
  }

  void reset() {
    _selectionRequest++;
    _generation++;
    _sessionGeneration++;
    _queueRevision++;
    _queueTimer?.cancel();
    queueSupported = false;
    immediateInputSupported = false;
    acceptedSteers = [];
    queuedInputs = [];
    pendingQueueAction = null;
    queueActionBusy = false;
    queueError = null;
    _questionDrafts.clear();
    _answeredQuestionIds.clear();
    _replyItems.clear();
    _dismissedQuestionIds.clear();
    pendingQuestionReminders.clear();
    questionDismissalSupported = false;
    dismissingQuestion = false;
    _draftTimer?.cancel();
    _clearItems();
    for (final list in _uploads.values) {
      for (final file in list) {
        file.removed = true;
        file.cancel();
        transport.releaseFile(file.file);
      }
    }
    _uploads.clear();
    threadId = null;
    permissions = {};
    permissionsBusy = false;
    speedBusy = false;
    serviceTier = null;
    serviceTierKnown = false;
    thread = {};
    activeTurnId = null;
    goal = null;
    usage = const TokenUsage(null, null, null, null, null, null, null);
    approvals = [];
    files = [];
    draft = '';
    goalMode = false;
    _pendingGoalObjective = null;
    references = [];
    activity = null;
    _duringReload.clear();
    canControl = true;
    archived = false;
    detached = false;
    externalWriter = false;
    controlReason = null;
    loading = false;
    sending = false;
    uncertain = false;
    pendingRequestId = null;
    _pendingBody = null;
    _pendingPath = null;
    itemsCursor = null;
    notifyListeners();
  }

  void _clearItems() {
    _hasHistoryPage = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    _dirty.clear();
    for (final item in items) {
      item.dispose();
    }
    items.clear();
    _byId.clear();
    _turnDiffs.clear();
  }

  @override
  void dispose() {
    display.dispose();
    images.dispose();
    _disposed = true;
    _queueTimer?.cancel();
    _draftTimer?.cancel();
    _clearItems();
    streamRevision.dispose();
    for (final list in _uploads.values) {
      for (final file in list) {
        file.cancel();
        transport.releaseFile(file.file);
      }
    }
    super.dispose();
  }
}
