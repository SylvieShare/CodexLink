import 'package:flutter/material.dart';

import '../data/app_controller.dart';

class PermissionPicker extends StatefulWidget {
  const PermissionPicker({super.key, required this.controller});
  final AppController controller;
  @override
  State<PermissionPicker> createState() => _PermissionPickerState();
}

class _PermissionPickerState extends State<PermissionPicker> {
  bool _saving = false;

  Future<void> _open() async {
    final controller = widget.controller;
    final options = controller.sharedPermissionOptions();
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Права для всех чатов'),
        content: SizedBox(width: 440, child: FutureBuilder(
          future: options,
          builder: (context, snapshot) {
            if (snapshot.hasError) return Text('${snapshot.error}');
            final modes = snapshot.data;
            if (modes == null) return const Center(heightFactor: 2, child: CircularProgressIndicator());
            return ListenableBuilder(listenable: controller, builder: (context, _) => ListView(
              shrinkWrap: true,
              children: [
                const Text('Выбор сохраняется на компьютере. У выполняющегося шага и активной цели остаются действующие права.'),
                for (final mode in modes)
                  ListTile(
                    title: Text(mode['label'] as String),
                    subtitle: Text((mode['allowed'] == true ? mode['description'] : mode['reason']) as String? ?? ''),
                    enabled: controller.usable && mode['allowed'] == true,
                    selected: controller.sharedPermissions['preset'] == mode['id'],
                    trailing: controller.sharedPermissions['preset'] == mode['id'] ? const Icon(Icons.check) : null,
                    onTap: () => Navigator.pop(context, mode['id']),
                  ),
              ],
            ));
          },
        )),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть'))],
      ),
    );
    if (!mounted || selected == null || !controller.usable) return;
    setState(() => _saving = true);
    try {
      await controller.saveSharedPermissions(selected);
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final current = widget.controller.sharedPermissions;
      return ListTile(
        key: const ValueKey('permission-picker'),
        leading: const Icon(Icons.shield_outlined),
        title: const Text('Права для всех чатов'),
        subtitle: Text(current['label'] as String? ?? 'Для общей настройки прав обновите шлюз.'),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: !_saving && current.isNotEmpty && widget.controller.usable ? _open : null,
      );
    },
  );
}
