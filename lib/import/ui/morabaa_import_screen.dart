// خطة الاستيراد، المرحلة م.1: «من برنامج المربع» (نابو لويندوز).
//
// يقرأ قاعدة المربع على هذه الحاسبة دون تغيير شيء فيها، ثم يعرض الأعداد
// والمجاميع للمطابقة مع تقارير المربع، وكل قسم يفتح المعاينة نفسها.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../incoming/incoming_import_file.dart';
import '../morabaa/morabaa_export.dart';
import '../parties/party_schema.dart';
import 'party_import_wizard_screen.dart';
import 'product_import_wizard_screen.dart';

class MorabaaImportScreen extends StatefulWidget {
  const MorabaaImportScreen({super.key});

  @override
  State<MorabaaImportScreen> createState() => _MorabaaImportScreenState();
}

class _MorabaaImportScreenState extends State<MorabaaImportScreen> {
  static final _n = NumberFormat('#,##0.###', 'en');
  bool _busy = false;
  MorabaaExport? _result;

  Future<void> _read() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    final r = await MorabaaBridge.run();
    if (mounted) {
      setState(() {
        _busy = false;
        _result = r;
      });
    }
  }

  Future<void> _open(
    String key,
    String fileName,
    Widget Function(ImportIncomingFile) screen,
  ) async {
    final path = _result?.files[key];
    if (path == null) return;
    final bytes = Uint8List.fromList(await MorabaaBridge.readFile(path));
    if (!mounted || bytes.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => screen(ImportIncomingFile(bytes, fileName)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) {
            final sec = OilChangeFormTheme.secondaryText(context);
            final gold = OilChangeFormTheme.goldOf(context);
            final r = _result;
            return Scaffold(
              appBar: OilChangeFormTheme.appBar(
                context: context,
                title: 'من برنامج المربع',
                actions: const [],
              ),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text(
                      'يقرأ نابو المواد والزبائن والموردين من برنامج المربع على '
                      'هذه الحاسبة، ولا يغيّر فيه شيئاً. بعدها ترى كل قسم في '
                      'المعاينة قبل الحفظ، ويمكنك التراجع خلال 7 أيام.',
                      style: TextStyle(color: sec, height: 1.45),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    FilledButton.icon(
                      onPressed: _busy ? null : _read,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.download_rounded),
                      label: Text(
                        _busy ? 'تُقرأ قاعدة المربع…' : 'اقرأ من المربع',
                      ),
                    ),
                    if (r != null && !r.ok) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'لم تكتمل القراءة',
                        icon: Icons.info_outline_rounded,
                        children: [
                          Text(
                            r.messageAr ?? '',
                            style: const TextStyle(height: 1.45),
                          ),
                          if (r.details.isNotEmpty)
                            ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              title: Text(
                                'تفاصيل للدعم',
                                style: TextStyle(color: sec, fontSize: 13),
                              ),
                              children: [
                                SelectableText(
                                  r.details.join('\n'),
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(color: sec, fontSize: 12),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ],
                    if (r != null && r.ok) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'طابقها مع تقارير المربع',
                        icon: Icons.fact_check_rounded,
                        children: [
                          _line('عدد المواد', _n.format(r.totals.products)),
                          _line('مجموع المخزون', _n.format(r.totals.stockQty)),
                          _line('الزبائن', _n.format(r.totals.customers)),
                          _line(
                            'مجموع أرصدة الزبائن',
                            _n.format(r.totals.customersBalance),
                          ),
                          _line('الموردون', _n.format(r.totals.suppliers)),
                          _line(
                            'مجموع أرصدة الموردين',
                            _n.format(r.totals.suppliersBalance),
                          ),
                          if (r.version != null)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.xs,
                              ),
                              child: Text(
                                'إصدار المربع: ${r.version}',
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.right,
                                style: TextStyle(color: sec, fontSize: 12),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'انقلها قسماً قسماً',
                        icon: Icons.move_down_rounded,
                        children: [
                          _tile(
                            gold,
                            sec,
                            Icons.inventory_2_rounded,
                            'المواد (${r.totals.products})',
                            r.files['products'],
                            () => _open(
                              'products',
                              'المربع - مواد.csv',
                              (f) => ProductImportWizardScreen(initialFile: f),
                            ),
                          ),
                          const Divider(height: 1),
                          _tile(
                            gold,
                            sec,
                            Icons.people_alt_rounded,
                            'الزبائن (${r.totals.customers})',
                            r.files['customers'],
                            () => _open(
                              'customers',
                              'المربع - زبائن.csv',
                              (f) => PartyImportWizardScreen(
                                kind: PartyKind.customer,
                                initialFile: f,
                              ),
                            ),
                          ),
                          const Divider(height: 1),
                          _tile(
                            gold,
                            sec,
                            Icons.local_shipping_rounded,
                            'الموردون (${r.totals.suppliers})',
                            r.files['suppliers'],
                            () => _open(
                              'suppliers',
                              'المربع - موردون.csv',
                              (f) => PartyImportWizardScreen(
                                kind: PartyKind.supplier,
                                initialFile: f,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        [
                          'تأكد في المعاينة من إشارة الرصيد: الدين على الزبون يظهر موجباً.',
                          if (r.otherTypes.isNotEmpty)
                            'لم تُنقل حسابات من نوع: ${r.otherTypes.join('، ')} (${r.totals.other}).',
                          if (r.warnings.contains('no_quantities'))
                            'لم نجد جدول الكميات في هذا الإصدار: المواد تدخل بكمية صفر.',
                          if (r.warnings.contains('accounts_failed'))
                            'لم نستطع قراءة الزبائن والموردين في هذا الإصدار: نُقلت المواد وحدها. أرسل لنا «تفاصيل للدعم».',
                          if (r.totals.usdItems > 0)
                            '${r.totals.usdItems} مادة مسعّرة بالدولار حُوّلت إلى الدينار بسعر المربع (${_n.format(r.totals.usdRate ?? 0)}). راجعها في المعاينة.',
                          if (r.totals.usdAccounts > 0)
                            '${r.totals.usdAccounts} حساباً عليه رصيد بالدولار حُوّل بسعر المربع، والمبلغ بالدولار في الملاحظات.',
                          if (r.totals.packedItems > 0)
                            '${r.totals.packedItems} مادة بتعبئات (كارتون، دبة…): تدخل بأصغر وحدة، وكل تعبئة وحدة بيع بسعرها وباركودها.',
                        ].join('\n'),
                        style: TextStyle(color: sec, height: 1.5),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
      ],
    ),
  );

  Widget _tile(
    Color gold,
    Color sec,
    IconData icon,
    String title,
    String? path,
    VoidCallback onTap,
  ) => ListTile(
    contentPadding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
    enabled: path != null,
    leading: Icon(icon, color: gold, size: 30),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
    subtitle: path == null
        ? Text('لا شيء لنقله', style: TextStyle(color: sec))
        : null,
    trailing: const Icon(Icons.chevron_left_rounded),
    onTap: path == null ? null : onTap,
  );
}
