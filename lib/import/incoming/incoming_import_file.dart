// خطة الاستيراد، المرحلة 5: ملف يصل من خارج التطبيق.
//
// قناة واحدة `naboo/shared_file` في الأنظمة الثلاثة:
// - أندرويد: «مشاركة» أو «فتح بواسطة» من واتساب ومدير الملفات
//   (SharedFileChannel.kt ينسخه إلى المؤقت).
// - آيفون: «فتح في نابو» (SharedFilePlugin في AppDelegate.swift).
// - ويندوز: «فتح بواسطة» (main.cpp؛ والنسخة الثانية ترسل المسار للمفتوحة).
// الجانب الأصلي يحفظ المسار وينبّه بـ onFile، ونحن نسحبه بـ takePending فلا
// يضيع ملف وصل قبل الدخول. نسخ المؤقت تُحذف بعد قراءتها؛ ملف ويندوز ملك
// المستخدم فلا يُمس.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../utils/app_logger.dart';
import 'incoming_file_io_stub.dart'
    if (dart.library.io) 'incoming_file_io.dart'
    as io;

/// ملف جاهز لمعالج الاستيراد.
class ImportIncomingFile {
  const ImportIncomingFile(this.bytes, this.name);

  final Uint8List bytes;
  final String name;
}

class IncomingImportFiles {
  IncomingImportFiles._();

  static final instance = IncomingImportFiles._();

  static const channel = MethodChannel('naboo/shared_file');
  static const maxBytes = 25 * 1024 * 1024;
  static const extensions = {
    'xlsx',
    'xlsm',
    'xls',
    'csv',
    'tsv',
    'txt',
    'db',
    'sqlite',
    'sqlite3',
    'docx',
    'ods',
    'htm',
    'html',
    'xml',
    'json',
    'vcf',
    'zip',
  };

  /// آخر ملف وصل ولم يُفتح بعد.
  final pending = ValueNotifier<ImportIncomingFile?>(null);

  bool _started = false;

  static bool isSupportedName(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return false;
    return extensions.contains(name.substring(dot + 1).toLowerCase());
  }

  static String baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? path : parts.last;
  }

  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.windows);

  Future<void> start() async {
    if (_started || !_supported) return;
    _started = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onFile') await _takePending();
      return null;
    });
    await _takePending();
  }

  Future<void> _takePending() async {
    String? path;
    try {
      path = await channel.invokeMethod<String>('takePending');
    } catch (e) {
      AppLogger.warn('IncomingImport', 'takePending: $e');
      return;
    }
    if (path == null || path.isEmpty) return;
    await takePath(
      path,
      // ويندوز يمرّر ملف المستخدم نفسه؛ أندرويد وآيفون نسخة في المؤقت.
      deleteAfter: defaultTargetPlatform != TargetPlatform.windows,
    );
  }

  @visibleForTesting
  Future<void> takePath(String path, {required bool deleteAfter}) async {
    final name = baseName(path);
    try {
      if (!isSupportedName(name)) return;
      final bytes = await io.readIncoming(path, maxBytes: maxBytes);
      if (bytes == null || bytes.isEmpty) return;
      pending.value = ImportIncomingFile(bytes, name);
    } catch (e) {
      AppLogger.warn('IncomingImport', 'read failed: $e');
    } finally {
      if (deleteAfter) await io.deleteQuietly(path);
    }
  }

  /// يأخذ الملف المنتظر مرة واحدة.
  ImportIncomingFile? consume() {
    final f = pending.value;
    pending.value = null;
    return f;
  }
}
