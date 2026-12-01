import 'package:flutter/material.dart';

import '../data/chat_display_preferences.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.display});
  final ChatDisplayPreferences display;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройки')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: display,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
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
          ],
        ),
      ),
    ),
  );
}
