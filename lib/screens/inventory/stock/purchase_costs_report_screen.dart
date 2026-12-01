import 'package:flutter/material.dart';

import '../../../services/stock/purchase_costs_repository.dart';
import '../../../theme/app_spacing.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../../../verticals/oil_change/widgets/oil_change_form_theme.dart';

/// تقرير «مصاريف الشراء» بالنوع لشهر: النقل والتحميل والكمرك…، وكم منها دخل
/// كلفة البضاعة وكم صار مصروفاً عادياً، وكيف دُفعت.
class PurchaseCostsReportScreen extends StatefulWidget {
  const PurchaseCostsReportScreen({super.key});

  @override
  State<PurchaseCostsReportScreen> createState() =>
      _PurchaseCostsReportScreenState();
}

class _PurchaseCostsReportScreenState extends State<PurchaseCostsReportScreen> {
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  List<PurchaseCostTypeTotal>? _rows;

  static const _months = [
    'كانون الثاني', 'شباط', 'آذار', 'نيسان', 'أيار', 'حزيران',
    'تموز', 'آب', 'أيلول', 'تشرين الأول', 'تشرين الثاني', 'كانون الأول',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _rows = null);
    final from = _month;
    final to = DateTime(_month.year, _month.month + 1, 0);
    final rows =
        await PurchaseCostsRepository.instance.totalsByType(from, to);
    if (mounted) setState(() => _rows = rows);
  }

  void _shift(int m) {
    _month = DateTime(_month.year, _month.month + m);
    _load();
  }

  String _m(double v) => IraqiCurrencyFormat.formatIqd(v);

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final gold = OilChangeFormTheme.goldOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    final total = rows?.fold<double>(0, (a, r) => a + r.amount) ?? 0;
    final cap = rows?.fold<double>(0, (a, r) => a + r.capitalized) ?? 0;
    final exp = rows?.fold<double>(0, (a, r) => a + r.expensed) ?? 0;
    final now = DateTime.now();
    final isCurrent = _month.year == now.year && _month.month == now.month;
    return Theme(
      data: OilChangeFormTheme.wrap(context, Theme.of(context)),
      child: Scaffold(
        appBar: OilChangeFormTheme.appBar(
          context: context,
          title: 'تقرير مصاريف الشراء',
          actions: const [],
        ),
        body: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            Row(
              children: [
                IconButton(
                  tooltip: 'الشهر السابق',
                  onPressed: () => _shift(-1),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
                Expanded(
                  child: Text(
                    '${_months[_month.month - 1]} ${_month.year}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'الشهر التالي',
                  onPressed: isCurrent ? null : () => _shift(1),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            if (rows == null)
              const Center(child: CircularProgressIndicator())
            else if (rows.isEmpty)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Text(
                  'لا مصاريف شراء في هذا الشهر.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: sub),
                ),
              )
            else ...[
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: OilChangeFormTheme.fieldContainerDecoration(context),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _kv('المجموع', _m(total), bold: true, color: gold),
                    _kv('دخل كلفة البضاعة', _m(cap)),
                    _kv('مصروف من الربح', _m(exp)),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              for (final r in rows)
                Container(
                  margin: const EdgeInsets.only(bottom: AppSpacing.sm),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration:
                      OilChangeFormTheme.fieldContainerDecoration(context),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              r.typeName,
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          Text(
                            _m(r.amount),
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              color: gold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          '${r.count} مصروف',
                          if (total > 0)
                            '${(r.amount / total * 100).toStringAsFixed(0)}٪ من المجموع',
                        ].join(' · '),
                        style: TextStyle(color: sub, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      _kv('في الكلفة', _m(r.capitalized), small: true),
                      _kv('مصروف', _m(r.expensed), small: true),
                      _kv(
                        'الدفع',
                        [
                          if (r.cash > 0) 'نقداً ${_m(r.cash)}',
                          if (r.onAccount > 0) 'على الحساب ${_m(r.onAccount)}',
                          if (r.outside > 0.5) 'من الخارج ${_m(r.outside)}',
                        ].join(' · '),
                        small: true,
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _kv(
    String k,
    String v, {
    bool bold = false,
    bool small = false,
    Color? color,
  }) {
    final size = small ? 12.5 : 14.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text(
            k,
            style: TextStyle(
              fontSize: size,
              color: OilChangeFormTheme.secondaryText(context),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              v,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontSize: size,
                fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
