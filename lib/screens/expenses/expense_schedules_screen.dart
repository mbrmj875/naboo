import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../models/expense.dart';
import '../../services/database_helper.dart';
import '../../utils/iraqi_currency_format.dart';
import '../../widgets/inputs/app_price_input.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';

final _d = DateFormat('dd/MM/yyyy', 'en');

DateTime? _parseDay(Object? v) => DateTime.tryParse((v ?? '').toString());

/// المصروفات المتكررة: إيقاف مؤقت، تعديل المبلغ أو الدورية، حذف.
/// الحذف يوقف التوليد فقط؛ ما سُجّل من قبل يبقى.
class ExpenseSchedulesScreen extends StatefulWidget {
  const ExpenseSchedulesScreen({super.key});

  @override
  State<ExpenseSchedulesScreen> createState() => _ExpenseSchedulesScreenState();
}

class _ExpenseSchedulesScreenState extends State<ExpenseSchedulesScreen> {
  List<Map<String, dynamic>> _rows = const [];
  bool _loading = true;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await DatabaseHelper().getExpenseSchedules();
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  Future<void> _setActive(Map<String, dynamic> r, bool v) async {
    await DatabaseHelper()
        .setExpenseScheduleActive(r['global_id'].toString(), v);
    _changed = true;
    if (v) {
      // عند الاستئناف تُولَّد المستحقات الفائتة فوراً.
      await DatabaseHelper().generateDueRecurringExpenses();
    }
    await _load();
  }

  Future<void> _delete(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف المتكرر؟'),
          content: const Text(
              'لن تُسجَّل له مستحقات جديدة. ما سُجّل سابقاً يبقى في السجل.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حذف')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await DatabaseHelper().deleteExpenseSchedule(r['global_id'].toString());
    _changed = true;
    await _load();
  }

  Future<void> _edit(Map<String, dynamic> r) async {
    final res = await showDialog<_ScheduleEdit>(
      context: context,
      builder: (ctx) => _ScheduleDialog(row: r),
    );
    if (res == null) return;
    await DatabaseHelper().saveExpenseSchedule(
      globalId: r['global_id'].toString(),
      categoryId: (r['categoryId'] as num).toInt(),
      amount: res.amount,
      description: res.description,
      period: res.period,
      everyDays: res.everyDays,
      startDate: _parseDay(r['startDate']) ?? DateTime.now(),
      endDate: _parseDay(r['endDate']),
      isActive: ((r['isActive'] as num?)?.toInt() ?? 1) == 1,
      paymentSource: (r['paymentSource'] ?? ExpensePaySource.cash).toString(),
      supplierId: (r['supplierId'] as num?)?.toInt(),
      employeeUserId: (r['employeeUserId'] as num?)?.toInt(),
      salaryKind: r['salaryKind']?.toString(),
      invoiceRef: r['invoiceRef']?.toString(),
      landlordOrProperty: r['landlordOrProperty']?.toString(),
    );
    _changed = true;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final sec = OilChangeFormTheme.secondaryText(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Theme(
          data: OilChangeFormTheme.wrap(context, Theme.of(context)),
          child: Scaffold(
            appBar: OilChangeFormTheme.appBar(
              context: context,
              title: 'المصروفات المتكررة',
              actions: const [],
            ),
            body: _loading
                ? const Center(child: CircularProgressIndicator())
                : _rows.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'لا مصروفات متكررة بعد.\nفعّل «يتكرر» عند تسجيل مصروف (إيجار، راتب، اشتراك…).',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: sec),
                          ),
                        ),
                      )
                    : Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
                            children: [for (final r in _rows) _card(r)],
                          ),
                        ),
                      ),
          ),
        ),
      ),
    );
  }

  Widget _card(Map<String, dynamic> r) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final active = ((r['isActive'] as num?)?.toInt() ?? 1) == 1;
    final period = (r['period'] ?? ExpensePeriod.monthly).toString();
    final every = (r['everyDays'] as num?)?.toInt();
    final start = _parseDay(r['startDate']) ?? DateTime.now();
    final last = _parseDay(r['lastDueDate']);
    final next = ExpensePeriod.next(period, start, last, every: every);
    final name = (r['categoryName'] ?? '').toString();
    final desc = (r['description'] ?? '').toString().trim();
    final emp = (r['employeeDisplayName'] ?? '').toString().trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: OilChangeRoyalCard.decoration(cs,
          context: context,
          borderWidth: 1.2,
          radius: 14,
          borderAlpha: active ? 0.75 : 0.25),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _edit(r),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
          child: Row(
            children: [
              Icon(expenseCategoryIconFor(null, name),
                  color: active ? gold : sec),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [name, if (desc.isNotEmpty) desc, if (emp.isNotEmpty) emp]
                          .join(' • '),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${IraqiCurrencyFormat.formatIqd((r['amount'] as num?)?.toDouble() ?? 0)}'
                      '  •  ${ExpensePeriod.label(period, every: every)}'
                      '  •  ${ExpensePaySource.label(r['paymentSource']?.toString())}',
                      style: TextStyle(fontSize: 12.5, color: sec),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      active ? 'القادم: ${_d.format(next)}' : 'متوقف مؤقتاً',
                      style: TextStyle(
                          fontSize: 12.5,
                          color: active ? gold : sec,
                          fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ),
              Switch(value: active, onChanged: (v) => _setActive(r, v)),
              IconButton(
                tooltip: 'حذف',
                onPressed: () => _delete(r),
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScheduleEdit {
  const _ScheduleEdit(this.amount, this.description, this.period, this.everyDays);
  final double amount;
  final String? description;
  final String period;
  final int? everyDays;
}

class _ScheduleDialog extends StatefulWidget {
  const _ScheduleDialog({required this.row});
  final Map<String, dynamic> row;

  @override
  State<_ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<_ScheduleDialog> {
  late final TextEditingController _amount = TextEditingController(
      text: ((widget.row['amount'] as num?)?.toDouble() ?? 0).toStringAsFixed(0));
  late final TextEditingController _desc =
      TextEditingController(text: (widget.row['description'] ?? '').toString());
  late String _period =
      (widget.row['period'] ?? ExpensePeriod.monthly).toString();
  late final TextEditingController _every = TextEditingController(
      text: ((widget.row['everyDays'] as num?)?.toInt() ?? 10).toString());

  @override
  void dispose() {
    _amount.dispose();
    _desc.dispose();
    _every.dispose();
    super.dispose();
  }

  void _submit() {
    final a = double.tryParse(_amount.text.replaceAll(',', '').trim()) ?? 0;
    if (a <= 0) return;
    final ev = int.tryParse(_every.text.trim());
    Navigator.pop(
      context,
      _ScheduleEdit(
        a,
        _desc.text.trim().isEmpty ? null : _desc.text.trim(),
        _period,
        _period == ExpensePeriod.everyDays ? (ev ?? 1).clamp(1, 3650) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('تعديل: ${widget.row['categoryName'] ?? ''}'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppPriceInput(controller: _amount, label: 'المبلغ'),
              const SizedBox(height: 12),
              TextField(
                controller: _desc,
                decoration: const InputDecoration(labelText: 'الوصف'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _period,
                decoration: const InputDecoration(labelText: 'يتكرر'),
                items: [
                  for (final p in ExpensePeriod.all)
                    DropdownMenuItem(value: p, child: Text(ExpensePeriod.label(p))),
                ],
                onChanged: (v) => setState(() => _period = v ?? _period),
              ),
              if (_period == ExpensePeriod.everyDays) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _every,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'كل كم يوم'),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                'التعديل يسري على المستحقات القادمة فقط.',
                style: TextStyle(
                    fontSize: 12, color: OilChangeFormTheme.secondaryText(context)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(onPressed: _submit, child: const Text('حفظ')),
        ],
      ),
    );
  }
}
