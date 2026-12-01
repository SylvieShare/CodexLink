import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Read the header only. No decoded bitmap is held by the geometry index.
Future<ui.Size?> imageDimensions(File? file, Uint8List? bytes, bool svg) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    if (svg) {
      final header = BytesBuilder(copy: false);
      if (bytes != null) {
        header.add(bytes.sublist(0, bytes.length.clamp(0, 8192)));
      } else {
        final handle = await file!.open();
        try {
          header.add(await handle.read(8192));
        } finally {
          await handle.close();
        }
      }
      final text = utf8.decode(header.takeBytes(), allowMalformed: true);
      final match = RegExp(
        r'viewBox\s*=\s*.\s*[-+.\deE]+[\s,]+[-+.\deE]+[\s,]+([-+.\deE]+)[\s,]+([-+.\deE]+)',
      ).firstMatch(text);
      final w = double.tryParse(match?.group(1) ?? '');
      final h = double.tryParse(match?.group(2) ?? '');
      final ratio = w != null && h != null && w > 0 && h > 0 && (w / h).isFinite
          ? w / h
          : 4 / 3;
      return ratio >= 1
          ? ui.Size(540, (540 / ratio).round().clamp(1, 540).toDouble())
          : ui.Size((420 * ratio).round().clamp(1, 420).toDouble(), 420);
    }
    buffer = file == null
        ? await ui.ImmutableBuffer.fromUint8List(bytes!)
        : await ui.ImmutableBuffer.fromFilePath(file.path);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    return ui.Size(descriptor.width.toDouble(), descriptor.height.toDouble());
  } catch (_) {
    return null;
  } finally {
    descriptor?.dispose();
    buffer?.dispose();
  }
}
