import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../data/chat_display_preferences.dart';
import '../data/chat_image_cache.dart';
import '../data/conversation_controller.dart';
import '../platform/svg_preview.dart';

class ChatImage extends StatefulWidget {
  const ChatImage({
    super.key,
    required this.controller,
    required this.uri,
    required this.name,
    this.local = true,
    this.compact = false,
    this.onError,
  });
  final ConversationController controller;
  final Uri uri;
  final String name;
  final bool local, compact;
  final void Function(Object)? onError;

  @override
  State<ChatImage> createState() => _ChatImageState();
}

class _ChatImageState extends State<ChatImage> {
  Object? _identity;
  bool _once = false;
  Future<ChatImageData>? _load;

  void _start(bool enabled) {
    final c = widget.controller;
    final id = c.threadId;
    final identity = (
      id,
      c.images.scope,
      c.archived,
      widget.uri,
      widget.local,
      enabled,
    );
    if (_identity != identity) {
      _identity = identity;
      _once = false;
      _load = null;
    }
    if (id != null && (enabled || _once)) {
      _load ??= c.images.load(
        id,
        widget.uri,
        local: widget.local,
        persist: !c.archived,
      );
    }
  }

  Widget _placeholder({bool error = false, ChatImageData? invalid}) =>
      Container(
        key: ValueKey(error ? 'image-error' : 'image-loading'),
        height: widget.compact ? 38 : 96,
        width: widget.compact ? 38 : 220,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        alignment: Alignment.center,
        child: error
            ? IconButton(
                tooltip: 'Повторить загрузку',
                onPressed: () async {
                  final thread = widget.controller.threadId;
                  if (invalid != null && thread != null) {
                    await widget.controller.images.discard(thread, invalid);
                  }
                  if (mounted) setState(() => _load = null);
                },
                icon: const Icon(Icons.refresh),
              )
            : Semantics(
                label: 'Загрузка изображения',
                child: const Icon(Icons.image_outlined),
              ),
      );

  void _open(ChatImageData data) {
    final c = widget.controller;
    final id = c.threadId!;
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Скачать файл',
                    icon: const Icon(Icons.download_outlined),
                    onPressed: () async {
                      try {
                        await FilePicker.saveFile(
                          fileName: widget.name,
                          bytes: await data.bytes(),
                        );
                      } catch (e) {
                        if (!mounted) return;
            if (widget.onError != null) {
                          widget.onError!(e);
                        } else if (context.mounted) {
                          ScaffoldMessenger.maybeOf(context)
                              ?.showSnackBar(SnackBar(content: Text('$e')));
                        }
                      }
                    },
                  ),
                  IconButton(
                    tooltip: 'Закрыть просмотр',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              Flexible(
                child: InteractiveViewer(
                  maxScale: 5,
                  child: _ImageContent(
                    data: data,
                    cache: c.images,
                    thread: id,
                    full: true,
                    placeholder: () => const SizedBox(height: 96),
                    error: () => const Text('Не удалось открыть изображение.'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller.display,
    builder: (context, _) {
      final enabled =
          widget.local ||
          widget.controller.display.enabled(ChatDisplayOption.externalImages);
      _start(enabled);
      if (!enabled && !_once) {
        return TextButton.icon(
          onPressed: () => setState(() => _once = true),
          icon: const Icon(Icons.image_outlined),
          label: Text('Показать: ${widget.name}'),
        );
      }
      return AnimatedSize(
        alignment: Alignment.topLeft,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: FutureBuilder<ChatImageData>(
          key: ValueKey(_identity),
          future: _load,
          builder: (context, snapshot) {
            if (snapshot.hasError) return _placeholder(error: true);
            final data = snapshot.data;
            if (data == null ||
                snapshot.connectionState != ConnectionState.done) {
              return _placeholder();
            }
            return Semantics(
              label: widget.name,
              button: true,
              child: InkWell(
                onTap: () => _open(data),
                child: ConstrainedBox(
                  constraints: widget.compact
                      ? const BoxConstraints.tightFor(width: 38, height: 38)
                      : const BoxConstraints(maxWidth: 540, maxHeight: 420),
                  child: _ImageContent(
                    data: data,
                    cache: widget.controller.images,
                    thread: widget.controller.threadId!,
                    placeholder: () => _placeholder(),
                    error: () => _placeholder(error: true, invalid: data),
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );
}

class _ImageContent extends StatefulWidget {
  const _ImageContent({
    required this.data,
    required this.cache,
    required this.thread,
    required this.placeholder,
    required this.error,
    this.full = false,
  });
  final ChatImageData data;
  final ChatImageCache cache;
  final String thread;
  final bool full;
  final Widget Function() placeholder, error;
  @override
  State<_ImageContent> createState() => _ImageContentState();
}

class _ImageContentState extends State<_ImageContent> {
  ImageProvider? _provider;
  Future<Uint8List>? _svg;

  void _resolve() {
    _svg = widget.data.svg ? widget.data.bytes() : null;
    _provider = _svg == null
        ? widget.cache.provider(
            widget.thread,
            widget.data,
            widget.full ? 2400 : 960,
          )
        : null;
  }

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _ImageContent old) {
    super.didUpdateWidget(old);
    if (!identical(widget.data, old.data) || widget.full != old.full) {
      if (old.data.file == null) _provider?.evict();
      _resolve();
    }
  }

  @override
  void dispose() {
    if (widget.data.file == null) _provider?.evict();
    super.dispose();
  }

  Widget _fade(Widget child) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180),
    builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    if (_svg != null) {
      return FutureBuilder<Uint8List>(
        future: _svg,
        builder: (_, snapshot) {
          if (snapshot.hasError) return widget.error();
          final bytes = snapshot.data;
          if (bytes == null) return widget.placeholder();
          final source = utf8.decode(
            bytes.take(4096).toList(),
            allowMalformed: true,
          );
          final match = RegExp(
            r'viewBox\s*=\s*.\s*[-+.\deE]+[\s,]+[-+.\deE]+[\s,]+([-+.\deE]+)[\s,]+([-+.\deE]+)',
          ).firstMatch(source);
          final width = double.tryParse(match?.group(1) ?? '');
          final height = double.tryParse(match?.group(2) ?? '');
          final ratio =
              width != null &&
                  height != null &&
                  width > 0 &&
                  height > 0 &&
                  (width / height).isFinite
              ? width / height
              : 4 / 3;
          return _fade(
            AspectRatio(
              aspectRatio: ratio,
              child: SvgPreview(bytes: bytes),
            ),
          );
        },
      );
    }
    return Image(
      image: _provider!,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, _) =>
          frame == null ? widget.placeholder() : _fade(child),
      errorBuilder: (_, _, _) => widget.error(),
    );
  }
}
