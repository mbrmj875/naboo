import 'dart:convert';
import 'dart:typed_data';

import '../committer.dart';
import '../product_preview.dart';

/// ملف CSV بالأسطر التي لم تدخل وسبب كل سطر، ليصلحها صاحب المحل في Excel
/// ثم يستوردها مرة ثانية. يبدأ بـ BOM حتى يقرأ Excel العربية صحيحة.
Uint8List rejectedRowsCsv(
  ImportPreview preview, {
  List<ImportCommitFailure> failures = const [],
}) {
  final headers = preview.table.headers;
  final failed = {for (final f in failures) f.sourceRow: f.reasonAr};
  final out = StringBuffer('﻿');
  void line(List<String?> cells) {
    out.writeln(cells.map(_csvCell).join(','));
  }

  line(['رقم السطر', 'السبب', ...headers]);
  for (final r in preview.rows) {
    final String? why;
    if (r.action == PreviewAction.reject) {
      why = r.reject == null ? 'مرفوض' : rejectReasonAr(r.reject!);
    } else {
      why = failed[r.sourceRow];
    }
    if (why == null) continue;
    line(['${r.sourceRow}', why, for (final h in headers) r.raw[h]]);
  }
  return Uint8List.fromList(utf8.encode(out.toString()));
}

/// عدد الأسطر التي تدخل الملف أعلاه.
int rejectedRowsCount(
  ImportPreview preview, {
  List<ImportCommitFailure> failures = const [],
}) {
  final failed = {for (final f in failures) f.sourceRow};
  return preview.rows
      .where(
        (r) => r.action == PreviewAction.reject || failed.contains(r.sourceRow),
      )
      .length;
}

String _csvCell(String? v) {
  final s = v ?? '';
  if (s.contains(',') ||
      s.contains('"') ||
      s.contains('\n') ||
      s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}
