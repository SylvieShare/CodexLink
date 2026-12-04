import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum ChatDisplayOption {
  commands('Выполнение команд'),
  files('Изменения файлов'),
  tools('Вызовы инструментов и поиск'),
  events('События чата', defaultEnabled: false),
  externalImages('Картинки с внешних сайтов');

  const ChatDisplayOption(this.label, {this.defaultEnabled = true});
  final String label;
  final bool defaultEnabled;
}

// Keep the fallback card and its display filter together as new item types arrive.
({String title, ChatDisplayOption? option}) chatActivityDisplay(String type) =>
    switch (type) {
      'commandExecution' => (
        title: 'Выполнение команды',
        option: ChatDisplayOption.commands,
      ),
      'webSearch' => (title: 'Поиск', option: ChatDisplayOption.tools),
      'collabAgentToolCall' => (
        title: 'Работа с помощником',
        option: ChatDisplayOption.tools,
      ),
      _ when type == 'toolCall' || type.endsWith('ToolCall') => (
        title: 'Вызов инструмента',
        option: ChatDisplayOption.tools,
      ),
      'contextCompaction' => (title: 'Контекст сокращён', option: null),
      'plan' => (title: 'План работы', option: null),
      'hookPrompt' => (title: 'Запрос обработчика', option: null),
      _ => (title: 'Событие чата', option: ChatDisplayOption.events),
    };

class ChatDisplayPreferences extends ChangeNotifier {
  final _overrides = <ChatDisplayOption, bool>{};
  bool enabled(ChatDisplayOption option) =>
      _overrides[option] ?? option.defaultEnabled;

  void load(SharedPreferences prefs) {
    _overrides.clear();
    for (final option in ChatDisplayOption.values) {
      final saved = prefs.getBool('chat_display.${option.name}');
      if (saved != null) _overrides[option] = saved;
    }
    notifyListeners();
  }

  Future<void> setEnabled(ChatDisplayOption option, bool enabled) async {
    _overrides[option] = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('chat_display.${option.name}', enabled)) {
      throw StateError('Настройка не сохранена.');
    }
  }

  bool shows(String type) {
    switch (type) {
      case 'reasoning':
        return false;
      case 'codexlinkQuestion':
      case 'userMessage':
      case 'agentMessage':
      case 'imageGeneration':
      case 'imageView':
        return true;
      case 'fileChange':
      case 'turnDiff':
        return enabled(ChatDisplayOption.files);
      default:
        final option = chatActivityDisplay(type).option;
        return option == null || enabled(option);
    }
  }
}
