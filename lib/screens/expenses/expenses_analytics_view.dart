import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../models/expense.dart';
import '../../services/expense_analytics.dart';
import '../../utils/iraqi_currency_format.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';

const _arMonths = [
  'كانون٢',
  'شباط',
  'آذار',
  'نيسان',
  'أيار',
  'حزيران',
  'تموز',
  'آب',
  'أيلول',
  'تشرين١',
  'تشرين٢',
  'كانون١',
];

/// تحليلات المصروفات: أين يذهب المال، مقارنة بالفترة السابقة، اتجاه 12 شهراً،
/// ونسبة المصروفات من المبيعات. المدفوع فقط.
class ExpensesAnalyticsView extends StatefulWidget {
  const ExpensesAnalyticsView({
    super.key,
    required this.from,
    required this.to,
    required this.reloadToken,
    this.onCategoryTap,
  });

  final DateTime from;
  final DateTime to;

  /// يتغير بعد كل حفظ أو حذف فتُعاد القراءة.
  final int reloadToken;
  final ValueChanged<int>? onCategoryTap;

  @override
  State<ExpensesAnalyticsView> createState() => _ExpensesAnalyticsViewState();
}

class _ExpensesAnalyticsViewState extends State<ExpensesAnalyticsView> {
  ExpenseAnalytics? _data;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ExpensesAnalyticsView old) {
    super.didUpdateWidget(old);
    if (old.from != widget.from ||
        old.to != widget.to ||
        old.reloadToken != widget.reloadToken) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = await ExpenseAnalytics.load(from: widget.from, to: widget.to);
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    if (_loading && d == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (d == null) {
      return const Center(child: Text('تعذّر تحميل التحليلات.'));
    }
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final change = d.previousTotal <= 0
        ? null
        : ((d.total - d.previousTotal) / d.previousTotal) * 100;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ثلاث بطاقات: صف واحد على الشاشة العريضة، وعلى الهاتف بطاقتان
                  // ثم الثالثة بعرض كامل بدل بطاقة وحيدة بجانبها فراغ.
                  LayoutBuilder(
                    builder: (context, c) {
                      final paid = _KpiTile(
                        label: 'المدفوع في الفترة',
                        value: IraqiCurrencyFormat.formatIqd(d.total),
                        sub: change == null
                            ? 'لا فترة سابقة للمقارنة'
                            : '${change >= 0 ? '▲' : '▼'} ${change.abs().toStringAsFixed(0)}% عن الفترة السابقة',
                        subColor: change == null
                            ? sec
                            : (change > 0
                                  ? const Color(0xFFE53935)
                                  : const Color(0xFF2E7D32)),
                      );
                      final prev = _KpiTile(
                        label: 'الفترة السابقة',
                        value: IraqiCurrencyFormat.formatIqd(d.previousTotal),
                        sub: 'بنفس عدد الأيام',
                        subColor: sec,
                      );
                      final share = _KpiTile(
                        label: 'من المبيعات',
                        value: d.shareOfSalesPct == null
                            ? '—'
                            : '${d.shareOfSalesPct!.toStringAsFixed(1)}%',
                        sub:
                            'المبيعات ${IraqiCurrencyFormat.formatIqd(d.sales)}',
                        subColor: sec,
                      );
                      Widget row(List<Widget> xs) => IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < xs.length; i++) ...[
                              if (i > 0) const SizedBox(width: 10),
                              Expanded(child: xs[i]),
                            ],
                          ],
                        ),
                      );
                      if (c.maxWidth >= 600) return row([paid, prev, share]);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          row([paid, prev]),
                          const SizedBox(height: 10),
                          share,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 14),
                  OilChangeRoyalCard.section(
                    context: context,
                    title: 'أين يذهب المال',
                    icon: Icons.donut_large_rounded,
                    children: [
                      if (d.byCategory.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            'لا مصروفات مدفوعة في هذه الفترة.',
                            style: TextStyle(color: sec),
                          ),
                        ),
                      for (final r in d.byCategory)
                        _CategoryBar(
                          row: r,
                          max: d.byCategory.first.total <= 0
                              ? 1
                              : math.max(
                                  d.byCategory.first.total,
                                  d.byCategory
                                      .map((x) => x.previous)
                                      .fold(0.0, math.max),
                                ),
                          sharePct: d.total <= 0 ? 0 : r.total / d.total * 100,
                          onTap: widget.onCategoryTap == null
                              ? null
                              : () => widget.onCategoryTap!(r.categoryId),
                        ),
                    ],
                  ),
                  OilChangeRoyalCard.section(
                    context: context,
                    title: 'آخر 12 شهراً',
                    icon: Icons.bar_chart_rounded,
                    children: [
                      SizedBox(
                        height: 190,
                        child: _MonthlyBars(data: d.monthly, color: gold),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KpiTile extends StatelessWidget {
  const _KpiTile({
    required this.label,
    required this.value,
    required this.sub,
    required this.subColor,
  });

  final String label;
  final String value;
  final String sub;
  final Color subColor;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: OilChangeRoyalCard.decoration(
          cs,
          context: context,
          borderWidth: 1.2,
          radius: 14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: OilChangeFormTheme.emphasisText(context),
              ),
            ),
            const SizedBox(height: 2),
            Text(sub, style: TextStyle(fontSize: 12, color: subColor)),
          ],
        ),
      ),
    );
  }
}

class _CategoryBar extends StatelessWidget {
  const _CategoryBar({
    required this.row,
    required this.max,
    required this.sharePct,
    this.onTap,
  });

  final ExpenseCategoryCompare row;
  final double max;
  final double sharePct;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final ch = row.changePct;
    final cur = max <= 0 ? 0.0 : (row.total / max).clamp(0.0, 1.0);
    final prev = max <= 0 ? 0.0 : (row.previous / max).clamp(0.0, 1.0);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  expenseCategoryIconFor(row.icon, row.name),
                  size: 18,
                  color: gold,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    row.name,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  IraqiCurrencyFormat.formatIqd(row.total),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 44,
                  child: Text(
                    '${sharePct.toStringAsFixed(0)}%',
                    textAlign: TextAlign.end,
                    style: TextStyle(color: sec, fontSize: 12),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            LayoutBuilder(
              builder: (ctx, c) {
                return Stack(
                  children: [
                    Container(
                      height: 10,
                      decoration: BoxDecoration(
                        color: gold.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    // الفترة السابقة: خط رفيع تحت الشريط.
                    PositionedDirectional(
                      bottom: 0,
                      start: 0,
                      child: Container(
                        width: c.maxWidth * prev,
                        height: 3,
                        color: sec.withValues(alpha: 0.55),
                      ),
                    ),
                    Container(
                      width: c.maxWidth * cur,
                      height: 7,
                      decoration: BoxDecoration(
                        color: gold,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 4),
            Text(
              ch == null
                  ? (row.previous <= 0 ? 'جديد في هذه الفترة' : '')
                  : 'قبلها ${IraqiCurrencyFormat.formatIqd(row.previous)}  •  '
                        '${ch >= 0 ? '▲' : '▼'} ${ch.abs().toStringAsFixed(0)}%',
              style: TextStyle(
                fontSize: 11.5,
                color: ch == null
                    ? sec
                    : (ch > 10
                          ? const Color(0xFFE53935)
                          : (ch < -10 ? const Color(0xFF2E7D32) : sec)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonthlyBars extends StatelessWidget {
  const _MonthlyBars({required this.data, required this.color});

  final List<({DateTime month, double total})> data;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final max = data.map((e) => e.total).fold(0.0, math.max);
    final sec = OilChangeFormTheme.secondaryText(context);
    final compact = NumberFormat.compact(locale: 'en');
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final m in data)
            Expanded(
              child: Tooltip(
                message:
                    '${_arMonths[m.month.month - 1]} ${m.month.year}: ${IraqiCurrencyFormat.formatIqd(m.total)}',
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (m.total > 0)
                      Text(
                        compact.format(m.total),
                        style: TextStyle(fontSize: 9.5, color: sec),
                      ),
                    const SizedBox(height: 2),
                    Flexible(
                      child: FractionallySizedBox(
                        heightFactor: max <= 0
                            ? 0.02
                            : math.max(0.02, m.total / max),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: m == data.last
                                ? color
                                : color.withValues(alpha: 0.55),
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    // رقم الشهر: الأسماء العربية لا تتسع لاثني عشر عموداً على الهاتف.
                    Text(
                      '${m.month.month}',
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: TextStyle(fontSize: 9.5, color: sec),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
