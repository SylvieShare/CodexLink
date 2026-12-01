import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/api_client.dart';
import '../data/conversation_controller.dart';
import 'file_preview.dart';
import 'apk_card.dart';

import 'package:markdown/markdown.dart' as md;

import 'markdown_image_run.dart';

/// Render raw protocol text with the same Markdown rules during and after a turn.
/// Coalesce streamed changes so several deltas can share one parse and layout.
class AssistantMarkdown extends StatefulWidget {
  const AssistantMarkdown({
    super.key,
    required this.text,
    required this.streaming,
    required this.controller,
    required this.onError,
  });
  final String text;
  final bool streaming;
  final ConversationController controller;
  final void Function(Object) onError;

  @override
  State<AssistantMarkdown> createState() => _AssistantMarkdownState();
}

class _AssistantMarkdownState extends State<AssistantMarkdown> {
  late String _visible = widget.text;
  late MarkdownStyleSheet _style;
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    _style = MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: TextStyle(fontSize: 16, height: 1.65, color: colors.onSurface),
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: 13,
        backgroundColor: colors.surfaceContainerHigh,
      ),
      codeblockDecoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant AssistantMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.streaming || !oldWidget.streaming || _visible.isEmpty) {
      _timer?.cancel();
      _timer = null;
      _visible = widget.text;
    } else if (_visible != widget.text && _timer == null) {
      final delay = widget.text.length > 20000 ? 220 : 100;
      _timer = Timer(Duration(milliseconds: delay), () {
        _timer = null;
        if (_visible != widget.text) setState(() => _visible = widget.text);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_visible.isEmpty && widget.streaming) {
      return SelectableText('Обработка…', style: _style.p);
    }
    return MarkdownBody(
      data: _visible,
      blockSyntaxes: const [ImageRunSyntax()],
      inlineSyntaxes: [if (defaultTargetPlatform == TargetPlatform.android) _ApkLinkSyntax()],
      builders: {
        'image-run': ImageParagraphBuilder(widget.controller, widget.onError),
        'apk-card': _ApkLinkBuilder(widget.controller),
      },
      selectable: true,
      styleSheet: _style,
      imageBuilder: (uri, title, alt) => ConversationImage(
        controller: widget.controller,
        source: uri,
        name: alt ?? title ?? 'Изображение',
        onError: widget.onError,
      ),
      onTapLink: (_, href, _) async {
        final uri = Uri.tryParse(href ?? '');
        if (uri != null && ['https', 'http'].contains(uri.scheme)) {
          if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            if (mounted) {
              widget.onError(const ApiError('Не удалось открыть ссылку.'));
            }
          }
        } else if (href != null) {
          await openConversationLink(
            context,
            widget.controller,
            href,
            widget.onError,
          );
        }
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class _ApkLinkSyntax extends md.LinkSyntax {
  @override
  Iterable<md.Node>? close(
    md.InlineParser parser,
    md.SimpleDelimiter opener,
    md.Delimiter? closer, {
    String? tag,
    required List<md.Node> Function() getChildren,
  }) {
    final nodes = super.close(
      parser,
      opener,
      closer,
      tag: tag,
      getChildren: getChildren,
    );
    return nodes?.map((node) {
      if (node is md.Element && node.tag == 'a') {
        final path = workspaceLinkPath(node.attributes['href'] ?? '');
        if (path != null && isInstallableApk(path)) {
          return md.Element.empty('apk-card')..attributes['path'] = path;
        }
      }
      return node;
    }).toList();
  }
}

class _ApkLinkBuilder extends MarkdownElementBuilder {
  _ApkLinkBuilder(this.controller);
  final ConversationController controller;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final path = element.attributes['path']!;
    return ApkCard(
      api: controller.api,
      uri: workspaceFileUri(controller, path, download: true),
      name: path.replaceAll('\\\\', '/').split('/').last,
    );
  }
}
