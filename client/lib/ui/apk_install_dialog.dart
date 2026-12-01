import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../data/api_client.dart';

class ApkInstallDialog extends StatefulWidget {
  const ApkInstallDialog({
    super.key,
    required this.api,
    required this.uri,
    required this.name,
  });
  final ApiClient api;
  final Uri uri;
  final String name;
  @override
  State<ApkInstallDialog> createState() => _ApkInstallDialogState();
}

class _ApkInstallDialogState extends State<ApkInstallDialog> {
  static const _platform = MethodChannel('codexlink/packages');
  final _abort = Completer<void>();
  bool _busy = false;
  double? _progress;
  String? _error;
  Future<void> _install() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = null;
    });
    File? part;
    IOSink? sink;
    try {
      final allowed = await _platform.invokeMethod<bool>('allowSource');
      if (allowed != true) {
        throw const ApiError(
          'Для установки разрешите CodexLink установку приложений.',
        );
      }
      if (!mounted) return;
      final dir = Directory(
        '${(await getTemporaryDirectory()).path}/codexlink-apk',
      );
      await dir.create(recursive: true);
      await for (final f in dir.list(followLinks: false)) {
        if (f is File &&
            DateTime.now().difference(await f.lastModified()) >
                const Duration(days: 1)) {
          await f.delete();
        }
      }
      final response = await widget.api.openPackage(widget.uri, _abort.future);
      const maximum = 512 * 1024 * 1024;
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > maximum) {
        await response.stream.listen((_) {}).cancel();
        throw ApiError(
          'Не удалось получить APK (код ${response.statusCode}). Максимум — 512 МиБ.',
        );
      }
      final target = File(
        '${dir.path}/${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}.apk',
      );
      part = File('${target.path}.part');
      sink = part.openWrite();
      var received = 0;
      var last = 0;
      await sink.addStream(
        response.stream.timeout(const Duration(seconds: 45)).map((bytes) {
          received += bytes.length;
          if (received > maximum || _abort.isCompleted) {
            throw const ApiError('Загрузка прервана.');
          }
          final now = DateTime.now().millisecondsSinceEpoch;
          if (mounted && now - last > 120) {
            last = now;
            setState(
              () => _progress =
                  response.contentLength == null || response.contentLength == 0
                  ? null
                  : received / response.contentLength!,
            );
          }
          return bytes;
        }),
      );
      await sink.close();
      sink = null;
      if (!mounted || _abort.isCompleted) return;
      if (received == 0 ||
          response.contentLength != null && received != response.contentLength) {
        throw const ApiError('Файл загружен не полностью.');
      }
      await part.rename(target.path);
      part = null;
      if (!mounted || _abort.isCompleted) return;
      await _platform.invokeMethod<void>('openInstaller', {
        'path': target.path,
      });
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error is PlatformException ? error.message : '$error';
        });
      }
    } finally {
      await sink?.close();
      if (part != null && await part.exists()) await part.delete();
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Установить APK'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.name),
        const SizedBox(height: 12),
        const Text(
          'Телефон скачает файл с вашего компьютера и откроет установщик Android.',
        ),
        if (_busy) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: _progress?.clamp(0, 1).toDouble()),
        ],
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _busy ? null : _install,
        child: const Text('Установить на телефон'),
      ),
    ],
  );
  @override
  void dispose() {
    if (!_abort.isCompleted) _abort.complete();
    super.dispose();
  }
}
