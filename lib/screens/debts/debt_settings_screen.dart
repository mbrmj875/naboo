import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../../models/debt_settings_data.dart';
import '../../providers/notification_provider.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/database_helper.dart';
import '../../services/debt_auto_reminder_service.dart';
import '../../theme/design_tokens.dart';
import '../../utils/app_logger.dart';
import '../../utils/screen_layout.dart';
import 'customer_debt_linking_screen.dart';
import '../../verticals/oil_change/services/wa_custom_text_service.dart';
import '../../verticals/oil_change/widgets/wa_custom_text_section.dart';
import '../../verticals/oil_change/widgets/wa_kind_messages_section.dart';

final _numFmt = NumberFormat('#,##0', 'en');

/// حدود بيع «دين / آجل» — هوية بصرية موحّدة مع باقي التطبيق.
class DebtSettingsScreen extends StatefulWidget {
  const DebtSettingsScreen({super.key});

  @override
  State<DebtSettingsScreen> createState() => _DebtSettingsScreenState();
}

class _DebtSettingsScreenState extends State<DebtSettingsScreen> {
  final _db = DatabaseHelper();
  bool _loading = true;
  DebtSettingsData _data = DebtSettingsData.defaults();

  /// حالة قالب التذكير التلقائي عند ميتا (المرحلة 7 — الشريحة 4).
  String? _templateStatus;
  bool _templateLoading = false;

  bool _isAuto(DebtReminderMode m) =>
      m == DebtReminderMode.auto || m == DebtReminderMode.both;

  final _maxPerCustomer = TextEditingController();
  final _maxPerInvoice = TextEditingController();
  final _warnDays = TextEditingController();
  final _periodDays = TextEditingController();

  Color get _pageBg => Theme.of(context).scaffoldBackgroundColor;
  Color get _surface => Theme.of(context).colorScheme.surface;
  Color get _filterBg => Theme.of(context).colorScheme.surfaceContainerHighest;
  Color get _textPrimary => Theme.of(context).colorScheme.onSurface;
  Color get _textSecondary => Theme.of(context).colorScheme.onSurfaceVariant;

  InputDecoration _fieldDecoration({
    required String label,
    String? helper,
    int? helperMaxLines,
    Widget? prefixIcon,
  }) {
    return InputDecoration(
      labelText: label,
      helperText: helper,
      helperMaxLines: helperMaxLines ?? 2,
      filled: true,
      fillColor: _filterBg,
      isDense: true,
      prefixIcon: prefixIcon,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppColors.accentGold.withValues(alpha: 0.5)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppColors.accentGold.withValues(alpha: 0.5)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppColors.accentGold, width: 2),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _maxPerCustomer.dispose();
    _maxPerInvoice.dispose();
    _warnDays.dispose();
    _periodDays.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final s = await _db.getDebtSettings();
    if (!mounted) return;
    setState(() {
      _data = s;
      _maxPerCustomer.text = s.maxTotalOpenDebtPerCustomer <= 0
          ? ''
          : _numFmt.format(s.maxTotalOpenDebtPerCustomer);
      _maxPerInvoice.text = s.maxOpenRemainingPerInvoice <= 0
          ? ''
          : _numFmt.format(s.maxOpenRemainingPerInvoice);
      _warnDays.text = s.warnDebtAgeDays <= 0 ? '' : '${s.warnDebtAgeDays}';
      _periodDays.text = '${s.paymentPeriodDays}';
      _loading = false;
    });
    if (_isAuto(s.reminderMode)) unawaited(_refreshTemplate(submit: false));
  }

  Future<void> _refreshTemplate({required bool submit}) async {
    setState(() => _templateLoading = true);
    final svc = DebtAutoReminderService.instance;
    final status =
        submit ? await svc.submitTemplate() : await svc.templateStatus();
    if (!mounted) return;
    setState(() {
      _templateStatus = status;
      _templateLoading = false;
    });
  }

  double _parseMoney(String raw) {
    final v = double.tryParse(raw.replaceAll(',', '').trim());
    if (v == null || v.isNaN || v < 0) return 0;
    return v;
  }

  Future<void> _save() async {
    final capC = _parseMoney(_maxPerCustomer.text);
    final capI = _parseMoney(_maxPerInvoice.text);
    final days = int.tryParse(_warnDays.text.trim()) ?? 0;
    if (days < 0 || days > 36500) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('أيام التحذير: بين 0 و 36500')),
      );
      return;
    }
    final period = int.tryParse(_periodDays.text.trim()) ?? 0;
    if (period < 0 || period > 3650) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('فترة التسديد: بين 0 و 3650 يوماً')),
      );
      return;
    }
    final next = _data.copyWith(
      maxTotalOpenDebtPerCustomer: capC,
      maxOpenRemainingPerInvoice: capI,
      warnDebtAgeDays: days,
      paymentPeriodDays: period,
    );
    await _db.saveDebtSettings(next);
    await DebtAutoReminderService.instance.onModeChanged(next.reminderMode);
    CloudSyncService.instance.scheduleSyncSoon();
    if (_isAuto(next.reminderMode)) unawaited(_refreshTemplate(submit: true));
    if (!mounted) return;
    try {
      unawaited(context.read<NotificationProvider>().refresh());
    } catch (e, st) {
      AppLogger.error(
        'DebtSettingsScreen',
        'تعذر تحديث لوحة الإشعارات بعد حفظ إعدادات الدين',
        e,
        st,
      );
    }
    setState(() => _data = next);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('تم حفظ إعدادات الدين')));
  }

  PreferredSizeWidget _buildAppBar() {
    final cs = Theme.of(context).colorScheme;
    return AppBar(
      backgroundColor: cs.surfaceContainerHighest,
      foregroundColor: cs.onSurface,
      iconTheme: IconThemeData(color: cs.onSurface),
      elevation: 0,
      centerTitle: false,
      title: Text(
        'إعدادات الدين',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: cs.onSurface),
      ),
      actions: [
        IconButton(
          icon: Icon(Icons.refresh_rounded, color: cs.onSurface),
          tooltip: 'إعادة التحميل من القاعدة',
          onPressed: _loading ? null : _load,
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  Widget _introBanner() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _filterBg.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accentGold.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline_rounded, color: AppColors.accentGold, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'تُطبَّق هذه الحدود عند حفظ فاتورة نوعها «دين / آجل». اترك الحقل فارغاً أو 0 لتعطيل السقف.',
              style: TextStyle(
                fontSize: 13,
                height: 1.45,
                color: _textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _section({
    required String title,
    String? subtitle,
    IconData? icon,
    required List<Widget> children,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: _filterBg.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.accentGold.withValues(alpha: 0.5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: ScreenLayout.of(context).pageHorizontalGap,
              end: ScreenLayout.of(context).pageHorizontalGap,
              top: 14,
              bottom: 10,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (icon != null) ...[
                  Icon(icon, color: AppColors.accentGold, size: 24),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: _textPrimary,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: _textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppColors.accentGold.withValues(alpha: 0.2)),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }

  Widget _switchTile({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          subtitle,
          style: TextStyle(fontSize: 12.5, height: 1.4, color: _textSecondary),
        ),
      ),
      value: value,
      activeThumbColor: AppColors.accentGold,
      activeTrackColor: AppColors.accentGold.withValues(alpha: 0.3),
      inactiveThumbColor: _textSecondary,
      inactiveTrackColor: _surface,
      onChanged: onChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          backgroundColor: _pageBg,
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildAppBar(),
              const Expanded(child: Center(child: CircularProgressIndicator())),
            ],
          ),
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _pageBg,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildAppBar(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // رسائل تذكير الديون أولاً: لمن أُرسلت وما وصل وما لم يصل.
                        WaKindMessagesSection(
                          kind: WaMessageKind.debt,
                          hideWhenEmpty: !_isAuto(_data.reminderMode),
                        ),
                        _introBanner(),
                        const SizedBox(height: 20),
                        _section(
                          icon: Icons.account_balance_outlined,
                          title: 'سقوف المبالغ',
                          subtitle:
                              'حدود المبالغ بالدينار العراقي. الفارغ أو 0 يعني عدم تفعيل السقف.',
                          children: [
                            TextField(
                              controller: _maxPerCustomer,
                              keyboardType: TextInputType.number,
                              decoration: _fieldDecoration(
                                label: 'أقصى مجموع متبقٍ لكل عميل (د.ع)',
                                helper:
                                    'مجموع المتبقي عبر كل فواتير الدين المفتوحة لنفس العميل. يمنع للعميل تجاوز السقف عند التفعيل أدناه.',
                                helperMaxLines: 3,
                                prefixIcon: const Icon(
                                  Icons.groups_outlined,
                                  size: 20,
                                  color: AppColors.accentGold,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _maxPerInvoice,
                              keyboardType: TextInputType.number,
                              decoration: _fieldDecoration(
                                label: 'أقصى متبقٍ لفاتورة دين واحدة (د.ع)',
                                helper: 'إجمالي الفاتورة − المقدّم (النقدي).',
                                prefixIcon: const Icon(
                                  Icons.receipt_long_outlined,
                                  size: 20,
                                  color: AppColors.accentGold,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _warnDays,
                              keyboardType: TextInputType.number,
                              decoration: _fieldDecoration(
                                label: 'أيام «تحذير العمر» في لوحة الديون',
                                helper:
                                    '0 = لا تنبيه بالعمر. بعد هذا العدد من أيام تاريخ الفاتورة تُعرَّف الفاتورة كقديمة.',
                                helperMaxLines: 3,
                                prefixIcon: const Icon(
                                  Icons.schedule_outlined,
                                  size: 20,
                                  color: AppColors.accentGold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        _section(
                          icon: Icons.event_available_outlined,
                          title: 'فترة التسديد والتذكير',
                          subtitle:
                              'الدين الأقدم من الفترة يصير متأخراً: البيع نقداً '
                              'مسموح دائماً، والدين الجديد يُمنع حتى يسدّد '
                              'المتأخر إلا برمز المالك.',
                          children: [
                            TextField(
                              key: const ValueKey('debtPaymentPeriodDays'),
                              controller: _periodDays,
                              keyboardType: TextInputType.number,
                              decoration: _fieldDecoration(
                                label: 'فترة التسديد (أيام)',
                                helper:
                                    '0 = بلا فترة ولا منع. الافتراضي '
                                    '${DebtSettingsData.defaultPaymentPeriodDays} يوماً.',
                                prefixIcon: const Icon(
                                  Icons.timer_outlined,
                                  size: 20,
                                  color: AppColors.accentGold,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'طريقة تذكير العميل',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 14,
                                color: _textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final m in DebtReminderMode.values)
                                  ChoiceChip(
                                    label: Text(m.label),
                                    selected: _data.reminderMode == m,
                                    onSelected: (_) => setState(
                                      () => _data =
                                          _data.copyWith(reminderMode: m),
                                    ),
                                  ),
                              ],
                            ),
                            if (_isAuto(_data.reminderMode)) ...[
                              const SizedBox(height: 10),
                              Text(
                                'رسالة واتساب واحدة للعميل يوم تأخّر دينه، '
                                'بمجموع دينه وتاريخ أقدم فاتورة. تُحسب '
                                'الديون التي تتأخر من يوم التفعيل، وكل '
                                'رسالة تُخصم من رصيد الرسائل.',
                                style: TextStyle(
                                  color: _textSecondary,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _templateLoading
                                    ? 'جاري فحص رسالة التذكير…'
                                    : debtTemplateStatusAr(_templateStatus),
                                key: const ValueKey('debtTemplateStatus'),
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: _templateStatus == 'approved'
                                      ? Colors.green.shade700
                                      : _textPrimary,
                                  height: 1.4,
                                ),
                              ),
                              const SizedBox(height: 12),
                              const WaCustomTextSection(
                                kind: WaCustomTextKind.debt,
                                readyHintAr: 'رسالة تذكير الدين المعتمدة من نابو',
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 16),
                        _section(
                          icon: Icons.gavel_outlined,
                          title: 'الفرض عند البيع',
                          subtitle:
                              'عند التعطيل، يُسمح بالتجاوز لكن تبقى الأرقام مرجعاً لك يدوياً.',
                          children: [
                            _switchTile(
                              title: 'منع تجاوز سقف العميل',
                              subtitle:
                                  'يمنع حفظ فاتورة دين جديدة إذا تجاوز العميل الحد المحدد في «أقصى مجموع لكل عميل».',
                              value: _data.enforceCustomerCapAtSale,
                              onChanged: (v) => setState(
                                () => _data = _data.copyWith(
                                  enforceCustomerCapAtSale: v,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            _switchTile(
                              title: 'منع تجاوز سقف الفاتورة الواحدة',
                              subtitle:
                                  'يمنع الحفظ إذا تجاوز المتبقي في هذه الفاتورة الحد المحدد لكل فاتورة.',
                              value: _data.enforceSingleInvoiceCapAtSale,
                              onChanged: (v) => setState(
                                () => _data = _data.copyWith(
                                  enforceSingleInvoiceCapAtSale: v,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(context).push<void>(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    const CustomerDebtLinkingScreen(),
                              ),
                            );
                          },
                          icon: const Icon(Icons.link_rounded),
                          label: const Text('مراجعة وربط ديون قديمة'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.accentGold,
                            side: BorderSide(
                              color: AppColors.accentGold.withValues(alpha: 0.5),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                        const SizedBox(height: 28),
                        FilledButton.icon(
                          onPressed: _save,
                          icon: const Icon(Icons.save_outlined, size: 22),
                          label: const Padding(
                            padding: EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              'حفظ الإعدادات',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.accentGold.withValues(alpha: 0.2),
                            foregroundColor: AppColors.accentGold,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
