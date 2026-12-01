import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/expense.dart';
import '../../services/database_helper.dart';
import '../../utils/simple_xlsx.dart';

final _xDay = DateFormat('yyyy-MM-dd', 'en');

/// تصدير المصروفات إلى ملف Excel حقيقي (xlsx) ومشاركته.
class ExpensesExport {
  ExpensesExport._();

  static const headers = <String>[
    'التاريخ',
    'التصنيف',
    'الوصف',
    'المبلغ',
    'منه في كلفة البضاعة',
    'الحالة',
    'من أين دُفع',
    'المورد / الموظف',
    'تاريخ الاستحقاق',
    'تاريخ الدفع',
    'سجّله',
  ];

  static List<Object?> rowOf(ExpenseEntry e) => [
        _xDay.format(e.occurredAt),
        e.categoryName,
        e.description,
        e.amount,
        e.capitalizedAmount > 0 ? e.capitalizedAmount : null,
        e.isPending ? 'مستحق' : 'مدفوع',
        // المستحق لم يُدفع بعد، فلا مصدر دفع له.
        e.isPending ? null : ExpensePaySource.label(e.paymentSource),
        e.supplierName.isNotEmpty ? e.supplierName : e.employeeName,
        e.dueDate == null ? null : _xDay.format(e.dueDate!),
        e.paidAt == null ? null : _xDay.format(e.paidAt!),
        e.createdByName,
      ];

  static Uint8List buildXlsx(List<ExpenseEntry> items) => SimpleXlsx.build(
        sheetName: 'المصروفات',
        headers: headers,
        rows: [for (final e in items) rowOf(e)],
        columnWidths: const [12, 16, 30, 14, 16, 9, 14, 20, 14, 14, 14],
      );

  static String fileName(DateTime from, DateTime to) =>
      'expenses_${_xDay.format(from)}_${_xDay.format(to)}.xlsx';

  /// يبني الملف للفترة (كل الحالات) ويفتح نافذة المشاركة.
  static Future<void> shareXlsx(
    BuildContext context, {
    required DateTime from,
    required DateTime to,
    int? categoryId,
    String? status,
    String? paySource,
    String? query,
  }) async {
    final rows = await DatabaseHelper().getExpenses(
      from: from,
      to: to,
      categoryId: categoryId,
      status: status,
      paySource: paySource,
      query: query,
      limit: 100000,
    );
    final items = rows.map(ExpenseEntry.fromJoinedRow).toList();
    final bytes = buildXlsx(items);
    final name = fileName(from, to);
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              bytes,
              name: name,
              mimeType:
                  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
            ),
          ],
          fileNameOverrides: [name],
        ),
      );
    } catch (_) {
      // نظام بلا نافذة مشاركة: يُحفظ في التنزيلات ويُقال أين.
      final dir = await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      await f.writeAsBytes(bytes);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('حُفظ الملف: ${f.path}')),
      );
    }
  }
}
