import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/api_client.dart';

Future<bool?> editProjectAppearance(
  BuildContext context,
  ApiClient api,
  JsonMap project,
) => showDialog<bool>(
  context: context,
  builder: (_) => _AppearanceDialog(api: api, project: project),
);

class _AppearanceDialog extends StatefulWidget {
  const _AppearanceDialog({required this.api, required this.project});
  final ApiClient api;
  final JsonMap project;

  @override
  State<_AppearanceDialog> createState() => _AppearanceDialogState();
}

class _AppearanceDialogState extends State<_AppearanceDialog> {
  late final _original =
      (asMap(widget.project['appearance'])['color'] as String? ?? '')
          .toUpperCase();
  late final _color = TextEditingController(text: _original);
  Uint8List? _image;
  bool _reset = false;
  bool _busy = false;
  String? _error;

  Future<void> _pick() async {
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: 'Иконка проекта',
        type: FileType.custom,
        allowedExtensions: const ['png'],
      );
      if (files.isEmpty || !mounted) return;
      if (files.length > 1) throw const ApiError('Выберите одну иконку.');
      final file = files.first;
      const maxBytes = 512 * 1024;
      final size = await file.length();
      if (size != null && size > maxBytes) {
        throw const ApiError('Выберите PNG до 512 КиБ.');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const ApiError('Выберите PNG до 512 КиБ.');
        }
        bytes.add(chunk);
      }
      if (!mounted) return;
      setState(() {
        _image = bytes.takeBytes();
        _reset = false;
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  Future<void> _save() async {
    final color = _color.text.trim().toUpperCase();
    if (color.isNotEmpty && !RegExp(r'^#[A-F0-9]{6}$').hasMatch(color)) {
      setState(
        () => _error = 'Введите цвет в формате #RRGGBB или очистите поле.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.api.saveAppearance(
        widget.project['id'] as String,
        color: color == _original ? null : color,
        image: _image,
        resetIcon: _reset,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Оформление проекта'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Иконка'),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_image != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Image.memory(
                    _image!,
                    width: 32,
                    height: 32,
                    cacheWidth: 96,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined),
                  ),
                ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pick,
                icon: const Icon(Icons.image_outlined),
                label: const Text('Выбрать PNG'),
              ),
              TextButton(
                onPressed: _busy || _reset
                    ? null
                    : () => setState(() {
                        _reset = true;
                        _image = null;
                      }),
                child: Text(_reset ? 'Из проекта' : 'Из проекта по умолчанию'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _color,
            enabled: !_busy,
            autocorrect: false,
            maxLength: 7,
            decoration: const InputDecoration(
              labelText: 'Цвет полоски',
              hintText: '#RRGGBB',
              counterText: '',
            ),
            onChanged: (_) => setState(() {}),
          ),
          Wrap(
            children: [
              for (final hex in [
                '#459C78',
                '#79BBCF',
                '#C87256',
                '#D6AF57',
                '#9786CB',
                '#DA759E',
              ])
                IconButton(
                  tooltip: hex,
                  visualDensity: VisualDensity.compact,
                  onPressed: _busy
                      ? null
                      : () => setState(() => _color.text = hex),
                  icon: Icon(
                    _color.text.toUpperCase() == hex
                        ? Icons.check_circle
                        : Icons.circle,
                    color: Color(int.parse('ff${hex.substring(1)}', radix: 16)),
                  ),
                ),
              IconButton(
                tooltip: 'Цвет темы',
                visualDensity: VisualDensity.compact,
                onPressed: _busy ? null : () => setState(() => _color.clear()),
                icon: const Icon(Icons.block),
              ),
            ],
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed:
            _busy ||
                (!_reset &&
                    _image == null &&
                    _color.text.trim().toUpperCase() == _original)
            ? null
            : _save,
        child: Text(_busy ? 'Сохранение…' : 'Сохранить'),
      ),
    ],
  );

  @override
  void dispose() {
    _color.dispose();
    super.dispose();
  }
}
