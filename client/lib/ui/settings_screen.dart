import 'package:flutter/material.dart';

import '../data/chat_display_preferences.dart';
import '../data/app_controller.dart';
import 'gateway_connection_button.dart';
import 'permission_picker.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});
  final AppController controller;
  ChatDisplayPreferences get display => controller.conversation.display;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: display,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            PermissionPicker(controller: controller),
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
              child: Text(
                'Отображение в чатах',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            for (final option in ChatDisplayOption.values)
              SwitchListTile(
                title: Text(option.label),
                value: display.enabled(option),
                subtitle: option == ChatDisplayOption.externalImages
                    ? const Text(
                        'Загружать автоматически. Сайт увидит сетевой адрес устройства.',
                      )
                    : null,
                onChanged: (value) async {
                  try {
                    await display.setEnabled(option, value);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Не удалось сохранить настройку на устройстве.',
                          ),
                        ),
                      );
                    }
                  }
                },
              ),
            const Divider(),
            Padding(padding:const EdgeInsets.fromLTRB(18,8,18,4),child:Text('Подключение',style:Theme.of(context).textTheme.titleMedium)),
            GatewayConnectionTile(controller: controller),
            ListenableBuilder(listenable:controller,builder:(context,_)=>ListTile(
              title:Text(controller.api.homeLink==null?'Подключить защищённый Wi-Fi':'Проверить защищённое соединение'),
              leading:const Icon(Icons.wifi_lock_outlined),
              onTap:()async{
                final snackbar=ScaffoldMessenger.of(context);
                try {await controller.connectHomeHttps();snackbar.showSnackBar(SnackBar(content:Text('Подключено: ${controller.api.activeEndpoint.origin}')));}
                catch(error){snackbar.showSnackBar(SnackBar(content:Text('$error')));}
              },
            )),
          ],
        ),
      ),
    ),
  );
}
