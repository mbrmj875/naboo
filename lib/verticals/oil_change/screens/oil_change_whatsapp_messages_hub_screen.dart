import 'dart:async';

import 'package:flutter/material.dart';

import '../../../models/debt_settings_data.dart';
import '../../../navigation/content_navigation.dart';
import '../../../screens/debts/debt_settings_screen.dart';
import '../../../services/database_helper.dart';
import '../../../services/debt_auto_reminder_service.dart';
import '../../../theme/design_tokens.dart';
import '../models/tenant_whatsapp_gateway_record.dart';
import '../services/oil_card_whatsapp_settings.dart';
import '../services/wa_followup_period.dart';
import '../services/wa_messages_hub_service.dart';
import '../services/wa_oil_followup_service.dart';
import '../services/whatsapp_responder_repository.dart';
import '../widgets/oil_change_form_theme.dart';
import 'oil_change_whatsapp_campaigns_screen.dart';
import 'oil_change_whatsapp_card_shape_screen.dart';
import 'oil_change_whatsapp_followup_screen.dart';
import 'oil_change_whatsapp_messages_screen.dart';
import 'whatsapp_responder_page_screen.dart';
import '../services/wa_campaign_service.dart';
import '../services/wa_device_cache.dart';

/// «رسائل واتساب» — كل رسالة يرسلها نابو لزبائن المحل تلقائياً في مكان واحد.
/// docs/specs/whatsapp_messages_hub_plan_ar.md §4 (المرحلة 2).
class OilChangeWhatsappMessagesHubScreen extends StatefulWidget {
  const OilChangeWhatsappMessagesHubScreen({
    super.key,
    required this.provider,
    required this.isOfficialTransport,
  });

  final TenantWhatsappProvider provider;
  final bool isOfficialTransport;

  static Future<void> open(
    BuildContext context, {
    required TenantWhatsappProvider provider,
    required bool isOfficialTransport,
  }) {
    return Navigator.of(context).push<void>(
      FastContentPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => OilChangeWhatsappMessagesHubScreen(
          provider: provider,
          isOfficialTransport: isOfficialTransport,
        ),
      ),
    );
  }

  @override
  State<OilChangeWhatsappMessagesHubScreen> createState() =>
      _OilChangeWhatsappMessagesHubScreenState();
}

/// لون الشارة ومعناها.
enum _Tone { ok, wait, bad, off, info }

class _Status {
  const _Status(this.label, this.tone);
  final String label;
  final _Tone tone;
}

class _OilChangeWhatsappMessagesHubScreenState
    extends State<OilChangeWhatsappMessagesHubScreen> {
  // كل جزء يُحمّل وحده: فشل واحد لا يُخفي البقية.
  WaMessagesHubStats? _stats;
  bool _statsFailed = false;
  OilCardWhatsappSettings? _cardSettings;
  OilCardTemplateStatus? _cardTemplates;
  WaOilFollowupSummary? _followup;
  DebtSettingsData? _debt;
  String? _debtTemplate;
  bool? _responderOn;
  WaCampaign? _bulkOpen;
  bool? _bulkAllowed;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_showCachedThenLoad());
  }

  /// يعرض آخر حالة محفوظة على الجهاز فوراً، ثم يحدّثها من الخادم.
  Future<void> _showCachedThenLoad() async {
    final uid = WaMessagesHubService.currentUserId;
    await Future.wait([
      _try(() async {
        _stats ??= await WaMessagesHubService.instance.cachedStats();
      }),
      _try(() async {
        if (uid == null) return;
        _cardSettings ??=
            await OilCardWhatsappSettingsService.instance.loadCachedLocal(uid);
        if (widget.isOfficialTransport) {
          _cardTemplates ??= await OilCardWhatsappSettingsService.instance
              .loadTemplateStatusCached(widget.provider);
        }
      }),
      _try(() async {
        _followup ??= await WaOilFollowupService.instance.loadSummaryCached(
          isOfficialTransport: widget.isOfficialTransport,
        );
      }),
      _try(() async {
        _debt ??= await DatabaseHelper().getDebtSettings();
        final t = await WaDeviceCache.read('debt_template_status');
        if (t is String) _debtTemplate ??= t;
      }),
      _try(() async {
        final p = await WhatsappResponderRepository.instance
            .loadProfileCached();
        if (p != null) _responderOn ??= p.enabled;
      }),
      _try(() async {
        final c = await WaCampaignService.instance.cached();
        _bulkOpen ??= c?.campaigns.where((x) => x.open).firstOrNull;
        _bulkAllowed ??= (await WaCampaignService.instance.cachedAllPreview())
            ?.allowed;
      }),
    ]);
    if (mounted) setState(() {});
    await _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    await Future.wait([
      _try(() async {
        _stats = await WaMessagesHubService.instance.loadStats();
        _statsFailed = false;
      }, onFail: () => _statsFailed = true),
      _try(() async {
        final uid = WaMessagesHubService.currentUserId;
        if (uid == null) return;
        _cardSettings = await OilCardWhatsappSettingsService.instance.load(uid);
        if (widget.isOfficialTransport) {
          _cardTemplates = await OilCardWhatsappSettingsService.instance
              .loadTemplateStatus(uid, widget.provider);
        }
      }),
      _try(() async {
        _followup = await WaOilFollowupService.instance.loadSummary(
          isOfficialTransport: widget.isOfficialTransport,
        );
      }),
      _try(() async {
        _debt = await DatabaseHelper().getDebtSettings();
        final auto =
            _debt!.reminderMode == DebtReminderMode.auto ||
            _debt!.reminderMode == DebtReminderMode.both;
        if (auto) {
          _debtTemplate = await DebtAutoReminderService.instance
              .templateStatus();
          if (_debtTemplate != null) {
            unawaited(
              WaDeviceCache.write('debt_template_status', _debtTemplate),
            );
          }
        }
      }),
      _try(() async {
        final p = await WhatsappResponderRepository.instance.loadProfile();
        _responderOn = p.enabled;
      }),
      if (widget.isOfficialTransport)
        _try(() async {
          final list = await WaCampaignService.instance.campaigns(limit: 5);
          _bulkOpen = list.where((x) => x.open).firstOrNull;
          _bulkAllowed = (await WaCampaignService.instance.preview(
            const WaAudienceFilter(),
            limit: 1,
          )).allowed;
        }),
    ]);
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _try(Future<void> Function() fn, {VoidCallback? onFail}) async {
    try {
      await fn().timeout(const Duration(seconds: 15));
    } catch (_) {
      onFail?.call();
    }
  }

  Future<void> _openAndReload(Future<void> Function() open) async {
    await open();
    if (mounted) unawaited(_load());
  }

  // ── حالات الأقسام ─────────────────────────────────────────────────────────

  _Status _bulkStatus() {
    if (!widget.isOfficialTransport || _bulkAllowed == false) {
      return const _Status('تحتاج رقمك الخاص', _Tone.off);
    }
    final c = _bulkOpen;
    if (c == null) return const _Status('جاهزة', _Tone.info);
    if (c.paused) return const _Status('متوقفة — افتح', _Tone.bad);
    return _Status('تُرسل ${c.sent} من ${c.total}', _Tone.wait);
  }

  _Status _cardStatus() {
    if (!widget.isOfficialTransport) {
      return const _Status('لا تحتاج موافقة واتساب', _Tone.info);
    }
    final t = _cardTemplates;
    final mode = _cardSettings?.mode ?? OilCardWhatsappMode.image;
    if (t == null) return const _Status('يعمل', _Tone.ok);
    if (t.readyFor(mode)) return const _Status('معتمد', _Tone.ok);
    if (t.pendingFor(mode)) {
      return const _Status('بانتظار موافقة واتساب', _Tone.wait);
    }
    return const _Status('يُرسل بالشكل السابق', _Tone.wait);
  }

  String _cardWhen() {
    final s = _cardSettings;
    final shape = s == null
        ? ''
        : s.isImage
        ? ' · صورة الإيصال'
        : ' · نص';
    return 'بعد حفظ كل بطاقة$shape';
  }

  _Status _followupStatus() {
    final f = _followup;
    if (f == null || f.schemaMissing) {
      return const _Status('غير مضبوط', _Tone.off);
    }
    if (!f.enabled) return const _Status('متوقف', _Tone.off);
    return switch (f.templateStatus) {
      WaFollowupTemplateUiStatus.approved ||
      WaFollowupTemplateUiStatus.qrReady => const _Status('يعمل', _Tone.ok),
      WaFollowupTemplateUiStatus.pending => const _Status(
        'بانتظار موافقة واتساب',
        _Tone.wait,
      ),
      WaFollowupTemplateUiStatus.rejected => const _Status(
        'رفض واتساب النص',
        _Tone.bad,
      ),
      _ => const _Status('أرسل النص للمراجعة', _Tone.wait),
    };
  }

  String _followupWhen() {
    final f = _followup;
    if (f == null || f.schemaMissing || !f.enabled) {
      return 'بعد كل غيار فيه زيت، بالمدة التي تختارها';
    }
    return 'بعد ${f.delayUnit.labelAr(f.delayValue)} من كل غيار فيه زيت';
  }

  _Status _debtStatus() {
    final d = _debt;
    if (d == null) return const _Status('—', _Tone.off);
    switch (d.reminderMode) {
      case DebtReminderMode.none:
        return const _Status('متوقف', _Tone.off);
      case DebtReminderMode.manual:
        return const _Status('يدوي فقط', _Tone.info);
      case DebtReminderMode.auto:
      case DebtReminderMode.both:
        return switch (_debtTemplate) {
          'approved' => const _Status('يعمل', _Tone.ok),
          'pending' => const _Status('بانتظار موافقة واتساب', _Tone.wait),
          'rejected' => const _Status('رفض واتساب النص', _Tone.bad),
          'not_official' => const _Status('يحتاج الربط الرسمي', _Tone.bad),
          _ => const _Status('تلقائي', _Tone.info),
        };
    }
  }

  _Status _repliesStatus() => switch (_responderOn) {
    true => const _Status('المجيب الذكي يعمل', _Tone.ok),
    false => const _Status('الرد على التقييم فقط', _Tone.info),
    null => const _Status('—', _Tone.off),
  };

  // ── الواجهة ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    return Theme(
      data: OilChangeFormTheme.wrap(context, base),
      child: Builder(
        builder: (context) {
          final cs = Theme.of(context).colorScheme;
          final s = _stats;
          return Scaffold(
            backgroundColor: cs.surface,
            appBar: OilChangeFormTheme.appBar(
              context: context,
              title: 'رسائل واتساب',
              actions: [
                IconButton(
                  tooltip: 'تحديث',
                  onPressed: _loading ? null : () => unawaited(_load()),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            body: RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                children: [
                  Text(
                    'كل رسالة يرسلها نابو لزبائنك تلقائياً. اضغط على أي قسم '
                    'لترى ما يصل للزبون وتتحكم به.',
                    style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
                  ),
                  if (_loading && s == null) ...[
                    const SizedBox(height: 24),
                    const Center(child: CircularProgressIndicator()),
                  ],
                  if (_statsFailed)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        s != null
                            ? 'بلا إنترنت: هذه آخر أرقام محفوظة على الجهاز.'
                            : 'تعذّر جلب أعداد الرسائل الآن (يحتاج إنترنت). الأقسام تعمل.',
                        style: TextStyle(color: cs.error, fontSize: 12.5),
                      ),
                    ),
                  const SizedBox(height: 14),
                  _SectionCard(
                    key: const Key('hub-card'),
                    icon: Icons.receipt_long_rounded,
                    title: 'بطاقة الغيار',
                    when: _cardWhen(),
                    status: _cardStatus(),
                    stats: s?.card,
                    days: s?.days,
                    onTap: () => _openAndReload(
                      () => OilChangeWhatsappCardShapeScreen.open(
                        context,
                        provider: widget.provider,
                        isOfficialTransport: widget.isOfficialTransport,
                      ),
                    ),
                  ),
                  _SectionCard(
                    key: const Key('hub-followup'),
                    icon: Icons.schedule_send_rounded,
                    title: 'التذكير بعد الغيار',
                    when: _followupWhen(),
                    status: _followupStatus(),
                    stats: s == null
                        ? null
                        : WaMessageKindStats(
                            total: s.followupSent + s.followupFailed,
                            ok: s.followupSent,
                            failed: s.followupFailed,
                          ),
                    days: s?.days,
                    extra: s == null
                        ? null
                        : [
                            if (s.followupQueued > 0)
                              'القادم: ${waCountReminders(s.followupQueued)}'
                                  '${s.followupNextDue == null ? '' : '، أقربها ${waFollowupDueLabel(s.followupNextDue!, withTime: false)}'}',
                            if (s.carOverrides > 0)
                              '${waCountCars(s.carOverrides)} بمدة خاصة',
                          ].join(' · '),
                    onTap: () => _openAndReload(
                      () => OilChangeWhatsappFollowupScreen.open(
                        context,
                        isOfficialTransport: widget.isOfficialTransport,
                      ),
                    ),
                  ),
                  _SectionCard(
                    key: const Key('hub-debt'),
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'تذكير الديون',
                    when: 'يوم يتأخر دين الزبون',
                    status: _debtStatus(),
                    stats: s?.debt,
                    days: s?.days,
                    onTap: () => _openAndReload(
                      () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const DebtSettingsScreen(),
                        ),
                      ),
                    ),
                  ),
                  _SectionCard(
                    key: const Key('hub-replies'),
                    icon: Icons.forum_outlined,
                    title: 'الرد على الزبون',
                    when:
                        'حين يكتب الزبون للمحل (التقييم، طلب الفاتورة، الأسئلة)',
                    status: _repliesStatus(),
                    stats: s?.replies,
                    days: s?.days,
                    onTap: () => _openAndReload(
                      () => WhatsappResponderPageScreen.open(context),
                    ),
                  ),
                  _SectionCard(
                    key: const Key('hub-bulk'),
                    icon: Icons.campaign_outlined,
                    title: 'الرسائل الجماعية',
                    when: 'عروض وتهاني لمن تختار من الزبائن، بقوالب جاهزة',
                    status: _bulkStatus(),
                    stats: null,
                    days: null,
                    onTap: () => _openAndReload(
                      () => OilChangeWhatsappCampaignsScreen.open(context),
                    ),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    key: const Key('hub-log'),
                    onPressed: () => _openAndReload(
                      () => OilChangeWhatsappMessagesScreen.open(context),
                    ),
                    icon: const Icon(Icons.history_rounded),
                    label: const Text('سجل كل الرسائل (ما وصل وما لم يصل)'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.when,
    required this.status,
    required this.stats,
    required this.days,
    required this.onTap,
    this.extra,
  });

  final IconData icon;
  final String title;
  final String when;
  final _Status status;
  final WaMessageKindStats? stats;
  final int? days;
  final VoidCallback? onTap;
  final String? extra;

  Color _toneColor(ColorScheme cs) => switch (status.tone) {
    _Tone.ok => AppSemanticColors.success,
    _Tone.wait => AppSemanticColors.warning,
    _Tone.bad => cs.error,
    _Tone.info => OilChangeFormTheme.gold,
    _Tone.off => cs.outline,
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tone = _toneColor(cs);
    final st = stats;
    final d = days ?? 30;
    String? countLine;
    if (st != null) {
      countLine = st.total == 0
          ? 'لم يُرسل شيء آخر $d يوماً'
          : 'آخر $d يوماً: وصلت ${st.ok} من ${st.total}';
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(16),
          child: Ink(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 10, 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
              border: Border.all(color: tone.withValues(alpha: 0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tone.withValues(alpha: 0.14),
                  ),
                  child: Icon(icon, color: tone),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                                color: OilChangeFormTheme.emphasisText(context),
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: tone.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              status.label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: tone,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        when,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.3,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      if (countLine != null) ...[
                        const SizedBox(height: 6),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: countLine),
                              if (st!.failed > 0)
                                TextSpan(
                                  text: ' · لم تصل ${st.failed}',
                                  style: TextStyle(
                                    color: cs.error,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                            ],
                          ),
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                        ),
                      ],
                      if (extra != null && extra!.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          extra!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (onTap != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Icon(
                      Icons.chevron_left_rounded,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
