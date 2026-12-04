import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' as intl;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../utils/app_logger.dart';
import '../services/wa_messages_hub_service.dart';
import '../utils/whatsapp_failure_reason_ar.dart';
import 'oil_change_form_theme.dart';

/// قسم من أقسام «رسائل واتساب» وما يخصه من سجل الرسائل.
enum WaMessageKind {
  card(['oil_change_card']),
  followup(['oil_change_followup']),
  debt(['debt_reminder']),
  replies(['rating_auto_reply', 'oil_change_card_pdf']);

  const WaMessageKind(this.templateKeys);

  final List<String> templateKeys;

  /// نفس أرقام صفحة «رسائل واتساب» حتى يطابق ما في القسم ما في الصفحة.
  WaMessageKindStats statsFrom(WaMessagesHubStats s) {
    switch (this) {
      case WaMessageKind.card:
        return s.card;
      case WaMessageKind.followup:
        return WaMessageKindStats(
          total: s.followupSent + s.followupFailed,
          ok: s.followupSent,
          failed: s.followupFailed,
        );
      case WaMessageKind.debt:
        return s.debt;
      case WaMessageKind.replies:
        return s.replies;
    }
  }
}

/// سطر رسالة واحدة في جزء «رسائل هذا القسم».
class WaKindMessageRow {
  const WaKindMessageRow({
    required this.createdAt,
    required this.status,
    required this.toPhone,
    this.templateKey = '',
    this.error = '',
    this.payload = const {},
  });

  factory WaKindMessageRow.fromMap(Map<String, dynamic> m) {
    final p = m['card_payload'];
    return WaKindMessageRow(
      createdAt:
          DateTime.tryParse('${m['created_at'] ?? ''}')?.toLocal() ??
              DateTime.now(),
      status: '${m['status'] ?? ''}'.trim().toLowerCase(),
      toPhone: '${m['to_phone'] ?? ''}'.trim(),
      templateKey: '${m['template_key'] ?? ''}',
      error: '${m['error'] ?? ''}',
      payload: p is Map
          ? p.map((k, v) => MapEntry('$k', v == null ? '' : '$v'))
          : const {},
    );
  }

  final DateTime createdAt;
  final String status;
  final String toPhone;
  final String templateKey;
  final String error;
  final Map<String, String> payload;

  Map<String, dynamic> toMap() => {
        'created_at': createdAt.toUtc().toIso8601String(),
        'status': status,
        'to_phone': toPhone,
        'template_key': templateKey,
        'error': error,
        // الحقول التي يعرضها السطر فقط — لا تُحفظ البطاقة كاملة على الجهاز.
        'card_payload': {
          for (final k in const ['customer', 'car', 'plate', 'amount'])
            if ((payload[k] ?? '').isNotEmpty) k: payload[k],
        },
      };

  /// نفس قسمة صفحة «رسائل واتساب»: أُرسلت أو وصلت أو قُرئت = وصلت.
  bool get ok => status == 'sent' || status == 'delivered' || status == 'read';

  bool get failed => status == 'failed' || status == 'rejected';

  String get statusLabelAr {
    switch (status) {
      case 'read':
        return 'قرأها';
      case 'delivered':
        return 'وصلت';
      case 'sent':
        return 'أُرسلت';
      case 'failed':
      case 'rejected':
        return 'لم تصل';
      default:
        return 'قيد الإرسال';
    }
  }

  /// اسم الزبون إن وُجد، وإلا رقمه.
  String get who {
    final name = (payload['customer'] ?? '').trim();
    if (name.isNotEmpty) return name;
    return phoneLabel;
  }

  String get phoneLabel {
    final d = toPhone.replaceAll(RegExp(r'\D'), '');
    if (d.isEmpty) return 'رقم غير معروف';
    // رقم محلي (07…) يبقى كما هو؛ الدولي يأخذ +.
    return d.startsWith('0') ? d : '+$d';
  }

  /// تفصيل صغير تحت الاسم: السيارة أو مبلغ الدين أو نوع الرد.
  String get detail {
    final parts = <String>[];
    final car = (payload['car'] ?? '').trim();
    final plate = (payload['plate'] ?? '').trim();
    if (car.isNotEmpty) parts.add(car);
    if (plate.isNotEmpty) parts.add(plate);
    final amount = (payload['amount'] ?? '').trim();
    if (amount.isNotEmpty) parts.add('الدين $amount');
    if (templateKey == 'oil_change_card_pdf') parts.add('ملف الفاتورة');
    if (templateKey == 'rating_auto_reply') parts.add('رد تلقائي');
    if ((payload['customer'] ?? '').trim().isNotEmpty) parts.add(phoneLabel);
    return parts.join(' · ');
  }

  String get failureAr => WhatsappFailureReasonAr.parse(error).messageAr;
}

/// جزء «رسائل هذا القسم» داخل صفحة كل قسم: لمن أُرسلت آخر 30 يوماً، وما وصل
/// وما لم يصل ولماذا. يُعرض فوراً من آخر نسخة على الجهاز ثم يتحدث من الخادم.
class WaKindMessagesSection extends StatefulWidget {
  const WaKindMessagesSection({
    super.key,
    required this.kind,
    this.days = 30,
    this.hideWhenEmpty = false,
    this.loader,
  });

  final WaMessageKind kind;
  final int days;

  /// يختفي الجزء إن لم تُرسل أي رسالة (قسم مطفأ لم يُرسل شيئاً).
  final bool hideWhenEmpty;

  /// للاختبار: بديل عن الخادم.
  final Future<({WaMessageKindStats stats, List<WaKindMessageRow> rows})>
      Function()? loader;

  @override
  State<WaKindMessagesSection> createState() => _WaKindMessagesSectionState();
}

class _WaKindMessagesSectionState extends State<WaKindMessagesSection> {
  static const _shown = 5;
  static const _limit = 100;

  WaMessageKindStats? _stats;
  List<WaKindMessageRow> _rows = const [];
  bool _loading = true;
  bool _offline = false;
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String? get _cacheKey {
    if (widget.loader != null) return null;
    final uid = Supabase.instance.client.auth.currentUser?.id;
    if (uid == null) return null;
    return 'wa_kind_msgs_v1:$uid:${widget.kind.name}';
  }

  Future<({WaMessageKindStats stats, List<WaKindMessageRow> rows})>
      _fetch() async {
    final client = Supabase.instance.client;
    final since = DateTime.now()
        .toUtc()
        .subtract(Duration(days: widget.days))
        .toIso8601String();
    final results = await Future.wait<Object?>([
      WaMessagesHubService.instance.loadStats(days: widget.days),
      client
          .from('whatsapp_message_logs')
          .select('created_at, status, to_phone, template_key, error, '
              'card_payload')
          .inFilter('template_key', widget.kind.templateKeys)
          .gte('created_at', since)
          .order('created_at', ascending: false)
          .limit(_limit),
    ]).timeout(const Duration(seconds: 15));
    final stats = widget.kind.statsFrom(results[0]! as WaMessagesHubStats);
    final rows = (results[1]! as List)
        .map((r) => WaKindMessageRow.fromMap(Map<String, dynamic>.from(r as Map)))
        .toList();
    return (stats: stats, rows: rows);
  }

  Future<void> _load() async {
    final key = _cacheKey;
    SharedPreferences? prefs;
    if (widget.loader == null && key != null) {
      try {
        prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(key);
        if (raw != null && mounted) {
          final m = jsonDecode(raw) as Map;
          setState(() {
            _stats = WaMessageKindStats.fromJson(m['stats']);
            _rows = [
              for (final r in (m['rows'] as List? ?? const []))
                WaKindMessageRow.fromMap(Map<String, dynamic>.from(r as Map)),
            ];
            _loading = false;
          });
        }
      } catch (_) {}
    }
    try {
      final res = await (widget.loader ?? _fetch)();
      if (!mounted) return;
      setState(() {
        _stats = res.stats;
        _rows = res.rows;
        _loading = false;
        _offline = false;
      });
      if (prefs != null && key != null) {
        unawaited(prefs.setString(
          key,
          jsonEncode({
            'stats': {
              'total': res.stats.total,
              'ok': res.stats.ok,
              'failed': res.stats.failed,
            },
            'rows': [for (final r in res.rows.take(30)) r.toMap()],
          }),
        ));
      }
    } catch (e) {
      AppLogger.warn('wa_kind_msgs', 'load ${widget.kind.name} failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _offline = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final muted = OilChangeFormTheme.secondaryText(context);
    final st = _stats;
    final d = widget.days;
    final failedRows = _rows.where((r) => r.failed).length;
    final visible = _expanded ? _rows : _rows.take(_shown).toList();
    if (widget.hideWhenEmpty &&
        _rows.isEmpty &&
        (st == null || st.total == 0)) {
      return const SizedBox.shrink();
    }

    String summary;
    if (st == null) {
      summary = _loading ? 'جاري جلب الرسائل…' : 'لا تتوفر الأرقام الآن';
    } else if (st.total == 0) {
      summary = 'لم يُرسل شيء آخر $d يوماً';
    } else {
      summary = 'آخر $d يوماً: وصلت ${st.ok} من ${st.total}'
          '${st.failed > 0 ? ' · لم تصل ${st.failed}' : ''}';
    }

    return Container(
      key: Key('wa-kind-msgs-${widget.kind.name}'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
        border: Border.all(
          color: OilChangeFormTheme.goldOf(context).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.history_rounded,
                  size: 20, color: OilChangeFormTheme.goldOf(context)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'رسائل هذا القسم',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: OilChangeFormTheme.emphasisText(context),
                  ),
                ),
              ),
              if (_loading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            summary,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: (st?.failed ?? 0) > 0
                  ? cs.error
                  : OilChangeFormTheme.emphasisText(context),
            ),
          ),
          if (_offline)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _rows.isEmpty
                    ? 'تعذّر جلب الرسائل الآن (يحتاج إنترنت).'
                    : 'بلا إنترنت: هذه آخر نسخة محفوظة على الجهاز.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ),
          if (_rows.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final r in visible) _RowTile(row: r),
            if (_rows.length > _shown)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(
                    _expanded
                        ? 'عرض أقل'
                        : 'عرض الكل (${_rows.length})'
                            '${failedRows > 0 ? ' · منها $failedRows لم تصل' : ''}',
                  ),
                ),
              ),
            if (_rows.length >= _limit && _expanded)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'تظهر آخر $_limit رسالة. الباقي في «سجل كل الرسائل».',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
              ),
          ] else if (!_loading && !_offline)
            const SizedBox(height: 6),
        ],
      ),
    );
  }
}

class _RowTile extends StatelessWidget {
  const _RowTile({required this.row});

  final WaKindMessageRow row;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final muted = OilChangeFormTheme.secondaryText(context);
    final tone = row.failed
        ? cs.error
        : row.ok
            ? const Color(0xFF16A34A)
            : muted;
    final when = intl.DateFormat('d/M  HH:mm').format(row.createdAt);
    final detail = row.detail;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: muted.withValues(alpha: 0.18)),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.who,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: OilChangeFormTheme.emphasisText(context),
                  ),
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    textDirection: TextDirection.rtl,
                    style: TextStyle(color: muted, fontSize: 12),
                  ),
                if (row.failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      row.failureAr,
                      style: TextStyle(color: cs.error, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: tone.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  row.statusLabelAr,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: tone,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(when, style: TextStyle(color: muted, fontSize: 11)),
            ],
          ),
        ],
      ),
    );
  }
}
