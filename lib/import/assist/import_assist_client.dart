// خطة الاستيراد، المرحلة 2: طلب اقتراح ربط الأعمدة من `import-assist`.
//
// يُرسل العناوين و20 سطراً فقط، وأرقام الهواتف الطويلة مخفية الوسط. يُستدعى
// بزر يضغطه صاحب المحل، لا تلقائياً، ولا إن طابق الملف قالباً محفوظاً.

import 'package:supabase_flutter/supabase_flutter.dart';

import '../raw_table.dart';

class AssistField {
  const AssistField(this.key, this.label, {this.required = false});

  final String key;
  final String label;
  final bool required;

  Map<String, Object?> toJson() => {
    'key': key,
    'label': label,
    'required': required,
  };
}

class AssistMatch {
  const AssistMatch(this.column, this.confidence);

  final int column;
  final double confidence;
}

class ImportAssistException implements Exception {
  const ImportAssistException(this.messageAr);

  final String messageAr;
}

class ImportAssistClient {
  ImportAssistClient._();

  static const sampleRows = 20;

  /// للاختبار.
  static Future<Map<String, dynamic>> Function(Map<String, Object?> body)?
  debugInvoke;

  /// يخفي وسط الأرقام الطويلة (هواتف، حسابات): «0770•••67».
  static String mask(String v) {
    final s = v.trim();
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 7) return s;
    return '${digits.substring(0, 4)}•••${digits.substring(digits.length - 2)}';
  }

  static Map<String, Object?> buildBody({
    required String entity,
    required RawTable table,
    required List<AssistField> fields,
  }) => {
    'op': 'map_columns',
    'entity': entity,
    'headers': table.headers,
    'rows': [
      for (final r in table.rows.take(sampleRows))
        [for (var c = 0; c < table.columnCount; c++) mask(r.cell(c) ?? '')],
    ],
    'fields': [for (final f in fields) f.toJson()],
  };

  static Future<Map<String, AssistMatch>> mapColumns({
    required String entity,
    required RawTable table,
    required List<AssistField> fields,
  }) async {
    final body = buildBody(entity: entity, table: table, fields: fields);
    Map<String, dynamic> res;
    try {
      final d = debugInvoke;
      if (d != null) {
        res = await d(body);
      } else {
        final r = await Supabase.instance.client.functions
            .invoke('import-assist', body: body)
            .timeout(const Duration(seconds: 30));
        res = Map<String, dynamic>.from(r.data as Map);
      }
    } on FunctionException catch (e) {
      final d = e.details;
      if (d is Map && d['messageAr'] is String) {
        throw ImportAssistException(d['messageAr'] as String);
      }
      throw const ImportAssistException(
        'تعذّر الوصول إلى المساعد. اربط الأعمدة يدوياً.',
      );
    } catch (_) {
      throw const ImportAssistException(
        'المساعد يحتاج اتصالاً بالإنترنت. اربط الأعمدة يدوياً.',
      );
    }
    if (res['error'] != null) {
      throw ImportAssistException(
        (res['messageAr'] as String?) ?? 'لم يقترح المساعد شيئاً.',
      );
    }
    final map = res['map'];
    final out = <String, AssistMatch>{};
    if (map is Map) {
      for (final e in map.entries) {
        final v = e.value;
        if (v is! Map) continue;
        final col = (v['col'] as num?)?.toInt();
        if (col == null || col < 0 || col >= table.columnCount) continue;
        out[e.key.toString()] = AssistMatch(
          col,
          ((v['confidence'] as num?)?.toDouble() ?? 0.5).clamp(0, 1),
        );
      }
    }
    return out;
  }
}
