// خطة الاستيراد، المرحلة 4: صفحات دفتر أو كشف (صور أو PDF) ← جدول.
//
// كل صفحة تُرسل صورةً إلى `import-assist` (read_page) وتعود جدولاً نصياً.
// الخلية غير الواضحة تبقى فارغة وتُعلَّم، والسطر المشطوب يُعلَّم ويُستبعد
// افتراضياً (دين مسدَّد عادة). صاحب المحل يراجع كل سطر بجانب صورته، ثم
// يتحول الجدول إلى CSV ويمر بالمعاينة والتراجع نفسيهما.

import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:supabase_flutter/supabase_flutter.dart';

class PageReadException implements Exception {
  const PageReadException(this.messageAr);

  final String messageAr;
}

/// صفحة واحدة: صورتها وما قُرئ منها.
class ReadPage {
  ReadPage(this.image);

  /// JPEG كما أُرسل (للعرض بجانب الأسطر).
  final Uint8List image;
  List<String> headers = const [];
  List<List<String>> rows = [];

  /// (سطر، عمود) غير واضح.
  Set<(int, int)> unclear = {};
  Set<int> crossed = {};

  /// أسطر استبعدها صاحب المحل (المشطوب يبدأ مستبعداً).
  Set<int> excluded = {};

  String? error;
  bool get done => error == null && headers.isNotEmpty;

  void apply(Map<String, dynamic> page) {
    headers = [for (final h in (page['headers'] as List? ?? [])) '$h'];
    rows = [
      for (final r in (page['rows'] as List? ?? []))
        [
          for (var c = 0; c < headers.length; c++)
            c < (r as List).length ? '${r[c]}' : '',
        ],
    ];
    unclear = {
      for (final u in (page['unclear'] as List? ?? []))
        if (u is List && u.length >= 2)
          ((u[0] as num).toInt(), (u[1] as num).toInt()),
    };
    crossed = {
      for (final x in (page['crossed'] as List? ?? [])) (x as num).toInt(),
    };
    // حماية من التخمين: النموذج أحياناً يضع «*» أو «?» مكان حرف لم يتبيّنه
    // (اختبار المحاكي 2026-12-01: «47500» المموّه رجع «*7500» بلا علامة).
    // خلية كهذه تُفرَّغ وتُعلَّم غير واضحة، فيكتبها صاحب المحل من الصورة.
    for (var r = 0; r < rows.length; r++) {
      for (var c = 0; c < rows[r].length; c++) {
        if (_guessMark.hasMatch(rows[r][c])) {
          rows[r][c] = '';
          unclear.add((r, c));
        }
      }
    }
    excluded = {...crossed};
    error = null;
  }

  static final _guessMark = RegExp(r'[*?؟…�]|\.\.\.');

  int get unclearLeft => unclear
      .where((u) => !excluded.contains(u.$1) && rows[u.$1][u.$2].isEmpty)
      .length;
}

abstract final class PageReader {
  /// أقصى صفحات في المرة: كل صفحة استدعاء من سقف 30 اليومي.
  static const maxPages = 20;

  /// أطول ضلع للصورة المرسلة: يكفي لقراءة خط اليد ويبقى تحت 3 ميغابايت.
  static const maxSide = 1800;

  /// للاختبار: بدل الخادم.
  static Future<Map<String, dynamic>> Function(Map<String, Object?> body)?
  debugInvoke;

  /// يصغّر الصورة ويحوّلها JPEG ويصحح دورانها. يعمل في عزلة (compute).
  static Uint8List prepareImage(Uint8List bytes) {
    img.Image? decoded;
    try {
      decoded = img.decodeImage(bytes);
    } catch (_) {
      decoded = null;
    }
    if (decoded == null) {
      throw const PageReadException('الصورة غير مقروءة. صوّر الصفحة مرة أخرى.');
    }
    var im = img.bakeOrientation(decoded);
    final side = im.width > im.height ? im.width : im.height;
    if (side > maxSide) {
      im = im.width >= im.height
          ? img.copyResize(im, width: maxSide)
          : img.copyResize(im, height: maxSide);
    }
    var q = 85;
    var out = img.encodeJpg(im, quality: q);
    while (out.length > 2900000 && q > 45) {
      q -= 15;
      out = img.encodeJpg(im, quality: q);
    }
    return Uint8List.fromList(out);
  }

  static Future<void> read(String entity, ReadPage page) async {
    final body = <String, Object?>{
      'op': 'read_page',
      'entity': entity,
      'image': 'data:image/jpeg;base64,${base64Encode(page.image)}',
    };
    Map<String, dynamic> res;
    try {
      final d = debugInvoke;
      if (d != null) {
        res = await d(body);
      } else {
        final r = await Supabase.instance.client.functions
            .invoke('import-assist', body: body)
            .timeout(const Duration(seconds: 120));
        res = Map<String, dynamic>.from(r.data as Map);
      }
    } on FunctionException catch (e) {
      final d = e.details;
      throw PageReadException(
        d is Map && d['messageAr'] is String
            ? d['messageAr'] as String
            : 'تعذّرت قراءة الصفحة. حاول مجدداً.',
      );
    } on PageReadException {
      rethrow;
    } catch (_) {
      throw const PageReadException('قراءة الصفحات تحتاج اتصالاً بالإنترنت.');
    }
    final p = res['page'];
    if (res['error'] != null || p is! Map) {
      throw PageReadException(
        (res['messageAr'] as String?) ?? 'تعذّرت قراءة الصفحة. حاول مجدداً.',
      );
    }
    page.apply(Map<String, dynamic>.from(p));
    if (page.headers.isEmpty) {
      throw const PageReadException('لم يُقرأ جدول في هذه الصفحة.');
    }
  }

  /// يجمع الصفحات المقروءة في CSV واحد (عناوين أعرض صفحة + عمود «الصفحة»).
  /// الأسطر المستبعدة لا تدخل.
  static String toCsv(List<ReadPage> pages) {
    final ok = [
      for (final p in pages)
        if (p.done) p,
    ];
    if (ok.isEmpty) return '';
    var headers = ok.first.headers;
    for (final p in ok) {
      if (p.headers.length > headers.length) headers = p.headers;
    }
    final b = StringBuffer('﻿');
    void line(List<String> cells) => b.writeln(cells.map(_csvCell).join(','));
    line([...headers, 'الصفحة']);
    for (var i = 0; i < pages.length; i++) {
      final p = pages[i];
      if (!p.done) continue;
      for (var r = 0; r < p.rows.length; r++) {
        if (p.excluded.contains(r)) continue;
        final row = p.rows[r];
        if (row.every((c) => c.trim().isEmpty)) continue;
        line([
          for (var c = 0; c < headers.length; c++) c < row.length ? row[c] : '',
          '${i + 1}',
        ]);
      }
    }
    return b.toString();
  }

  static String _csvCell(String v) {
    final s = v.replaceAll('\r', ' ').replaceAll('\n', ' ');
    return s.contains(RegExp(r'[",]')) ? '"${s.replaceAll('"', '""')}"' : s;
  }
}
