import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'api_client.dart';

class ApkBuild extends ChangeNotifier {
  ApkBuild._(this.api, this.uri) : _token = api.token;
  final ApiClient api;
  final Uri uri;
  final String? _token;
  static const _platform = MethodChannel('codexlink/packages');
  static const _previewType = 'application/vnd.codexlink.apk-preview+zip';
  static final _cache = Expando<LinkedHashMap<Uri, ApkBuild>>();
  static final changes = ValueNotifier<int>(0);
  static bool _listening = false;
  static final _previews = Expando<Future<void>>();

  static ApkBuild forFile(ApiClient api, Uri uri) {
    if (!_listening) {
      _listening = true;
      _platform.setMethodCallHandler((call) async {
        if (call.method == 'changed') changes.value++;
      });
    }
    final entries = _cache[api] ??= LinkedHashMap<Uri, ApkBuild>();
    final existing = entries.remove(uri);
    final model = existing != null && existing._token == api.token
        ? existing
        : ApkBuild._(api, uri);
    entries[uri] = model;
    if (entries.length > 32) {
      for (final key in entries.keys.toList()) {
        final old = entries[key]!;
        if (!identical(old, model) && !old.busy && !old.hasListeners) {
          entries.remove(key);
        }
        if (entries.length <= 32) break;
      }
    }
    return model;
  }

  bool get _valid => api.base.origin == uri.origin && api.token == _token;
  String? package, version, title, error;
  int? code, installedCode;
  String? installedVersion, installState;
  Uint8List? icon;
  bool loading = false, busy = false, previouslyInstalled = false;
  bool _downloadOnly = false;
  double? progress;
  int _statusRequest = 0;
  DateTime? _checked;
  Future<void>? _metadata;
  Completer<void>? _abort;

  Future<void> prepare() async {
    if (_metadata != null) return _metadata!;
    if (_checked != null &&
        DateTime.now().difference(_checked!) < const Duration(minutes: 2)) {
      await refreshStatus();
      return;
    }
    loading = true;
    final previous = _previews[api] ?? Future<void>.value();
    _metadata = _previews[api] = previous.then((_) async {
      if (hasListeners && _valid) {
        await _readPreview();
      } else {
        loading = false;
      }
    });
    try {
      await _metadata;
    } finally {
      if (identical(_previews[api], _metadata)) _previews[api] = null;
      _metadata = null;
    }
  }

  Future<void> _readPreview() async {
    if (!_valid) return;
    final abort = Completer<void>();
    try {
      final source = uri.replace(
        queryParameters: {...uri.queryParameters, 'apkPreview': 'true'},
      );
      final response = await api.openPackage(source, abort.future);
      const maximum = 12 * 1024 * 1024;
      if (response.statusCode != 200 ||
          response.headers['content-type']?.split(';').first != _previewType ||
          (response.contentLength ?? 0) > maximum) {
        await response.stream.listen((_) {}).cancel();
        return;
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 20),
      )) {
        if (bytes.length + chunk.length > maximum || !_valid) return;
        bytes.add(chunk);
      }
      final data = await _platform.invokeMapMethod<String, dynamic>('preview', {
        'bytes': bytes.takeBytes(),
      });
      if (data == null || !_valid) return;
      package = data['package'] as String?;
      code = data['code'] as int?;
      title = data['name'] as String?;
      version = data['version'] as String?;
      icon = data['icon'] as Uint8List?;
      _applyStatus(data);
    } catch (e) {
      debugPrint('CodexLink: APK preview unavailable (${e.runtimeType}).');
    } finally {
      abort.complete();
      loading = false;
      _checked = DateTime.now();
      notifyListeners();
    }
  }

  void _applyStatus(Map<String, dynamic> data) {
    installedCode = data['installedCode'] as int?;
    installedVersion = data['installedVersion'] as String?;
    previouslyInstalled = data['previouslyInstalled'] == true;
    installState = data['targetCode'] == code ? data['state'] as String? : null;
    if (installState == 'failed') {
      error = data['message'] as String? ?? 'Установка не удалась.';
    }
  }

  Future<void> refreshStatus() async {
    final id = package;
    if (id == null || !_valid) return;
    final revision = ++_statusRequest;
    try {
      final data = await _platform.invokeMapMethod<String, dynamic>('status', {
        'package': id,
      });
      if (data == null ||
          revision != _statusRequest ||
          id != package ||
          !_valid) {
        return;
      }
      _applyStatus(data);
      notifyListeners();
    } on PlatformException {
      /* A foreground refresh will retry. */
    }
  }

  void cancel() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  Future<void> install() async {
    await _transfer();
  }

  Future<String?> download(String name) {
    final path = uri.queryParameters['path'] ?? name;
    return _transfer(saveName: path.replaceAll('\\', '/').split('/').last);
  }

  Future<String?> _transfer({String? saveName}) async {
    if (busy || !_valid) return null;
    if (saveName == null && (loading || installState == 'installing')) {
      return null;
    }
    busy = true;
    _downloadOnly = saveName != null;
    if (!_downloadOnly) error = null;
    progress = null;
    final abort = Completer<void>();
    _abort = abort;
    notifyListeners();
    File? file;
    try {
      if (saveName != null) {
        if (await _platform.invokeMethod<bool>('allowDownloads') != true) {
          throw const ApiError(
            'Чтобы сохранить APK, разрешите запись в «Загрузки».',
          );
        }
      } else if (await _platform.invokeMethod<bool>('allowSource') != true) {
        throw const ApiError(
          'Разрешите CodexLink установку приложений в настройках Android.',
        );
      }
      if (!_valid || abort.isCompleted) return null;
      final dir = Directory(
        '${(await getTemporaryDirectory()).path}/codexlink-apk',
      );
      await dir.create(recursive: true);
      await for (final old in dir.list(followLinks: false)) {
        if (old is File &&
            DateTime.now().difference(await old.lastModified()) >
                const Duration(days: 1)) {
          await old.delete();
        }
      }
      final response = await api.openPackage(uri, abort.future);
      const maximum = 512 * 1024 * 1024;
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > maximum) {
        await response.stream.listen((_) {}).cancel();
        throw ApiError(
          'Не удалось скачать APK (код ${response.statusCode}). Максимум — 512 МиБ.',
        );
      }
      file = File(
        '${dir.path}/${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}.apk',
      );
      final sink = file.openWrite();
      var received = 0;
      final clock = Stopwatch()..start();
      try {
        await sink.addStream(
          response.stream.timeout(const Duration(seconds: 45)).map((chunk) {
            received += chunk.length;
            if (!_valid || abort.isCompleted || received > maximum) {
              throw const ApiError('Загрузка прервана.');
            }
            if (clock.elapsedMilliseconds > 120 ||
                received == response.contentLength) {
              progress = (response.contentLength ?? 0) > 0
                  ? received / response.contentLength!
                  : null;
              clock.reset();
              notifyListeners();
            }
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      if (!_valid || abort.isCompleted) return null;
      if (received == 0 ||
          response.contentLength != null &&
              received != response.contentLength) {
        throw const ApiError('Файл загружен не полностью.');
      }
      _abort = null;
      progress = 1;
      notifyListeners();
      if (saveName != null) {
        final saved = await _platform.invokeMethod<String>('saveToDownloads', {
          'path': file.path,
          'name': saveName,
        });
        if (saved == null) {
          throw const ApiError('Не удалось сохранить APK в «Загрузки».');
        }
        return saved;
      }
      final result = await _platform.invokeMapMethod<String, dynamic>(
        'install',
        {'path': file.path, 'package': package, 'code': code},
      );
      if (result != null && _valid) {
        package = result['package'] as String;
        code = result['code'] as int;
        version = result['version'] as String?;
        await refreshStatus();
        changes.value++;
      }
    } catch (e) {
      if (saveName != null) {
        if (abort.isCompleted) return null;
        if (e is PlatformException) {
          throw ApiError(e.message ?? 'Не удалось сохранить APK в «Загрузки».');
        }
        rethrow;
      }
      if (!abort.isCompleted) {
        error = e is PlatformException
            ? e.message ?? 'Ошибка установки.'
            : '$e';
      }
      _checked = null;
      if (_valid && e is PlatformException && e.code == 'apk_changed') {
        await prepare();
      }
    } finally {
      if (!abort.isCompleted) abort.complete();
      _abort = null;
      try {
        if (file != null && await file.exists()) await file.delete();
      } on FileSystemException {
        // Stale downloads are pruned the next time a package is requested.
      } finally {
        busy = false;
        _downloadOnly = false;
        progress = null;
        notifyListeners();
      }
    }
    return null;
  }

  bool get cancellable => busy && _abort != null;
  bool get newerInstalled =>
      installedCode != null && code != null && installedCode! > code!;
  String get statusLabel {
    if (busy) {
      if (progress != 1) return 'Загружаем APK…';
      return _downloadOnly ? 'Сохраняем в «Загрузки»…' : 'Передаём в Android…';
    }
    if (loading) return 'Читаем сведения…';
    if (error != null) return error!;
    if (installState == 'installing') return 'Идёт установка';
    if (installState == 'waiting') return 'Ожидает подтверждения';
    if (installState == 'cancelled') return 'Установка отменена';
    if (package == null) return 'Статус установки неизвестен';
    if (installedCode == null) {
      return previouslyInstalled
          ? 'Ранее устанавливалось через CodexLink'
          : 'Установка не обнаружена';
    }
    return installedVersion == null
        ? 'Установлено на телефоне'
        : 'Установлено · $installedVersion';
  }

  String get actionLabel {
    if (newerInstalled) return 'Уже новее';
    if (installState == 'waiting' || error != null) return 'Повторить';
    if (installedCode == null) return 'Установить';
    return installedCode == code ? 'Переустановить' : 'Обновить';
  }
}
