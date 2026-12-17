import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../models/print_settings_data.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/permissions_provider.dart';
import '../../../services/effective_store_branding.dart';
import '../../../services/permission_service.dart';
import '../../../theme/design_tokens.dart';
import '../../../utils/iraqi_currency_format.dart';
import 'products_export.dart';

/// سعر الشراء في الملف: للمالك ومن عنده «إضافة وتعديل المنتجات».
bool canSeeBuyPrice(BuildContext context) {
  try {
    if (context.read<AuthProvider>().isOwner) return true;
  } catch (_) {}
  try {
    return context.read<PermissionsProvider>().can(
      PermissionKeys.inventoryProductsManage,
    );
  } catch (_) {
    return false;
  }
}

/// نافذة «طباعة وتصدير»: طباعة، PDF، Excel. [resolveIds] تُستدعى بعد
/// الاختيار فقط (قد تكون «كل المطابق»).
Future<void> showProductsExportSheet(
  BuildContext context, {
  required int count,
  required Future<List<int>> Function() resolveIds,
  required String scopeLabel,
}) async {
  final f = await showModalBottomSheet<ProductsExportFormat>(
    context: context,
    showDragHandle: true,
    backgroundColor: Theme.of(context).brightness == Brightness.dark
        ? AppColors.primary
        : Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _ExportSheet(count: count, scopeLabel: scopeLabel),
  );
  if (f == null || !context.mounted) return;
  await runProductsExport(context, f, resolveIds: resolveIds);
}

Future<void> runProductsExport(
  BuildContext context,
  ProductsExportFormat f, {
  required Future<List<int>> Function() resolveIds,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final showBuy = canSeeBuyPrice(context);
  // اسم الفرع وشعاره إن كان للموظف فرع، وإلا بيانات المحل.
  PrintSettingsData? branding;
  try {
    branding = await EffectiveStoreBranding.resolveFromContext(context);
  } catch (_) {}
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.all(16),
      duration: const Duration(seconds: 20),
      content: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Text(
            f == ProductsExportFormat.print ? 'تجهيز الطباعة…' : 'تجهيز الملف…',
          ),
        ],
      ),
    ),
  );
  String? msg;
  var error = false;
  try {
    final ids = await resolveIds();
    final doc = await ProductsExport.prepare(
      ids,
      showBuy: showBuy,
      branding: branding,
    );
    if (doc.rows.isEmpty) {
      msg = 'لا منتجات للتصدير';
      error = true;
    } else if (f == ProductsExportFormat.print) {
      msg = await ProductsExport.printDoc(doc);
      error = msg != null;
    } else {
      final saved = await ProductsExport.share(doc, f);
      if (saved != null) msg = 'حُفظ الملف: $saved';
    }
  } catch (e) {
    msg = 'تعذّر التصدير: $e';
    error = true;
  }
  messenger.hideCurrentSnackBar();
  if (msg != null) {
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(16),
        backgroundColor: error ? Colors.red.shade700 : null,
        content: Text(msg),
      ),
    );
  }
}

class _ExportSheet extends StatelessWidget {
  const _ExportSheet({required this.count, required this.scopeLabel});
  final int count;
  final String scopeLabel;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.white : const Color(0xFF0F172A);
    final muted = dark ? Colors.white70 : const Color(0xFF64748B);
    final tile = dark ? AppColors.primaryDark : const Color(0xFFF8FAFC);
    final border = dark ? Colors.white12 : const Color(0xFFE2E8F0);
    Widget option(
      ProductsExportFormat f,
      IconData icon,
      Color c,
      String title,
      String sub,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: tile,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: border),
        ),
        child: InkWell(
          key: ValueKey('export-${f.name}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => Navigator.pop(context, f),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: c.withValues(alpha: .14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: c),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: fg,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(sub, style: TextStyle(fontSize: 12, color: muted)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: muted),
              ],
            ),
          ),
        ),
      ),
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'طباعة وتصدير',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: fg,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '$scopeLabel · ${IraqiCurrencyFormat.formatInt(count)} منتج، '
                'بشعار المحل',
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
              const SizedBox(height: 14),
              option(
                ProductsExportFormat.print,
                Icons.print_rounded,
                AppColors.accentGold,
                'طباعة',
                'على طابعة الجهاز بمقاس ورقها',
              ),
              option(
                ProductsExportFormat.pdf,
                Icons.picture_as_pdf_rounded,
                AppSemanticColors.danger,
                'ملف PDF',
                'جدول A4 للمشاركة أو الحفظ',
              ),
              option(
                ProductsExportFormat.xlsx,
                Icons.table_chart_rounded,
                AppSemanticColors.success,
                'ملف Excel',
                'جدول يُفتح في Excel ويُعدَّل',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
