import 'dart:async';

import 'package:flutter/material.dart';

import '../data/api_client.dart';
import '../data/apk_build.dart';

class ApkCard extends StatefulWidget {
  const ApkCard({
    super.key,
    required this.api,
    required this.uri,
    required this.name,
  });
  final ApiClient api;
  final Uri uri;
  final String name;
  @override
  State<ApkCard> createState() => _ApkCardState();
}

class _ApkCardState extends State<ApkCard> with WidgetsBindingObserver {
  late ApkBuild buildInfo;
  String? _downloadMessage;
  bool _downloadFailed = false;
  Timer? _feedbackTimer;
  void _bind() {
    buildInfo = ApkBuild.forFile(widget.api, widget.uri);
    buildInfo.addListener(_paint);
    unawaited(buildInfo.prepare());
  }

  void _paint() {
    if (mounted) setState(() {});
  }

  void _refresh() => unawaited(buildInfo.refreshStatus());

  Future<void> _download() async {
    final model = buildInfo;
    _feedbackTimer?.cancel();
    setState(() => _downloadMessage = null);
    String message;
    var failed = false;
    try {
      final name = await model.download(widget.name);
      if (name == null) return;
      message = 'Сохранено в «Загрузки»: $name';
    } catch (error) {
      message = '$error';
      failed = true;
    }
    if (!mounted || !identical(model, buildInfo)) return;
    setState(() {
      _downloadMessage = message;
      _downloadFailed = failed;
    });
    _feedbackTimer = Timer(const Duration(seconds: 6), () {
      setState(() => _downloadMessage = null);
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ApkBuild.changes.addListener(_refresh);
    _bind();
  }

  @override
  void didUpdateWidget(covariant ApkCard old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api ||
        old.uri != widget.uri ||
        old.name != widget.name) {
      _feedbackTimer?.cancel();
      _downloadMessage = null;
      buildInfo.removeListener(_paint);
      _bind();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    buildInfo.removeListener(_paint);
    ApkBuild.changes.removeListener(_refresh);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = buildInfo;
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final message = b.busy ? null : _downloadMessage;
    final statusColor = (message != null ? _downloadFailed : b.error != null)
        ? colors.error
        : colors.onSurfaceVariant;
    final bytes = b.icon;
    final fallback = Icon(
      Icons.android_rounded,
      color: colors.primary,
      size: 31,
    );
    return Container(
      width: 410,
      margin: const EdgeInsets.symmetric(vertical: 5),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                height: 48,
                width: 48,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: bytes == null
                    ? fallback
                    : Image.memory(
                        bytes,
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => fallback,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      b.title ?? widget.name,
                      style: text.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (b.version != null)
                      Text(
                        'Версия ${b.version}',
                        style: text.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Скачать APK в «Загрузки»',
                onPressed: b.busy ? null : _download,
                icon: const Icon(Icons.download_outlined),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (b.busy)
            LinearProgressIndicator(value: b.progress?.clamp(0, 1).toDouble()),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Semantics(
                  liveRegion: message != null,
                  child: Text(
                    message ?? b.statusLabel,
                    style: text.bodySmall?.copyWith(color: statusColor),
                  ),
                ),
                if (b.cancellable)
                  TextButton(onPressed: b.cancel, child: const Text('Отмена'))
                else
                  FilledButton(
                    onPressed:
                        b.loading ||
                            b.busy ||
                            b.newerInstalled ||
                            b.installState == 'installing'
                        ? null
                        : b.install,
                    child: Text(b.actionLabel),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> showApkSheet(
  BuildContext context,
  ApiClient api,
  Uri uri,
  String name,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  useSafeArea: true,
  builder: (_) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: ApkCard(api: api, uri: uri, name: name),
    ),
  ),
);
