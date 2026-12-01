import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:path_provider/path_provider.dart';

import 'api_client.dart';
import 'image_dimensions.dart';

class ChatImageData {
  ChatImageData(this.file, this.memory, this.svg, {this.dimensions});
  final Size? dimensions;
  final File? file;
  final Uint8List? memory;
  final bool svg;
  Future<Uint8List> bytes() async => memory ?? await file!.readAsBytes();
}

class _Fetch {
  _Fetch(this.group);
  final String group;
  final abort = Completer<void>();
  late final Future<ChatImageData> result;
}

class ChatImageCache {
  ChatImageCache(
    this.api, {
    this.directory = getTemporaryDirectory,
    this.budget = 256 * 1024 * 1024,
  });
  final ApiClient api;
  final Future<Directory> Function() directory;
  final int budget;
  static const _maxFile = 32 * 1024 * 1024;
  final _pending = <String, _Fetch>{};
  final _removing = <String, Future<void>>{};
  final _providers = <String, Set<ImageProvider>>{};
  final _waiting = Queue<Completer<void>>();
  int _active = 0;
  bool _disposed = false;
  int _writes = 0;
  int _newBytes = 0;
  Future<void> _trimWork = Future.value();

  String _hash(String text) => sha256.convert(utf8.encode(text)).toString();
  String get scope => _hash('${api.storageOrigin}\u0000${api.token ?? ''}');
  String _group(String account, String id) =>
      '$account/${base64Url.encode(utf8.encode(id)).replaceAll('=', '')}';
  Future<Directory>? _root;
  Future<Directory> _folder(String relative) async => Directory(
    '${(await (_root ??= directory())).path}/codexlink-images/$relative',
  );

  final _known = <String, Map<String, ChatImageData>>{};
  final _indexed = <String, Future<void>>{};
  static final _filename = RegExp(r'^([0-9a-f]{64})\.(\d+)x(\d+)\.(img|svg)$');

  String _name(Uri uri, bool local) => _hash('${local ? 'gateway' : 'remote'}:$uri');

  ChatImageData? known(String thread, Uri uri, {required bool local}) =>
      _known[_group(scope,thread)]?[_name(uri,local)];

  Future<void> prepare(String thread) {
    final group = _group(scope, thread);
    return _indexed[group] ??= _index(group, _known.putIfAbsent(group, () => {}));
  }

  Future<void> _index(String group, Map<String, ChatImageData> entries) async {
    try {
      final folder = await _folder(group);
      if (!await folder.exists()) return;
      await for (final entity in folder.list(followLinks:false)) {
        if (entity is! File) continue;
        final m = _filename.firstMatch(entity.uri.pathSegments.last);
        if (m == null) continue;
        final width = double.tryParse(m[2]!);
        final height = double.tryParse(m[3]!);
        if (width == null || height == null || width <= 0 || height <= 0 || !width.isFinite || !height.isFinite) continue;
        entries.putIfAbsent(m[1]!, () => ChatImageData(entity, null, m[4] == 'svg', dimensions: Size(width,height)));
      }
    } on FileSystemException {
      // Android can reclaim a cache directory independently of the app.
    } on MissingPluginException {
      // The image can still be displayed on platforms without a disk cache.
    }
  }

  ChatImageData _remember(String group, String name, ChatImageData image) {
    if (image.dimensions != null) {
      // Archived images retain only a small in-memory geometry hint, never their bytes.
      (_known[group] ??= {})[name] = image.memory == null ? image :
        ChatImageData(null,null,image.svg, dimensions:image.dimensions);
    }
    return image;
  }

  String _leaf(String name, bool svg, Size? size) {
    final geometry = size == null ? '' : '.${size.width.round()}x${size.height.round()}';
    return '$name$geometry.${svg ? 'svg' : 'img'}';
  }

  Future<T> _withSlot<T>(Future<T> Function() work) async {
    if (_active >= 3) {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _active++;
    }
    try {
      return await work();
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  Future<ChatImageData> load(
    String thread,
    Uri uri, {
    required bool local,
    required bool persist,
  }) {
    final account = scope;
    final group = _group(account, thread);
    final name = _name(uri,local);
    final key = '$group/$name/$persist';
    final existing = _pending[key];
    if (existing != null && !existing.abort.isCompleted) return existing.result;
    final job = _Fetch(group);
    final barriers = [
      _removing[account],
      _removing[group],
    ].whereType<Future<void>>().toList();
    _pending[key] = job;
    job.result =
        _withSlot(() async {
          await Future.wait(barriers);
          void check() {
            if (_disposed || job.abort.isCompleted || account != scope) {
              throw const ApiError('Загрузка остановлена.');
            }
          }

          check();
          Directory? folder;
          if (persist) {
            folder = await _folder(group);
            await prepare(thread);
            check();
            final indexed = _known[group]?[name];
            for (var file in [
              if (indexed?.file != null) indexed!.file!,
              File('${folder.path}/$name.img'), File('${folder.path}/$name.svg'),
            ]) {
              if (await file.exists()) {
                check();
                try {
                  await file.setLastModified(DateTime.now());
                } on FileSystemException {
                  /* The OS can reclaim cache files. */
                }
                if (await file.exists()) {
                  final svg = file.path.endsWith('.svg');
                  final size = indexed?.dimensions ?? await imageDimensions(file,null,svg);
                  check();
                  if (size != null && indexed?.file?.path != file.path) {
                    file = await file.rename('${folder.path}/${_leaf(name,svg,size)}');
                  }
                  return _remember(group,name,ChatImageData(file,null,svg,dimensions:size));
                }
              }
            }
            await folder.create(recursive: true);
          }
          check();
          File? temporary;
          IOSink? sink;
          final memory = BytesBuilder(copy: false);
          try {
            final response = await api.openImage(
              uri,
              local: local,
              abort: job.abort.future,
            );
            if (response.statusCode != 200 ||
                (response.contentLength ?? 0) > _maxFile) {
              await response.stream.listen((_) {}).cancel();
              throw const ApiError(
                'Изображение недоступно или превышает 32 МиБ.',
              );
            }
            final mime = response.headers['content-type']
                ?.split(';')
                .first
                .trim()
                .toLowerCase();
            if (mime != null &&
                !mime.startsWith('image/') &&
                mime != 'application/octet-stream') {
              await response.stream.listen((_) {}).cancel();
              throw const ApiError('Ответ не является изображением.');
            }
            final svg =
                mime == 'image/svg+xml' ||
                (mime == null || mime == 'application/octet-stream') &&
                    (uri.queryParameters['path'] ?? uri.path)
                        .toLowerCase()
                        .endsWith('.svg');
            if (folder != null) {
              temporary = File(
                '${folder.path}/$name.${DateTime.now().microsecondsSinceEpoch}.part',
              );
              sink = temporary.openWrite();
            }
            var length = 0;
            final chunks = response.stream
                .timeout(const Duration(seconds: 30))
                .map((chunk) {
                  check();
                  length += chunk.length;
                  if (length > _maxFile) {
                    throw const ApiError('Изображение превышает 32 МиБ.');
                  }
                  return chunk;
                });
            if (sink != null) {
              await sink.addStream(chunks);
              await sink.close();
              sink = null;
            } else {
              await for (final chunk in chunks) {
                memory.add(chunk);
              }
            }
            check();
            if (length == 0 ||
                (response.headers['content-encoding'] == null &&
                    response.contentLength != null &&
                    response.contentLength != length)) {
              throw const ApiError('Не удалось загрузить изображение целиком.');
            }
            if (temporary == null || folder == null) {
              final bytes = memory.takeBytes();
              final size = await imageDimensions(null,bytes,svg);
              check();
              return _remember(group,name,ChatImageData(null,bytes,svg,dimensions:size));
            }
            final size = await imageDimensions(temporary,null,svg);
            check();
            final file = await temporary.rename('${folder.path}/${_leaf(name,svg,size)}');
            temporary = null;
            _newBytes += length;
            if (_writes++ % 24 == 0 || _newBytes >= 4 * 1024 * 1024) {
              _newBytes = 0;
              _trimWork = _trimWork
                  .then((_) => _prune(folder!.parent, file))
                  .catchError((Object _) {});
              await _trimWork;
            }
            return _remember(group,name,ChatImageData(file,null,svg,dimensions:size));
          } finally {
            if (!job.abort.isCompleted) job.abort.complete();
            await sink?.close();
            if (temporary != null && await temporary.exists()) {
              await temporary.delete();
            }
          }
        }).whenComplete(() {
          if (identical(_pending[key], job)) _pending.remove(key);
        });
    return job.result;
  }

  ImageProvider provider(String thread, ChatImageData data, int maxDimension) {
    final file = data.file;
    final ImageProvider image = file == null
        ? MemoryImage(data.memory!)
        : FileImage(file);
    final resized = ResizeImage(
      image,
      width: maxDimension,
      height: maxDimension,
      policy: ResizeImagePolicy.fit,
    );
    if (file != null) (_providers[_group(scope, thread)] ??= {}).add(resized);
    return resized;
  }

  Future<void> _prune(Directory accountDir, File keep) async {
    if (!await accountDir.exists()) return;
    final files = <(File, FileStat)>[];
    var total = 0;
    await for (final entry in accountDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entry is! File) continue;
      if (entry.path.endsWith('.part')) {
        final stat = await entry.stat();
        if (DateTime.now().difference(stat.modified) >
                const Duration(days: 1) &&
            await entry.exists()) {
          await entry.delete();
        }
        continue;
      }
      if (!(entry.path.endsWith('.img') || entry.path.endsWith('.svg'))) {
        continue;
      }
      final stat = await entry.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      total += stat.size;
      if (entry.path != keep.path) files.add((entry, stat));
    }
    var count = files.length + 1;
    if (total <= budget && count <= 2000) return;
    files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in files) {
      if (total <= budget && count <= 2000) break;
      if (await file.exists()) await file.delete();
      total -= stat.size;
      count--;
      final account = accountDir.uri.pathSegments
          .where((p) => p.isNotEmpty)
          .last;
      final thread = file.parent.uri.pathSegments
          .where((p) => p.isNotEmpty)
          .last;
      await _forgetProvider('$account/$thread', file);
    }
  }

  Future<void> discard(String thread, ChatImageData data) async {
    final file = data.file;
    if (file == null) return;
    await _forgetProvider(_group(scope, thread), file);
    if (await file.exists()) await file.delete();
  }

  Future<void> _forgetProvider(String group, File file) async {
    _known[group]?.remove(file.uri.pathSegments.last.split('.').first);
    final tracked = _providers[group];
    if (tracked != null) {
      final keys = tracked
          .whereType<ResizeImage>()
          .where(
            (image) =>
                image.imageProvider is FileImage &&
                (image.imageProvider as FileImage).file.path == file.path,
          )
          .toList();
      tracked.removeAll(keys);
      for (final image in keys) {
        await image.evict();
      }
    }
    if (tracked?.isEmpty == true) _providers.remove(group);
  }

  Future<Set<String>> cachedThreads() async {
    final folder = await _folder(scope);
    if (!await folder.exists()) return {};
    final result = <String>{};
    await for (final entry in folder.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = entry.uri.pathSegments.where((p) => p.isNotEmpty).last;
      try {
        result.add(utf8.decode(base64Url.decode(base64Url.normalize(name))));
      } on FormatException {
        continue;
      }
    }
    return result;
  }

  Future<void> clearThread(String thread) => _clear(_group(scope, thread));
  Future<void> clearAccount() => _clear(scope);

  Future<void> _clear(String prefix) {
    final existing = _removing[prefix];
    if (existing != null) return existing;
    bool matches(String group) =>
        group == prefix || group.startsWith('$prefix/');
    final jobs = _pending.values.where((job) => matches(job.group)).toList();
    for (final job in jobs) {
      if (!job.abort.isCompleted) job.abort.complete();
    }
    final work = () async {
      for (final job in jobs) {
        try {
          await job.result;
        } catch (_) {}
      }
      _indexed.removeWhere((key, _) => matches(key));
      _known.removeWhere((key, _) => matches(key));
      for (final group in _providers.keys.where(matches).toList()) {
        for (final image in _providers.remove(group)!) {
          await image.evict();
        }
      }
      try {
        final folder = await _folder(prefix);
        if (await folder.exists()) await folder.delete(recursive: true);
      } on MissingPluginException {
        // No platform storage was available for this cache.
      }
    }();
    _removing[prefix] = work;
    return work.whenComplete(() {
      _removing.remove(prefix);
    });
  }

  void dispose() {
    _disposed = true;
    for (final job in _pending.values) {
      if (!job.abort.isCompleted) job.abort.complete();
    }
    _providers.clear();
    _known.clear();
    _indexed.clear();
  }
}
