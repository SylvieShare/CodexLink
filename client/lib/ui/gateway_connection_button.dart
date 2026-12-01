import 'package:flutter/material.dart';

import '../data/app_controller.dart' as app;

enum _Connection {
  home(Icons.wifi_rounded, 'Напрямую по домашней сети'),
  relay(Icons.cloud_outlined, 'Через внешний сервер'),
  local(Icons.devices_rounded, 'Локальное соединение с ПК'),
  server(Icons.dns_outlined, 'Соединение со шлюзом'),
  connecting(Icons.sync_rounded, 'Устанавливаем соединение'),
  offline(Icons.link_off_rounded, 'Нет связи с компьютером');

  const _Connection(this.icon, this.label);
  final IconData icon;
  final String label;

  String title(app.AppController controller) =>
      this == connecting && controller.lastGatewayContact != null
      ? 'Восстанавливаем соединение'
      : label;

  static _Connection of(app.AppController controller) {
    final endpoint = controller.connectedEndpoint;
    if (endpoint == null) {
      return switch (controller.connection) {
        app.ConnectionState.connecting ||
        app.ConnectionState.syncing => connecting,
        _ => offline,
      };
    }
    final profile = controller.api.homeLink;
    if (endpoint.origin == profile?.home.origin) return home;
    if (endpoint.origin == profile?.remote?.origin) return relay;
    if (const {'127.0.0.1', 'localhost', '::1'}.contains(endpoint.host)) {
      return local;
    }
    return server;
  }
}

class GatewayConnectionButton extends StatelessWidget {
  const GatewayConnectionButton({super.key, required this.controller});
  final app.AppController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = _Connection.of(controller);
      final colors = Theme.of(context).colorScheme;
      return IconButton(
        tooltip: state.title(controller),
        onPressed: () => _showConnection(context, controller),
        icon: AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 220),
          child: Icon(
            state.icon,
            key: ValueKey(state),
            size: 22,
            color: switch (state) {
              _Connection.offline => colors.error,
              _Connection.connecting => colors.onSurfaceVariant,
              _ => colors.primary,
            },
          ),
        ),
      );
    },
  );
}

Future<void> _showConnection(
  BuildContext context,
  app.AppController controller,
) => showModalBottomSheet<void>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _ConnectionDetails(controller: controller),
);

class GatewayConnectionTile extends StatelessWidget {
  const GatewayConnectionTile({super.key, required this.controller});
  final app.AppController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = _Connection.of(controller);
      return ListTile(
        leading: Icon(state.icon),
        title: Text(state.title(controller)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _showConnection(context, controller),
      );
    },
  );
}

class _ConnectionDetails extends StatelessWidget {
  const _ConnectionDetails({required this.controller});
  final app.AppController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final state = _Connection.of(controller);
      final endpoint = controller.connectedEndpoint;
      final contact = controller.lastGatewayContact?.toLocal();
      final locale = MaterialLocalizations.of(context);
      final detail = switch (state) {
        _Connection.offline =>
          controller.connection == app.ConnectionState.loginRequired
              ? 'Требуется вход в шлюз.'
              : 'Проверьте сеть телефона и убедитесь, что на компьютере запущен шлюз.',
        _Connection.connecting => 'Подключение выполняется автоматически.',
        _ =>
          endpoint?.scheme == 'https'
              ? 'Соединение защищено HTTPS.'
              : 'Соединение по HTTP.',
      };
      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(state.icon),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      state.title(controller),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(detail),
              if (endpoint == null && contact != null)
                Text(
                  'Последняя связь: ${locale.formatShortDate(contact)}, ${locale.formatTimeOfDay(TimeOfDay.fromDateTime(contact), alwaysUse24HourFormat: true)}',
                ),
              if (endpoint != null) ...[
                const SizedBox(height: 4),
                SelectableText(endpoint.origin),
                if (controller.connection ==
                        app.ConnectionState.codexUnavailable ||
                    controller.connection == app.ConnectionState.syncing)
                  Text(controller.connectionLabel),
              ],
            ],
          ),
        ),
      );
    },
  );
}
