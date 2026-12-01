import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ChatDisplayOption {
  commands('Выполнение команд'),
  files('Изменения файлов'),
  tools('Вызовы инструментов и поиск'),
  externalImages('Картинки с внешних сайтов');

  const ChatDisplayOption(this.label);
  final String label;
}

class ChatDisplayPreferences extends ChangeNotifier {
  final _hidden = <ChatDisplayOption>{};
  bool enabled(ChatDisplayOption option) => !_hidden.contains(option);

  void load(SharedPreferences prefs) {
    _hidden.clear();
    for (final option in ChatDisplayOption.values) {
      if (prefs.getBool('chat_display.${option.name}') == false) {
        _hidden.add(option);
      }
    }
    notifyListeners();
  }

  Future<void> setEnabled(ChatDisplayOption option, bool enabled) async {
    if (enabled) {
      _hidden.remove(option);
    } else {
      _hidden.add(option);
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('chat_display.${option.name}', enabled)) {
      throw StateError('Настройка не сохранена.');
    }
  }

  bool shows(String type) {
    if (type == 'commandExecution') return enabled(ChatDisplayOption.commands);
    if (type == 'fileChange' || type == 'turnDiff') {
      return enabled(ChatDisplayOption.files);
    }
    if (type == 'webSearch' ||
        type == 'toolCall' ||
        type.endsWith('ToolCall')) {
      return enabled(ChatDisplayOption.tools);
    }
    return type != 'reasoning';
  }
}
