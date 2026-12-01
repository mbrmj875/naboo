import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../navigation/content_navigation.dart';
import '../../providers/permissions_provider.dart';
import '../../services/database_helper.dart';
import '../../services/permission_service.dart';
import '../../utils/iraqi_currency_format.dart';
import 'expenses_screen.dart';

/// شريط «مستحقات اليوم» في الرئيسية: يظهر فقط إن كان هناك مصروف مستحق اليوم
/// أو متأخر، ولمن يملك رؤية المصروفات. يفتح صفحة المصروفات.
class ExpensesDueBanner extends StatefulWidget {
  const ExpensesDueBanner({super.key, this.padding = EdgeInsets.zero});

  final EdgeInsetsGeometry padding;

  @override
  State<ExpensesDueBanner> createState() => _ExpensesDueBannerState();
}

class _ExpensesDueBannerState extends State<ExpensesDueBanner> {
  int _count = 0;
  int _late = 0;
  double _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final db = DatabaseHelper();
      await db.generateDueRecurringExpenses();
      final rows = await db.getDueExpenses(upTo: DateTime.now());
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      var late = 0;
      var total = 0.0;
      for (final r in rows) {
        total += (r['amount'] as num?)?.toDouble() ?? 0;
        final d = DateTime.tryParse(
            (r['dueDate'] ?? r['occurredAt'] ?? '').toString());
        if (d != null && DateTime(d.year, d.month, d.day).isBefore(today)) {
          late++;
        }
      }
      if (!mounted) return;
      setState(() {
        _count = rows.length;
        _late = late;
        _total = total;
      });
    } catch (_) {}
  }

  Future<void> _open() async {
    await Navigator.of(context).push(
      contentMaterialRoute(
        routeId: AppContentRoutes.expenses,
        breadcrumbTitle: 'المصروفات',
        builder: (_) => const ExpensesScreen(),
      ),
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    var allowed = true;
    try {
      allowed = context
          .watch<PermissionsProvider>()
          .can(PermissionKeys.expensesView);
    } catch (_) {}
    if (!allowed || _count == 0) return const SizedBox.shrink();
    final accent = _late > 0 ? const Color(0xFFE53935) : const Color(0xFFF59E0B);
    return Padding(
      padding: widget.padding,
      child: Material(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _open,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: accent.withValues(alpha: 0.55)),
            ),
            child: Row(
              children: [
                Icon(Icons.request_quote_outlined, color: accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'مستحقات اليوم: $_count'
                    '${_late > 0 ? ' ($_late متأخر)' : ''}'
                    ' • ${IraqiCurrencyFormat.formatIqd(_total)}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                Text('عرض',
                    style: TextStyle(color: accent, fontWeight: FontWeight.w800)),
                Icon(Icons.chevron_left_rounded, color: accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
