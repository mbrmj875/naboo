import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../services/product_repository.dart';
import '../../../theme/design_tokens.dart';
import '../../../utils/iraqi_currency_format.dart';

/// شريط أعلى قائمة المنتجات في وضع التحديد
/// (docs/specs/products_bulk_select_study_ar.md).
class ProductSelectionBar extends StatelessWidget
    implements PreferredSizeWidget {
  const ProductSelectionBar({
    super.key,
    required this.selected,
    required this.matchedTotal,
    required this.allChecked,
    required this.showingHidden,
    required this.busy,
    required this.onClose,
    required this.onToggleAll,
    required this.onAction,
    this.onExport,
  });

  final int selected;
  final int matchedTotal;
  final bool allChecked;

  /// التصفية «معطّل»: الإجراء استرجاع بدل حذف.
  final bool showingHidden;
  final bool busy;
  final VoidCallback onClose;
  final VoidCallback onToggleAll;
  final VoidCallback onAction;

  /// «طباعة وتصدير» المحدد (docs/specs/products_export_plan_ar.md).
  final VoidCallback? onExport;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? AppColors.primary : Colors.white;
    final fg = dark ? Colors.white : const Color(0xFF0F172A);
    final muted = dark ? Colors.white70 : const Color(0xFF64748B);
    final actColor = showingHidden
        ? AppSemanticColors.success
        : AppSemanticColors.danger;
    final tristate = selected > 0 && !allChecked;
    final narrow = MediaQuery.sizeOf(context).width < 560;
    return AppBar(
      backgroundColor: bg,
      foregroundColor: fg,
      elevation: 0,
      shape: Border(
        bottom: BorderSide(
          color: AppColors.accentGold.withValues(alpha: dark ? .35 : .5),
        ),
      ),
      // زر مكتوب لا علامة × وحدها: كانت تبدو «إغلاق الشاشة» فلم يجد المالك
      // طريق إلغاء التحديد.
      leadingWidth: narrow ? 62 : 132,
      leading: Tooltip(
        message: 'إلغاء التحديد (Esc)',
        child: _BarButton(
          key: const ValueKey('selection-cancel'),
          narrow: narrow,
          icon: Icons.close_rounded,
          label: narrow ? 'إلغاء' : 'إلغاء التحديد',
          color: fg,
          onPressed: onClose,
        ),
      ),
      titleSpacing: 0,
      title: Row(
        children: [
          Semantics(
            label: 'تحديد الكل',
            child: Checkbox(
              tristate: true,
              value: tristate ? null : allChecked,
              activeColor: AppColors.accentGold,
              onChanged: matchedTotal == 0 ? null : (_) => onToggleAll(),
            ),
          ),
          Flexible(
            child: InkWell(
              onTap: matchedTotal == 0 ? null : onToggleAll,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selected == 0
                          ? 'حدّد المنتجات'
                          : 'محدد ${IraqiCurrencyFormat.formatInt(selected)}',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: fg,
                      ),
                    ),
                    Text(
                      'تحديد الكل (${IraqiCurrencyFormat.formatInt(matchedTotal)})',
                      style: TextStyle(fontSize: 11.5, color: muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (onExport != null)
          _BarButton(
            key: const ValueKey('selection-export'),
            narrow: narrow,
            icon: Icons.print_rounded,
            label: 'طباعة وتصدير',
            color: AppColors.accentGold,
            filled: !narrow,
            onPressed: selected == 0 || busy ? null : onExport,
          ),
        SizedBox(width: narrow ? 2 : 8),
        Padding(
          padding: EdgeInsetsDirectional.only(end: narrow ? 6 : 12),
          child: _BarButton(
            key: const ValueKey('selection-action'),
            narrow: narrow,
            icon: showingHidden
                ? Icons.restore_from_trash_rounded
                : Icons.delete_outline_rounded,
            label: showingHidden ? 'استرجاع' : 'حذف',
            color: actColor,
            filled: !narrow,
            busy: busy,
            onPressed: selected == 0 || busy ? null : onAction,
          ),
        ),
      ],
    );
  }
}

/// زر في شريط التحديد: على الهاتف أيقونة فوق كلمة، وعلى الشاشة العريضة
/// زر أفقي.
class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.narrow,
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
    this.filled = false,
    this.busy = false,
  });

  final bool narrow;
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onPressed;
  final bool filled;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final off = onPressed == null;
    final iconW = busy
        ? SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: filled ? Colors.white : color,
            ),
          )
        : Icon(icon, size: narrow ? 22 : 18);
    if (narrow) {
      final c = off ? color.withValues(alpha: .35) : color;
      return Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 52, minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: IconTheme(
                data: IconThemeData(color: c),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    iconW,
                    const SizedBox(height: 2),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: c,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    if (!filled) {
      return TextButton.icon(
        onPressed: onPressed,
        icon: iconW,
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: color,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      );
    }
    return FilledButton.icon(
      onPressed: onPressed,
      icon: iconW,
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        disabledBackgroundColor: color.withValues(alpha: .3),
        disabledForegroundColor: Colors.white70,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}

/// مربع التحديد على بطاقة المنتج.
class ProductSelectCheck extends StatelessWidget {
  const ProductSelectCheck({super.key, required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? AppColors.accentGold : Colors.white,
        border: Border.all(
          color: selected ? AppColors.accentGold : const Color(0xFF94A3B8),
          width: 2,
        ),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 4)],
      ),
      child: selected
          ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
          : null,
    );
  }
}

/// نتيجة رسالة تأكيد الحذف الجماعي.
typedef BulkDeleteChoice = ({bool ok, bool keepStocked});

/// رسالة التأكيد: العدد، وما فيه مخزون وقيمته، والعائلات التي ستختفي،
/// وخيار «اترك ما فيه مخزون». فوق 50 منتجاً يُكتب العدد للتأكيد.
Future<BulkDeleteChoice> confirmBulkDelete(
  BuildContext context,
  BulkDeleteImpact impact,
) async {
  final r = await showDialog<BulkDeleteChoice>(
    context: context,
    builder: (_) => _BulkDeleteDialog(impact: impact),
  );
  return r ?? (ok: false, keepStocked: false);
}

class _BulkDeleteDialog extends StatefulWidget {
  const _BulkDeleteDialog({required this.impact});
  final BulkDeleteImpact impact;

  @override
  State<_BulkDeleteDialog> createState() => _BulkDeleteDialogState();
}

class _BulkDeleteDialogState extends State<_BulkDeleteDialog> {
  bool _keep = false;
  final _typed = TextEditingController();

  static const typeAbove = 50;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  int get _finalCount =>
      widget.impact.count - (_keep ? widget.impact.withStockIds.length : 0);

  bool get _typedOk =>
      _finalCount <= typeAbove || _typed.text.trim() == '$_finalCount';

  @override
  Widget build(BuildContext context) {
    final im = widget.impact;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? Colors.white70 : const Color(0xFF475569);
    final stocked = im.withStockIds.length;
    final fmt = IraqiCurrencyFormat.formatInt;
    Widget line(IconData icon, Color c, String t) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(width: 8),
          Expanded(
            child: Text(t, style: TextStyle(fontSize: 13, color: muted)),
          ),
        ],
      ),
    );
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text('حذف ${fmt(_finalCount)} منتجاً؟'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'تختفي من القوائم والبيع، وتبقى الفواتير القديمة سليمة. '
                  'تسترجعها متى شئت من تصفية «معطّل».',
                  style: TextStyle(fontSize: 13, color: muted, height: 1.4),
                ),
                if (stocked > 0)
                  line(
                    Icons.inventory_2_outlined,
                    AppSemanticColors.warning,
                    '${fmt(stocked)} منها فيها مخزون بقيمة '
                    '${IraqiCurrencyFormat.formatIqd(im.stockValue)} بسعر الشراء.',
                  ),
                if (im.familiesEmptied.isNotEmpty)
                  line(
                    Icons.oil_barrel_outlined,
                    AppSemanticColors.info,
                    'تختفي ${im.familiesEmptied.length == 1 ? 'العائلة' : 'العائلات'} '
                    '«${im.familiesEmptied.take(4).join('»، «')}»'
                    '${im.familiesEmptied.length > 4 ? ' وغيرها' : ''} '
                    'لأن كل لزوجاتها محددة.',
                  ),
                if (stocked > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      activeColor: AppColors.accentGold,
                      value: _keep,
                      onChanged: (v) => setState(() => _keep = v ?? false),
                      title: Text(
                        'اترك ما فيه مخزون (${fmt(stocked)})',
                        style: const TextStyle(fontSize: 13.5),
                      ),
                    ),
                  ),
                if (_finalCount > typeAbove) ...[
                  const SizedBox(height: 12),
                  Text(
                    'للتأكيد اكتب العدد $_finalCount',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _typed,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    textDirection: TextDirection.ltr,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: '$_finalCount',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, (ok: false, keepStocked: false)),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _finalCount <= 0 || !_typedOk
                ? null
                : () => Navigator.pop(context, (ok: true, keepStocked: _keep)),
            style: FilledButton.styleFrom(
              backgroundColor: AppSemanticColors.danger,
            ),
            child: Text('حذف ${fmt(_finalCount)}'),
          ),
        ],
      ),
    );
  }
}
