import 'dart:async';

import 'package:flutter/material.dart';

import '../services/wa_followup_period.dart';
import '../services/wa_messages_hub_service.dart';
import '../services/wa_oil_followup_scheduler.dart';
import 'wa_reminder_line.dart';

/// «سيارات بمدة خاصة» في صفحة التذكير: ما اختاره الموظف لكل سيارة من البطاقة،
/// مع تغييره أو إعادته لمدة المحل. السيرفر يعيد حساب تذكيرها المحجوز.
class WaCarOverridesSection extends StatefulWidget {
  const WaCarOverridesSection({super.key, this.service});

  final WaMessagesHubService? service;

  @override
  State<WaCarOverridesSection> createState() => _WaCarOverridesSectionState();
}

class _WaCarOverridesSectionState extends State<WaCarOverridesSection> {
  static const _collapsed = 5;

  late final WaMessagesHubService _svc =
      widget.service ?? WaMessagesHubService.instance;
  List<WaCarOverride>? _rows;
  bool _failed = false;
  bool _showAll = false;
  String? _busyPlate;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final rows = await _svc.loadCarOverrides();
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _failed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  Future<void> _edit(WaCarOverride row) async {
    final info = await WaOilFollowupScheduler.instance.cardInfo(
      plateKey: row.plateKey,
    );
    if (!mounted) return;
    final pick = await WaReminderPeriodSheet.show(
      context,
      info: info,
      current: row.choice,
      plateLabel: row.plateDisplay,
    );
    if (pick == null || !mounted || pick.choice == row.choice) return;
    setState(() => _busyPlate = row.plateKey);
    try {
      await _svc.setCarOverride(row.plateKey, pick.choice);
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            pick.choice.mode == WaFollowupChoiceMode.shopDefault
                ? 'عادت السيارة ${row.plateDisplay} لمدة المحل'
                : 'حُفظ للسيارة ${row.plateDisplay}',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذّر الحفظ. تأكد من الاتصال.')),
      );
    } finally {
      if (mounted) setState(() => _busyPlate = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final rows = _rows;
    Widget box(List<Widget> children) => Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(children: children),
    );

    if (_failed) {
      return box([
        ListTile(
          title: const Text('تعذّر تحميل السيارات'),
          trailing: TextButton(
            onPressed: () => unawaited(_load()),
            child: const Text('إعادة المحاولة'),
          ),
        ),
      ]);
    }
    if (rows == null) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (rows.isEmpty) {
      return box([
        Padding(
          padding: const EdgeInsets.all(14),
          child: Text(
            'كل السيارات على مدة المحل. لتغيير مدة سيارة: اضغط سطر «التذكير» '
            'في بطاقة الغيار.',
            style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
          ),
        ),
      ]);
    }
    final shown = _showAll ? rows : rows.take(_collapsed).toList();
    return box([
      for (final r in shown)
        ListTile(
          key: Key('car-override-${r.plateKey}'),
          leading: Icon(
            r.choice.mode == WaFollowupChoiceMode.off
                ? Icons.notifications_paused_outlined
                : Icons.notifications_active_outlined,
            color: r.choice.mode == WaFollowupChoiceMode.off
                ? cs.outline
                : cs.primary,
          ),
          title: Text(
            r.plateDisplay,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            r.choice.mode == WaFollowupChoiceMode.off
                ? 'بلا تذكير'
                : 'بعد ${r.choice.period!.label}',
          ),
          trailing: _busyPlate == r.plateKey
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.chevron_left_rounded),
          onTap: _busyPlate == null ? () => unawaited(_edit(r)) : null,
        ),
      if (rows.length > _collapsed)
        TextButton(
          onPressed: () => setState(() => _showAll = !_showAll),
          child: Text(_showAll ? 'عرض أقل' : 'عرض الكل (${rows.length})'),
        ),
    ]);
  }
}
