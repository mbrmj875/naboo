// خطة الاستيراد، المرحلة 5: رفع ملف من الكمبيوتر برمز QR (الخادم:
// migrations/20261205_import_upload.sql).

import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'incoming_import_file.dart';

class QrUploadException implements Exception {
  const QrUploadException(this.messageAr);

  final String messageAr;
}

enum QrUploadState { waiting, ready, expired, gone }

class QrUploadStatus {
  const QrUploadStatus(this.state, {this.path, this.fileName, this.expiresAt});

  final QrUploadState state;
  final String? path;
  final String? fileName;
  final DateTime? expiresAt;

  static QrUploadStatus fromJson(Map<String, dynamic> j) {
    final s = j['state'];
    final state = switch (s) {
      'waiting' => QrUploadState.waiting,
      'ready' => QrUploadState.ready,
      'expired' => QrUploadState.expired,
      _ => QrUploadState.gone,
    };
    return QrUploadStatus(
      state,
      path: j['path'] as String?,
      fileName: j['file_name'] as String?,
      expiresAt: DateTime.tryParse('${j['expires_at'] ?? ''}'),
    );
  }
}

class QrUploadClient {
  QrUploadClient._();

  static const bucket = 'import-uploads';
  static const pageHost = 'naboo.fun/u';

  static String pageUrl(String code) => 'https://$pageHost/#$code';

  /// للاختبار: بدل الخادم.
  static QrUploadBackend? debugBackend;

  static QrUploadBackend get _b => debugBackend ?? _SupabaseBackend();

  static Future<({String code, DateTime expiresAt})> create() async {
    Map<String, dynamic> r;
    try {
      r = await _b.rpc('import_upload_create', const {});
    } catch (_) {
      throw const QrUploadException(
        'الرفع من الكمبيوتر يحتاج اتصالاً بالإنترنت.',
      );
    }
    if (r['error'] == 'rate') {
      throw const QrUploadException(
        'طلبت رموزاً كثيرة خلال ساعة. انتظر قليلاً ثم حاول.',
      );
    }
    final code = r['code'] as String?;
    if (code == null) {
      throw const QrUploadException('تعذّر إنشاء الرمز. حاول مجدداً.');
    }
    return (
      code: code,
      expiresAt:
          DateTime.tryParse('${r['expires_at']}') ??
          DateTime.now().add(const Duration(minutes: 15)),
    );
  }

  static Future<QrUploadStatus> status(String code) async =>
      QrUploadStatus.fromJson(
        await _b.rpc('import_upload_status', {'p_code': code}),
      );

  /// ينزّل الملف ثم يحذفه من الخادم ويغلق الرمز.
  static Future<ImportIncomingFile> take(
    String code,
    QrUploadStatus s,
  ) async {
    final path = s.path;
    if (path == null) {
      throw const QrUploadException('الملف لم يعد موجوداً. ارفعه مجدداً.');
    }
    Uint8List bytes;
    try {
      bytes = await _b.download(path);
    } catch (_) {
      throw const QrUploadException('تعذّر تنزيل الملف. حاول مجدداً.');
    }
    // الحذف لا يمنع المتابعة: ما يبقى يحذفه الخادم خلال 24 ساعة.
    try {
      await _b.remove(path);
    } catch (_) {}
    try {
      await _b.rpc('import_upload_consume', {'p_code': code});
    } catch (_) {}
    final name = (s.fileName ?? '').trim();
    return ImportIncomingFile(
      bytes,
      name.isEmpty ? IncomingImportFiles.baseName(path) : name,
    );
  }
}

abstract class QrUploadBackend {
  Future<Map<String, dynamic>> rpc(String fn, Map<String, dynamic> params);
  Future<Uint8List> download(String path);
  Future<void> remove(String path);
}

class _SupabaseBackend implements QrUploadBackend {
  SupabaseClient get _c => Supabase.instance.client;

  @override
  Future<Map<String, dynamic>> rpc(
    String fn,
    Map<String, dynamic> params,
  ) async {
    final r = await _c
        .rpc<dynamic>(fn, params: params)
        .timeout(const Duration(seconds: 15));
    return r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
  }

  @override
  Future<Uint8List> download(String path) => _c.storage
      .from(QrUploadClient.bucket)
      .download(path)
      .timeout(const Duration(seconds: 60));

  @override
  Future<void> remove(String path) async {
    await _c.storage.from(QrUploadClient.bucket).remove([path]);
  }
}
