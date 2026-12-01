import 'dart:io';
import 'dart:typed_data';

Future<Uint8List?> readIncoming(String path, {required int maxBytes}) async {
  final f = File(path);
  if (!await f.exists()) return null;
  if (await f.length() > maxBytes) return null;
  return f.readAsBytes();
}

Future<void> deleteQuietly(String path) async {
  try {
    await File(path).delete();
  } catch (_) {}
}
