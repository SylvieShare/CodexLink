import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/release_info.dart';
import '../data/update_controller.dart';

Future<void> showUpdateDialog(
  BuildContext context,
  UpdateController controller,
) {
  unawaited(controller.check(manual: true));
  return showDialog<void>(
    context: context,
    builder: (_) => UpdateDialog(controller: controller),
  );
}

class UpdateDialog extends StatefulWidget {
  const UpdateDialog({super.key, required this.controller, this.openLink});
  final UpdateController controller;
  final Future<bool> Function(Uri)? openLink;
  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  String? _selectedTarget;
  String? _linkError;

  Future<void> _open(Uri uri) async {
    try {
      final opened =
          await (widget.openLink?.call(uri) ??
              launchUrl(uri, mode: LaunchMode.externalApplication));
      if (mounted) setState(() => _linkError = opened ? null : 'Не удалось открыть ссылку на скачивание.');
    } catch (_) {
      if (mounted) setState(() => _linkError = 'Не удалось открыть ссылку на скачивание.');
    }
  }

  String _comparison(String? current) {
    final release = widget.controller.release;
    final installed = parseVersion(current);
    if (installed == null || release == null) return 'Версии пока не проверены';
    if (release.version > installed) return 'Доступна версия v${release.version}';
    if (release.version < installed) return 'Установленная версия новее стабильной';
    return 'Установлена последняя версия';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final release = c.release;
      final target = c.server?.target ?? _selectedTarget;
      final serverAsset = release?.serverAsset(target);
      final appAsset = release?.appAsset(c.client);
      final isWeb = c.client?.isWeb == true;
      return AlertDialog(
        title: const Text('Проверить обновления'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (c.checking) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  const Text('Проверка обновлений…'),
                ] else if (release != null)
                  Text(
                    'Последняя стабильная версия v${release.version}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                if (c.releaseError != null) _error(c.releaseError!),
                const SizedBox(height: 16),
                Text(
                  isWeb ? 'Веб-приложение' : 'Приложение',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Text('Установлено: ${c.client?.version ?? 'Неизвестно'}'),
                Text(_comparison(c.client?.version)),
                if (c.clientError != null) _error(c.clientError!),
                if (c.appUpdateAvailable && isWeb)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Веб-приложение обновляется вместе со шлюзом. После обновления перезагрузите страницу.'),
                  ),
                if (c.appUpdateAvailable && !isWeb)
                  if (appAsset != null)
                    _download('Скачать приложение', appAsset)
                  else
                    const Text('Для этой платформы ещё нет установочного файла.'),
                const Divider(height: 32),
                Text('Шлюз', style: Theme.of(context).textTheme.titleSmall),
                Text('Установлено: ${c.server?.version ?? 'Неизвестно'}'),
                if (c.server?.target != null)
                  Text(serverTargets[c.server!.target]!),
                Text(_comparison(c.server?.version)),
                if (c.serverError != null) _error(c.serverError!),
                if (c.serverUpdateAvailable) ...[
                  if (c.server?.target == null &&
                      c.server?.platform == null) ...[
                    const Text('Шлюз не сообщил платформу. Выберите систему и архитектуру компьютера.'),
                    DropdownButton<String>(
                      key: const ValueKey('server-update-platform'),
                      isExpanded: true,
                      value: _selectedTarget,
                      hint: const Text('Выбрать платформу шлюза'),
                      items: serverTargets.entries
                          .map(
                            (e) => DropdownMenuItem(
                              value: e.key,
                              child: Text(e.value),
                            ),
                          )
                          .toList(),
                      onChanged: (value) =>
                          setState(() => _selectedTarget = value),
                    ),
                  ],
                  if (serverAsset != null)
                    _download('Скачать шлюз', serverAsset)
                  else if (target != null)
                    const Text('Для этой платформы ещё нет сборки шлюза.'),
                  if (target == null && c.server?.platform != null)
                    Text(
                      'Нет сборки шлюза для ${c.server!.platform} ${c.server!.architecture ?? ''}.',
                    ),
                ],
                const Divider(height: 32),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Автоматическая проверка обновлений'),
                  subtitle: const Text('При подключении и возврате в приложение, не чаще раза в 6 ч.'),
                  value: c.automatic,
                  onChanged: (value) => unawaited(c.setAutomatic(value)),
                ),
                if (c.checkedAt != null)
                  Text(
                    'Последняя успешная проверка: ${_time(c.checkedAt!)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                if (_linkError != null) _error(_linkError!),
                if (c.preferenceError != null) _error(c.preferenceError!),
                if (release != null)
                  TextButton.icon(
                    onPressed: () => _open(release.page),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Открыть страницу выпуска'),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
          FilledButton.tonal(
            onPressed: c.checking
                ? null
                : () => unawaited(c.check(manual: true)),
            child: const Text('Проверить снова'),
          ),
        ],
      );
    },
  );

  Widget _error(String message) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    ),
  );

  Widget _download(String label, ReleaseAsset asset) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton.icon(
          onPressed: () => _open(asset.url),
          icon: const Icon(Icons.download_rounded),
          label: Text(label),
        ),
        Text(asset.name, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );

  String _time(DateTime time) {
    final local = time.toLocal();
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${local.month}/${local.day} ${pad(local.hour)}:${pad(local.minute)}';
  }
}
