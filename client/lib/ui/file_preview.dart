import 'package:flutter/material.dart';

import 'dart:convert';

import '../data/api_client.dart';
import 'chat_image.dart';
import 'apk_card.dart';
import 'package:flutter/foundation.dart';
import '../platform/svg_preview.dart';
import '../platform/transport.dart' as transport;

import '../data/conversation_controller.dart';

bool _workspaceUri(Uri uri) => ['', 'file', 'sandbox'].contains(uri.scheme) ||
    RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(Uri.decodeFull(uri.toString()));

Uri workspaceFileUri(
  ConversationController controller,
  String path, {
  bool download = false,
}) => controller.api.uri('/api/threads/${controller.threadId}/file', {
  'path': path,
  if (download) 'download': 'true',
});

String? workspaceLinkPath(String href) {
  try {
    final uri = Uri.tryParse(href);
    if (uri == null || !_workspaceUri(uri)) return null;
    return Uri.decodeFull(href).replaceFirst(RegExp(r'#L?\d+.*$'), '')
        .replaceFirst(RegExp(r':\d+(?::\d+)?$'), '');
  } on ArgumentError { return null; } on FormatException { return null; }
}

Future<void> openConversationLink(
  BuildContext context,
  ConversationController controller,
  String href,
  void Function(Object) onError,
) async {
  final path = workspaceLinkPath(href);
  if (path == null) return;
  final name = path.replaceAll('\\','/').split('/').last;
  await showFilePreview(
    context,
    controller,
    workspaceFileUri(controller, path),
    name,
    onError,
    downloadUri: workspaceFileUri(controller, path, download: true),
  );
}

bool isInstallableApk(String name) =>
    defaultTargetPlatform == TargetPlatform.android && name.toLowerCase().endsWith('.apk');

Future<void> openAttachment(BuildContext context, ConversationController controller, JsonMap file) {
  final name = file['name'] as String;
  if (!isInstallableApk(name)) return controller.download(file);
  final id = Uri.encodeComponent(file['id'] as String);
  return showApkSheet(context, controller.api, controller.api.uri('/api/attachments/$id'), name);
}

Future<void> showFilePreview(
  BuildContext context,
  ConversationController controller,
  Uri uri,
  String name,
  void Function(Object) onError, {
  Uri? downloadUri,
}) => isInstallableApk(name) ? showApkSheet(context, controller.api, downloadUri ?? uri, name) : showDialog<void>(
  context: context,
  builder: (_) => _FileDialog(
    controller: controller,
    uri: uri,
    downloadUri: downloadUri ?? uri,
    name: name,
    onError: onError,
  ),
);

class _FileDialog extends StatefulWidget {
  const _FileDialog({
    required this.controller,
    required this.uri,
    required this.downloadUri,
    required this.name,
    required this.onError,
  });
  final ConversationController controller;
  final Uri uri, downloadUri;
  final String name;
  final void Function(Object) onError;
  @override
  State<_FileDialog> createState() => _FileDialogState();
}

class _FileDialogState extends State<_FileDialog> {
  late final _file = widget.controller.api.getFile(widget.uri);
  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(16),
    child: SizedBox(
      width: 960,
      height: MediaQuery.sizeOf(context).height * .8,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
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
                      await transport.downloadFile(
                        widget.downloadUri,
                        widget.controller.api.token,
                        widget.name,
                      );
                    } catch (e) {
                      widget.onError(e);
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
            const SizedBox(height: 12),
            Expanded(
              child: FutureBuilder(
                future: _file,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Center(child: Text(snapshot.error.toString()));
                  }
                  final file = snapshot.data;
                  if (file == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  final type = file.headers['content-type'] ?? '';
                  if (type.contains('image/svg+xml')) {
                    return SvgPreview(bytes: file.bodyBytes);
                  }
                  if (type.startsWith('image/')) {
                    return InteractiveViewer(
                      child: Center(
                        child: Image.memory(
                          file.bodyBytes,
                          fit: BoxFit.contain,
                        ),
                      ),
                    );
                  }
                  if (type.startsWith('text/') || type.contains('json')) {
                    return SingleChildScrollView(
                      child: SelectableText(
                        utf8.decode(
                          file.bodyBytes.take(1024 * 1024).toList(),
                          allowMalformed: true,
                        ),
                      ),
                    );
                  }
                  return const Center(child: Text('Скачайте файл, чтобы открыть его.'));
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class MediaPreview extends StatelessWidget {
  const MediaPreview({super.key, required this.controller, required this.media, required this.onError});
  final ConversationController controller;
  final JsonMap media;
  final void Function(Object) onError;
  @override
  Widget build(BuildContext context) {
    final external = media['externalUrl'] as String?;
    return ChatImage(controller:controller, local:external==null, onError:onError,
      uri:external==null ? controller.api.uri('/api/media/${media['id']}') : Uri.parse(external),
      name:media['name'] as String? ?? 'Изображение');
  }
}

class ConversationImage extends StatelessWidget {
  const ConversationImage({super.key, required this.controller, required this.source, required this.name, required this.onError});
  final ConversationController controller;
  final Uri source;
  final String name;
  final void Function(Object) onError;
  @override
  Widget build(BuildContext context) {
    final local=_workspaceUri(source);
    if (!local && !['https','http'].contains(source.scheme)) return const Text('Этот адрес изображения не поддерживается.');
    return ChatImage(controller:controller, local:local, name:name, onError:onError,
      uri:local ? workspaceFileUri(controller,Uri.decodeFull(source.toString())) : source);
  }
}

class AttachmentPreview extends StatelessWidget {
  const AttachmentPreview({super.key, required this.controller, required this.id, required this.name, this.compact=false});
  final ConversationController controller;
  final String id, name;
  final bool compact;
  @override
  Widget build(BuildContext context) => ChatImage(controller:controller, name:name,
    uri:controller.api.uri('/api/attachments/$id', {'preview':'true'}), compact:compact);
}
