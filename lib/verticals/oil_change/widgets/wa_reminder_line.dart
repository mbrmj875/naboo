import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/wa_followup_period.dart';
import '../services/wa_oil_followup_scheduler.dart';

/// سطر التذكير في بطاقة الغيار (بدل مفتاح «أخبرت الزبون…»): كل زبون مشمول،
/// والضغط يفتح نافذة المدة لهذه السيارة.
class WaReminderLine extends StatelessWidget {
  const WaReminderLine({
    super.key,
    required this.info,
    required this.loading,
    required this.pick,
    required this.onTap,
  });

  /// null بعد التحميل = تعذر الاتصال (يبقى الاختيار ممكناً ويُحفظ مع البطاقة).
  final WaFollowupCardInfo? info;
  final bool loading;

  /// اختيار الموظف في هذه البطاقة (null = لم يغيّر).
  final WaReminderPick? pick;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final i = info;
    final (title, subtitle, icon, tappable) = _describe(i);
    final muted = !tappable;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Material(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: const Key('wa-reminder-line'),
          borderRadius: BorderRadius.circular(12),
          onTap: tappable ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 20, color: muted ? cs.outline : cs.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: muted ? cs.onSurfaceVariant : cs.onSurface,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (loading)
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else if (tappable)
                  Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }

  (String, String?, IconData, bool) _describe(WaFollowupCardInfo? i) {
    if (i != null && !i.enabled) {
      return (
        'التذكير غير مفعّل في المحل',
        'يُفعَّل من ربط واتساب ← تذكير الزبون بعد الغيار',
        Icons.notifications_off_outlined,
        false,
      );
    }
    if (i != null && i.optedOut) {
      return (
        'طلب الزبون إيقاف التذكير',
        'يعيده الزبون بنفسه بإرسال كلمة: تفعيل',
        Icons.notifications_off_outlined,
        false,
      );
    }
    final choice = pick?.choice ?? i?.saved ?? WaFollowupChoice.shopDefault;
    final DateTime? due = pick != null
        ? pick!.due
        : switch (choice.mode) {
            WaFollowupChoiceMode.custom => i?.savedDue,
            WaFollowupChoiceMode.shopDefault => i?.ruleDue,
            WaFollowupChoiceMode.off => null,
          };
    final dueText = due == null
        ? (i == null && !loading ? 'يُحسب الموعد عند الاتصال بالإنترنت' : null)
        : 'يصله ${waFollowupDueLabel(due)}';
    switch (choice.mode) {
      case WaFollowupChoiceMode.off:
        return (
          'بلا تذكير لهذه السيارة',
          'اضغط لتغييره',
          Icons.notifications_paused_outlined,
          true,
        );
      case WaFollowupChoiceMode.custom:
        return (
          'التذكير: بعد ${choice.period!.label} (لهذه السيارة)',
          dueText,
          Icons.notifications_active_outlined,
          true,
        );
      case WaFollowupChoiceMode.shopDefault:
        final rule = i?.rule;
        return (
          rule == null
              ? 'التذكير: بمدة المحل'
              : 'التذكير: بعد ${rule.label} (مدة المحل)',
          dueText,
          Icons.notifications_active_outlined,
          true,
        );
    }
  }
}

/// نافذة مدة التذكير لهذه السيارة. تعيد null عند الإلغاء.
class WaReminderPeriodSheet extends StatefulWidget {
  const WaReminderPeriodSheet({
    super.key,
    required this.info,
    required this.current,
    this.plateLabel,
    this.preview,
  });

  final WaFollowupCardInfo? info;
  final WaFollowupChoice current;
  final String? plateLabel;

  /// للاختبار؛ الافتراضي wa_followup_due_preview على السيرفر.
  final Future<DateTime?> Function(WaFollowupPeriod)? preview;

  static Future<WaReminderPick?> show(
    BuildContext context, {
    required WaFollowupCardInfo? info,
    required WaFollowupChoice current,
    String? plateLabel,
  }) {
    return showModalBottomSheet<WaReminderPick>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => WaReminderPeriodSheet(
        info: info,
        current: current,
        plateLabel: plateLabel,
      ),
    );
  }

  @override
  State<WaReminderPeriodSheet> createState() => _WaReminderPeriodSheetState();
}

class _WaReminderPeriodSheetState extends State<WaReminderPeriodSheet> {
  static const _quick = [
    WaFollowupPeriod(2, 'week'),
    WaFollowupPeriod(1, 'month'),
    WaFollowupPeriod(2, 'month'),
    WaFollowupPeriod(3, 'month'),
    WaFollowupPeriod(6, 'month'),
  ];
  static const _units = {'day': 'يوم', 'week': 'أسبوع', 'month': 'شهر'};

  late WaFollowupChoice _choice = widget.current;
  final _number = TextEditingController();
  String _unit = 'day';
  bool _otherOpen = false;

  DateTime? _due;
  bool _dueLoading = false;
  bool _dueFailed = false;
  int _dueSeq = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    final p = widget.current.period;
    if (widget.current.mode == WaFollowupChoiceMode.custom &&
        p != null &&
        !_quick.contains(p)) {
      _otherOpen = true;
      _number.text = '${p.value}';
      _unit = _units.containsKey(p.unit) ? p.unit : 'day';
    }
    _refreshDue();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _number.dispose();
    super.dispose();
  }

  WaFollowupPeriod? get _otherPeriod {
    final n = int.tryParse(_number.text.trim());
    if (n == null) return null;
    final p = WaFollowupPeriod(n, _unit);
    return p.isValidForCar ? p : null;
  }

  bool get _canSave =>
      _choice.mode != WaFollowupChoiceMode.custom ||
      (_choice.period?.isValidForCar ?? false);

  void _select(WaFollowupChoice c) {
    setState(() => _choice = c);
    _refreshDue();
  }

  void _onOtherChanged() {
    // عدد فارغ أو خارج الحد يبقى «مخصصاً» غير صالح فيتعطل زر الاعتماد.
    final n = int.tryParse(_number.text.trim()) ?? 0;
    setState(() {
      _choice = WaFollowupChoice.custom(WaFollowupPeriod(n, _unit));
    });
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _refreshDue);
  }

  Future<void> _refreshDue() async {
    final seq = ++_dueSeq;
    final c = _choice;
    if (c.mode == WaFollowupChoiceMode.off) {
      setState(() {
        _due = null;
        _dueLoading = false;
        _dueFailed = false;
      });
      return;
    }
    if (c.mode == WaFollowupChoiceMode.shopDefault) {
      setState(() {
        _due = widget.info?.ruleDue;
        _dueLoading = false;
        _dueFailed = widget.info?.ruleDue == null;
      });
      return;
    }
    final p = c.period;
    if (p == null || !p.isValidForCar) {
      setState(() {
        _due = null;
        _dueLoading = false;
        _dueFailed = false;
      });
      return;
    }
    setState(() => _dueLoading = true);
    final fn = widget.preview ?? WaOilFollowupScheduler.instance.duePreview;
    final due = await fn(p);
    if (!mounted || seq != _dueSeq) return;
    setState(() {
      _due = due;
      _dueLoading = false;
      _dueFailed = due == null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rule = widget.info?.rule;
    final otherInvalid =
        _otherOpen && _number.text.trim().isNotEmpty && _otherPeriod == null;
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'متى يصل التذكير لهذا الزبون؟',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              widget.plateLabel == null || widget.plateLabel!.trim().isEmpty
                  ? 'تُحفظ المدة لهذه السيارة وتُستعمل في زياراتها القادمة.'
                  : 'تُحفظ المدة للسيارة ${widget.plateLabel!.trim()} وتُستعمل في زياراتها القادمة.',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 14),
            _option(
              key: 'wa-period-default',
              selected: _choice.mode == WaFollowupChoiceMode.shopDefault,
              title: rule == null ? 'مدة المحل' : 'مدة المحل (${rule.label})',
              onTap: () {
                setState(() => _otherOpen = false);
                _select(WaFollowupChoice.shopDefault);
              },
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in _quick)
                  ChoiceChip(
                    key: Key('wa-period-${p.value}-${p.unit}'),
                    label: Text(p.label),
                    selected:
                        !_otherOpen &&
                        _choice.mode == WaFollowupChoiceMode.custom &&
                        _choice.period == p,
                    onSelected: (_) {
                      setState(() => _otherOpen = false);
                      _select(WaFollowupChoice.custom(p));
                    },
                  ),
                ChoiceChip(
                  key: const Key('wa-period-other'),
                  label: const Text('مدة أخرى'),
                  selected: _otherOpen,
                  onSelected: (_) {
                    setState(() => _otherOpen = true);
                    _onOtherChanged();
                  },
                ),
              ],
            ),
            if (_otherOpen) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  SizedBox(
                    width: 96,
                    child: TextField(
                      key: const Key('wa-period-number'),
                      controller: _number,
                      autofocus: _number.text.isEmpty,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(3),
                      ],
                      textAlign: TextAlign.center,
                      decoration: const InputDecoration(
                        labelText: 'العدد',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => _onOtherChanged(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SegmentedButton<String>(
                      key: const Key('wa-period-unit'),
                      segments: [
                        for (final e in _units.entries)
                          ButtonSegment(value: e.key, label: Text(e.value)),
                      ],
                      selected: {_unit},
                      showSelectedIcon: false,
                      onSelectionChanged: (s) {
                        setState(() => _unit = s.first);
                        _onOtherChanged();
                      },
                    ),
                  ),
                ],
              ),
              if (otherInvalid)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    'الحد: ${WaFollowupPeriod.maxFor(_unit)} ${_units[_unit]}',
                    style: TextStyle(color: cs.error, fontSize: 12.5),
                  ),
                ),
            ],
            const SizedBox(height: 10),
            _option(
              key: 'wa-period-off',
              selected: _choice.mode == WaFollowupChoiceMode.off,
              title: 'بلا تذكير لهذا الزبون',
              onTap: () {
                setState(() => _otherOpen = false);
                _select(WaFollowupChoice.off);
              },
            ),
            const SizedBox(height: 14),
            _DueBox(
              loading: _dueLoading,
              off: _choice.mode == WaFollowupChoiceMode.off,
              due: _due,
              failed: _dueFailed,
            ),
            const SizedBox(height: 14),
            FilledButton(
              key: const Key('wa-period-save'),
              onPressed: _canSave && !_dueLoading
                  ? () => Navigator.pop(context, WaReminderPick(_choice, _due))
                  : null,
              child: const Text('اعتماد'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _option({
    required String key,
    required bool selected,
    required String title,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      // primaryContainer داكن في ثيم البطاقة فيختفي النص؛ تظليل خفيف + إطار بدلاً منه.
      color: selected
          ? cs.primary.withValues(alpha: 0.10)
          : cs.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? cs.primary : Colors.transparent,
          width: 1.5,
        ),
      ),
      child: InkWell(
        key: Key(key),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 20,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DueBox extends StatelessWidget {
  const _DueBox({
    required this.loading,
    required this.off,
    required this.due,
    required this.failed,
  });

  final bool loading;
  final bool off;
  final DateTime? due;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final String text;
    if (off) {
      text = 'لن يصل هذا الزبون تذكير عن هذه السيارة.';
    } else if (loading) {
      text = 'يحسب الموعد…';
    } else if (due != null) {
      text = 'يصله يوم ${waFollowupDueLabel(due!)}';
    } else if (failed) {
      text =
          'تعذّر حساب الموعد الآن (لا اتصال). يُحفظ اختيارك ويُحسب عند الاتصال.';
    } else {
      text = 'اكتب المدة.';
    }
    return Container(
      key: const Key('wa-period-due'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.secondaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.event_rounded, size: 20, color: cs.onSecondaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: cs.onSecondaryContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
