import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../data/conversation_controller.dart';
import 'file_preview.dart';
import 'image_run.dart';

List<md.Element>? _images(Iterable<md.Node> children) {
  final images = <md.Element>[];
  for (final node in children) {
    if (node is md.Text && node.text.trim().isEmpty) continue;
    if (node is md.Element && node.tag == 'br') continue;
    if (node is! md.Element ||
        node.tag != 'img' ||
        node.attributes['src'] == null) {
      return null;
    }
    images.add(node);
  }
  return images.isEmpty ? null : images;
}

/// Treat consecutive standalone image paragraphs as one paragraph. Leave syntax
/// recognition, escaped destinations and alt text to the normal Markdown parser.
class ImageRunSyntax extends md.BlockSyntax {
  const ImageRunSyntax();
  @override
  RegExp get pattern => RegExp(r'^ {0,3}!\[');
  @override
  bool canEndBlock(md.BlockParser parser) {
    if (!canParse(parser)) return false;
    final first = _images(parser.document.parseInline(parser.current.content.trim()));
    if (first == null) return false;
    if (first.length >= 2) return true;
    for (var i = 1; ; i++) {
      final next = parser.peek(i)?.content.trim();
      if (next == null) return false;
      if (next.isEmpty) continue;
      return pattern.hasMatch(next) && _images(parser.document.parseInline(next)) != null;
    }
  }
  @override
  md.Node? parse(md.BlockParser parser) {
    final images = <md.Node>[];
    var consumed = 0;
    for (var i = 0; ; i++) {
      final line = parser.peek(i)?.content;
      if (line == null) break;
      if (line.trim().isEmpty) continue;
      if (!pattern.hasMatch(line)) break;
      final found = _images(parser.document.parseInline(line.trim()));
      if (found == null) break;
      images.addAll(found);
      consumed = i + 1;
    }
    if (images.length < 2) return null;
    for (var i = 0; i < consumed; i++) {
      parser.advance();
    }
    return md.Element('image-run', images);
  }
}

class ImageParagraphBuilder extends MarkdownElementBuilder {
  ImageParagraphBuilder(this.controller, this.onError);
  final ConversationController controller;
  final void Function(Object) onError;
  @override
  bool isBlockElement() => true;
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final images = _images(element.children ?? const []);
    if (images == null || images.length < 2) return null;
    return ImageRun(
      images: [
        for (final image in images)
          ConversationImage(
            controller: controller,
            source: Uri.parse(image.attributes['src']!),
            name:
                image.attributes['alt'] ??
                image.attributes['title'] ??
                'Изображение',
            onError: onError,
          ),
      ],
    );
  }
}
