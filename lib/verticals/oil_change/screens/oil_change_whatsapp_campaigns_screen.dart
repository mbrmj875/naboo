import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../navigation/content_navigation.dart';
import '../../../theme/design_tokens.dart';
import '../services/wa_campaign_service.dart';
import '../widgets/oil_change_form_theme.dart';
import 'oil_change_whatsapp_campaign_create_screen.dart';

/// الرسائل الجماعية: الحملات، القوالب (جاهزة وخاصة)، وبدء رسالة جديدة.
/// تُعرض من آخر نسخة على الجهاز فوراً ثم تتحدث من الخادم.
class OilChangeWhatsappCampaignsScreen extends StatefulWidget {
  const OilChangeWhatsappCampaignsScreen({super.key, this.service});

  /// للاختبار فقط.
  final WaCampaignService? service;

  static Future<void> open(BuildContext context) {
    return Navigator.of(context).push<void>(
      FastContentPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const OilChangeWhatsappCampaignsScreen(),
      ),
    );
  }

  @override
  State<OilChangeWhatsappCampaignsScreen> createState() =>
      _OilChangeWhatsappCampaignsScreenState();
}

class _OilChangeWhatsappCampaignsScreenState
    extends State<OilChangeWhatsappCampaignsScreen> {
  WaCampaignService get _svc => widget.service ?? WaCampaignService.instance;

  List<WaReadyTemplate> _ready = const [];
  List<WaCampaignTemplate> _templates = const [];
  List<WaCampaign> _campaigns = const [];
  WaAudiencePreview? _audience;
  bool _hasData = false;
  bool _loading = true;
  bool _offline = false;
  bool _busy = false;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    unawaited(_load(initial: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool initial = false}) async {
    if (initial) {
      final c = await _svc.cached();
      final a = await _svc.cachedAllPreview();
      if (!mounted) return;
      if (c != null || a != null) {
        setState(() {
          if (c != null) {
            _ready = c.ready;
            _templates = c.templates;
            _campaigns = c.campaigns;
          }
          _audience = a;
          _hasData = true;
          _loading = false;
        });
      }
    }
    try {
      final results = await Future.wait<Object?>([
        _svc.readyCatalog(),
        _svc.templates(),
        _svc.campaigns(),
        _svc.preview(const WaAudienceFilter(), limit: 1),
      ]).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() {
        _ready = results[0]! as List<WaReadyTemplate>;
        _templates = results[1]! as List<WaCampaignTemplate>;
        _campaigns = results[2]! as List<WaCampaign>;
        _audience = results[3] as WaAudiencePreview?;
        _hasData = true;
        _loading = false;
        _offline = false;
      });
      _schedulePoll();
      if (_templates.any((t) => t.pending)) unawaited(_refreshStatuses());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _offline = true;
      });
    }
  }

  /// حملة جارية: تحديث هادئ كل 20 ثانية لرؤية التقدم.
  void _schedulePoll() {
    _poll?.cancel();
    if (!_campaigns.any((c) => c.active)) return;
    _poll = Timer(const Duration(seconds: 20), () {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _refreshStatuses() async {
    try {
      final n = await _svc.refreshTemplateStatuses();
      if (n > 0 && mounted) {
        final t = await _svc.templates();
        if (mounted) setState(() => _templates = t);
      }
    } catch (_) {}
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } catch (_) {
      _snack('تعذّر الآن. تأكد من الإنترنت وأعد المحاولة.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _allowed => _audience?.allowed ?? true;
  WaCampaign? get _openCampaign =>
      _campaigns.where((c) => c.open).firstOrNull;

  Future<void> _startNew() async {
    final approved = _templates.where((t) => t.approved).toList();
    if (approved.isEmpty) {
      _snack('تحتاج قالباً معتمداً من واتساب أولاً. اختر قالباً جاهزاً أو اكتب قالبك.');
      return;
    }
    final created = await OilChangeWhatsappCampaignCreateScreen.open(
      context,
      templates: approved,
    );
    if (created == true) {
      _snack('بدأت الرسالة الجماعية. تُرسل بين 10 صباحاً و9 مساءً.');
      await _load();
    }
  }

  Future<void> _cancel(WaCampaign c) async {
    final ok = await _confirm(
      title: 'إلغاء الرسالة الجماعية؟',
      body: 'لن تُرسل لمن تبقى (${c.remaining} زبون). ما أُرسل لا يرجع.',
      yes: 'ألغِ الباقي',
    );
    if (!ok) return;
    await _run(() async {
      final res = await _svc.cancel(c.id);
      _snack(res['ok'] == true ? 'أُلغيت.' : 'لم تعد جارية.');
      await _load();
    });
  }

  Future<void> _resume(WaCampaign c) async {
    await _run(() async {
      final res = await _svc.resume(c.id);
      _snack(res['ok'] == true ? 'تكمل الإرسال.' : 'ليست متوقفة.');
      await _load();
    });
  }

  Future<void> _useReady(WaReadyTemplate r) async {
    await _run(() async {
      final res = await _svc.useReady(r.key);
      _snack(
        res.messageAr ??
            (res.ok
                ? 'أُرسل القالب لواتساب للموافقة (عادة دقائق).'
                : 'تعذّر إرسال القالب.'),
      );
      await _load();
    });
  }

  Future<void> _submit(WaCampaignTemplate t) async {
    await _run(() async {
      final res = await _svc.submit(t.id);
      _snack(res.messageAr ?? (res.ok ? 'أُرسل للمراجعة.' : 'تعذّر الإرسال.'));
      await _load();
    });
  }

  Future<void> _archive(WaCampaignTemplate t) async {
    final ok = await _confirm(
      title: 'حذف القالب؟',
      body: '«${t.titleAr}» يختفي من قوالبك. الرسائل المرسلة به تبقى في السجل.',
      yes: 'احذف',
    );
    if (!ok) return;
    await _run(() async {
      await _svc.archiveTemplate(t.id);
      await _load();
    });
  }

  Future<void> _editTemplate([WaCampaignTemplate? t]) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => Theme(
        data: OilChangeFormTheme.wrap(ctx, Theme.of(ctx)),
        child: _TemplateEditor(service: _svc, template: t),
      ),
    );
    if (saved == true) await _load();
  }

  Future<void> _showProblems(WaCampaign c) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => Theme(
        data: OilChangeFormTheme.wrap(ctx, Theme.of(ctx)),
        child: _ProblemsSheet(service: _svc, campaign: c),
      ),
    );
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String yes,
  }) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(yes),
          ),
        ],
      ),
    );
    return r == true;
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: OilChangeFormTheme.wrap(context, Theme.of(context)),
      child: Builder(
        builder: (context) => Scaffold(
          backgroundColor: Theme.of(context).colorScheme.surface,
          appBar: OilChangeFormTheme.appBar(
            context: context,
            title: 'الرسائل الجماعية',
            actions: [
              IconButton(
                tooltip: 'تحديث',
                onPressed: _busy ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: _loading && !_hasData
              ? const Center(child: CircularProgressIndicator())
              : !_hasData
                  ? _Offline(onRetry: () => unawaited(_load()))
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: _body(context),
                    ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final usedReady = {for (final t in _templates) t.readyKey};
    final ready = _ready.where((r) => !usedReady.contains(r.key)).toList();
    final open = _openCampaign;
    return ListView(
      key: const Key('campaigns-list'),
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 32),
      children: [
        if (_offline)
          const _Note(
            icon: Icons.cloud_off_rounded,
            text: 'بلا إنترنت: هذه آخر نسخة محفوظة على الجهاز.',
          ),
        if (!_allowed)
          _Note(
            key: const Key('campaigns-not-allowed'),
            icon: Icons.sim_card_alert_outlined,
            tone: AppSemanticColors.warning,
            text: _audience?.reason == 'shared_number'
                ? 'الرسائل الجماعية تحتاج رقم واتساب خاصاً بمحلك (ليس رقم نابو المشترك). اربط رقمك من «ربط واتساب المحل».'
                : 'الرسائل الجماعية غير متاحة الآن: اربط واتساب المحل أولاً.',
          ),
        _Hero(
          customers: _allowed ? _audience?.count : null,
          balance: _allowed ? _audience?.balance : null,
          blockedText: !_allowed
              ? null
              : open != null
                  ? 'عندك رسالة جماعية لم تنتهِ بعد.'
                  : null,
          onStart: !_allowed || open != null || _busy ? null : _startNew,
        ),
        if (_campaigns.isNotEmpty)
          _Section(
            title: 'رسائلك الجماعية',
            children: [
              for (final c in _campaigns.take(10))
                _CampaignCard(
                  campaign: c,
                  busy: _busy,
                  onCancel: c.open ? () => _cancel(c) : null,
                  onResume: c.paused ? () => _resume(c) : null,
                  onProblems:
                      c.failed + c.skipped > 0 ? () => _showProblems(c) : null,
                ),
            ],
          ),
        _Section(
          title: 'قوالبك',
          subtitle:
              'واتساب يوافق على كل قالب قبل استعماله (عادة دقائق). ما يُعتمد يظهر عند بدء رسالة جديدة.',
          children: [
            if (_templates.isEmpty)
              Text(
                'لا قوالب بعد. استعمل قالباً جاهزاً من الأسفل أو اكتب قالبك.',
                style: TextStyle(
                  color: OilChangeFormTheme.secondaryText(context),
                ),
              ),
            for (final t in _templates)
              _TemplateTile(
                template: t,
                busy: _busy,
                onSubmit: t.status == 'draft' || t.status == 'rejected'
                    ? () => _submit(t)
                    : null,
                onEdit: t.approved || t.pending || t.readyKey != null
                    ? null
                    : () => _editTemplate(t),
                onArchive: () => _archive(t),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('campaign-new-template'),
              onPressed: _busy || !_allowed ? null : () => _editTemplate(),
              icon: const Icon(Icons.edit_note_rounded),
              label: const Text('اكتب قالبك'),
            ),
          ],
        ),
        if (ready.isNotEmpty)
          _Section(
            title: 'قوالب جاهزة',
            subtitle: 'اضغط «استعمل» ويُرسل لواتساب للموافقة باسم محلك.',
            children: [
              for (final r in ready)
                _ReadyTile(
                  ready: r,
                  onUse: _busy || !_allowed ? null : () => _useReady(r),
                ),
            ],
          ),
      ],
    );
  }
}

// ── أجزاء الصفحة ──────────────────────────────────────────────────────────────

class _Hero extends StatelessWidget {
  const _Hero({
    required this.customers,
    required this.balance,
    required this.blockedText,
    required this.onStart,
  });

  final int? customers;
  final int? balance;
  final String? blockedText;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            gold.withValues(alpha: 0.14),
            AppColors.primary.withValues(alpha: 0.06),
          ],
        ),
        border: Border.all(color: gold.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.campaign_rounded, color: gold, size: 30),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'عرض أو تهنئة لزبائنك برسالة واحدة',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            [
              if (customers != null) 'عندك $customers زبون برقم واتساب',
              if (balance != null) 'رصيدك $balance رسالة',
              'كل زبون = رسالتين من الرصيد',
            ].join(' · '),
            style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('campaign-start'),
            onPressed: onStart,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(50),
              backgroundColor: AppColors.primary,
            ),
            icon: const Icon(Icons.send_rounded),
            label: const Text(
              'رسالة جماعية جديدة',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
          if (blockedText != null) ...[
            const SizedBox(height: 6),
            Text(
              blockedText!,
              textAlign: TextAlign.center,
              style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
            ),
          ],
        ],
      ),
    );
  }
}

class _CampaignCard extends StatelessWidget {
  const _CampaignCard({
    required this.campaign,
    required this.busy,
    this.onCancel,
    this.onResume,
    this.onProblems,
  });

  final WaCampaign campaign;
  final bool busy;
  final VoidCallback? onCancel;
  final VoidCallback? onResume;
  final VoidCallback? onProblems;

  @override
  Widget build(BuildContext context) {
    final c = campaign;
    final cs = Theme.of(context).colorScheme;
    final tone = switch (c.status) {
      'done' => AppSemanticColors.success,
      'paused' => AppSemanticColors.warning,
      'cancelled' => cs.outline,
      _ => AppSemanticColors.info,
    };
    final done = c.sent + c.failed + c.skipped;
    final progress = c.total == 0 ? 0.0 : done / c.total;
    final fmt = DateFormat('d MMMM · h:mm a', 'ar');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: cs.surfaceContainerHighest.withValues(alpha: 0.35),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  c.titleAr.isEmpty ? 'رسالة جماعية' : c.titleAr,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              _Chip(label: c.statusAr, color: tone),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            fmt.format(c.createdAt),
            style: TextStyle(
              color: OilChangeFormTheme.secondaryText(context),
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress.clamp(0, 1),
              minHeight: 8,
              color: tone,
              backgroundColor: tone.withValues(alpha: 0.15),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            [
              'أُرسلت ${c.sent} من ${c.total}',
              if (c.failed > 0) 'لم تصل ${c.failed}',
              if (c.skipped > 0) 'لم تُرسل ${c.skipped}',
              if (c.open && c.remaining > 0) 'بقي ${c.remaining}',
            ].join(' · '),
          ),
          if (c.paused && c.pauseReasonAr != null) ...[
            const SizedBox(height: 8),
            Text(
              c.pauseReasonAr!,
              style: const TextStyle(color: AppSemanticColors.warning),
            ),
          ],
          if (onCancel != null || onResume != null || onProblems != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (onResume != null)
                  FilledButton.tonal(
                    onPressed: busy ? null : onResume,
                    child: const Text('أكمل'),
                  ),
                if (onProblems != null)
                  TextButton(
                    onPressed: onProblems,
                    child: const Text('من لم تصله؟'),
                  ),
                if (onCancel != null)
                  TextButton(
                    onPressed: busy ? null : onCancel,
                    style: TextButton.styleFrom(foregroundColor: cs.error),
                    child: const Text('ألغِ الباقي'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _TemplateTile extends StatelessWidget {
  const _TemplateTile({
    required this.template,
    required this.busy,
    required this.onArchive,
    this.onSubmit,
    this.onEdit,
  });

  final WaCampaignTemplate template;
  final bool busy;
  final VoidCallback onArchive;
  final VoidCallback? onSubmit;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final t = template;
    final cs = Theme.of(context).colorScheme;
    final tone = switch (t.status) {
      'approved' => AppSemanticColors.success,
      'pending' => AppSemanticColors.info,
      'rejected' || 'paused' || 'disabled' => cs.error,
      _ => OilChangeFormTheme.goldOf(context),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  t.titleAr,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              _Chip(label: t.statusAr, color: tone),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            t.bodyAr,
            maxLines: 4,
            overflow: TextOverflow.fade,
            style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
          ),
          if ((t.rejectReason ?? '').isNotEmpty && t.status == 'rejected') ...[
            const SizedBox(height: 6),
            Text(
              'سبب الرفض: ${t.rejectReason}',
              style: TextStyle(color: cs.error, fontSize: 12),
            ),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (onEdit != null)
                TextButton(
                  onPressed: busy ? null : onEdit,
                  child: const Text('عدّل'),
                ),
              if (onSubmit != null)
                TextButton(
                  onPressed: busy ? null : onSubmit,
                  child: const Text('أرسل للمراجعة'),
                ),
              IconButton(
                tooltip: 'احذف القالب',
                onPressed: busy ? null : onArchive,
                icon: const Icon(Icons.delete_outline_rounded),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ReadyTile extends StatelessWidget {
  const _ReadyTile({required this.ready, required this.onUse});

  final WaReadyTemplate ready;
  final VoidCallback? onUse;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: OilChangeFormTheme.goldOf(context).withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  ready.titleAr,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              FilledButton.tonal(
                key: Key('campaign-ready-${ready.key}'),
                onPressed: onUse,
                child: const Text('استعمل'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            ready.bodyAr,
            style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
          ),
        ],
      ),
    );
  }
}

/// كتابة قالب خاص بالمحل مع أزرار المتغيرات وفحص قواعد واتساب فوراً.
class _TemplateEditor extends StatefulWidget {
  const _TemplateEditor({required this.service, this.template});

  final WaCampaignService service;
  final WaCampaignTemplate? template;

  @override
  State<_TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends State<_TemplateEditor> {
  late final _title = TextEditingController(text: widget.template?.titleAr);
  late final _body = TextEditingController(
    text: widget.template?.bodyAr ??
        'مرحباً {الاسم}، عندنا في {المحل} عرض خاص لك: {العرض}. ننتظر زيارتك.',
  );
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _body.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _insert(String token) {
    final text = _body.text;
    final sel = _body.selection;
    final start = sel.start >= 0 ? sel.start : text.length;
    final end = sel.end >= 0 ? sel.end : text.length;
    _body.text = text.replaceRange(start, end, token);
    _body.selection = TextSelection.collapsed(offset: start + token.length);
  }

  Future<void> _save() async {
    final title = _title.text.trim().isEmpty ? 'قالبي' : _title.text.trim();
    setState(() => _saving = true);
    try {
      final res = await widget.service.saveAndSubmit(
        id: widget.template?.id,
        title: title,
        body: _body.text.trim(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.messageAr ??
                (res.ok
                    ? 'أُرسل القالب لواتساب للموافقة.'
                    : 'تعذّر إرسال القالب.'),
          ),
        ),
      );
      if (res.templateId != null) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذّر الحفظ. تأكد من الإنترنت.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = waCampaignTemplateProblemAr(_body.text);
    final preview = waCampaignRender(
      _body.text,
      customer: 'أحمد',
      car: 'كامري',
      offer: 'خصم 10% على الزيت',
    );
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.template == null ? 'قالب جديد' : 'تعديل القالب',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _title,
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'اسم القالب (لك فقط)',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('campaign-template-body'),
              controller: _body,
              minLines: 3,
              maxLines: 7,
              maxLength: 900,
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: 'نص الرسالة',
              ),
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final t in waCampaignTokens)
                  ActionChip(
                    label: Text('+ ${t.labelAr}'),
                    onPressed: () => _insert(t.token),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (problem != null)
              Text(
                problem,
                key: const Key('campaign-template-problem'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              )
            else ...[
              Text(
                'هكذا تصل (مثال):',
                style: TextStyle(
                  color: OilChangeFormTheme.secondaryText(context),
                ),
              ),
              const SizedBox(height: 4),
              _Bubble(text: '$preview\n\n$waCampaignFooterAr'),
            ],
            const SizedBox(height: 12),
            FilledButton(
              onPressed: problem != null || _saving ? null : _save,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
                backgroundColor: AppColors.primary,
              ),
              child: _saving
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    )
                  : const Text('احفظ وأرسل لواتساب للموافقة'),
            ),
          ],
        ),
      ),
    );
  }
}

/// من لم تصله الرسالة ولماذا.
class _ProblemsSheet extends StatefulWidget {
  const _ProblemsSheet({required this.service, required this.campaign});

  final WaCampaignService service;
  final WaCampaign campaign;

  @override
  State<_ProblemsSheet> createState() => _ProblemsSheetState();
}

class _ProblemsSheetState extends State<_ProblemsSheet> {
  List<WaCampaignRecipient>? _rows;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    widget.service
        .recipients(widget.campaign.id, problemsOnly: true)
        .then((r) {
      if (mounted) setState(() => _rows = r);
    }).catchError((Object _) {
      if (mounted) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'من لم تصله الرسالة',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          Expanded(
            child: _failed
                ? const Center(child: Text('تعذّر التحميل. تأكد من الإنترنت.'))
                : rows == null
                    ? const Center(child: CircularProgressIndicator())
                    : rows.isEmpty
                        ? const Center(child: Text('لا شيء.'))
                        : ListView.separated(
                            itemCount: rows.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final r = rows[i];
                              return ListTile(
                                title: Text(
                                  (r.name ?? '').trim().isEmpty
                                      ? r.phone
                                      : '${r.name} · ${r.phone}',
                                ),
                                subtitle: Text(
                                  [r.statusAr, if (r.reasonAr != null) r.reasonAr!]
                                      .join(' — '),
                                ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}

// ── عناصر صغيرة ───────────────────────────────────────────────────────────────

class _Section extends StatelessWidget {
  const _Section({required this.title, this.subtitle, required this.children});

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: gold.withValues(alpha: 0.35)),
        color: gold.withValues(alpha: 0.04),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle!,
              style: TextStyle(color: OilChangeFormTheme.secondaryText(context)),
            ),
          ],
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.icon, required this.text, this.tone});

  final IconData icon;
  final String text;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final c = tone ?? OilChangeFormTheme.secondaryText(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: c.withValues(alpha: 0.08),
        border: Border.all(color: c.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: c),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }
}

/// فقاعة رسالة واتساب للمعاينة.
class _Bubble extends StatelessWidget {
  const _Bubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => WaMessageBubble(text: text);
}

class _Offline extends StatelessWidget {
  const _Offline({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 48),
            const SizedBox(height: 12),
            const Text(
              'تحتاج إنترنت لفتح الرسائل الجماعية أول مرة.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('أعد المحاولة')),
          ],
        ),
      ),
    );
  }
}
