import 'dart:async';

import 'package:flutter/material.dart';

import '../../../navigation/content_navigation.dart';
import '../../../theme/design_tokens.dart';
import '../services/wa_campaign_service.dart';
import '../widgets/oil_change_form_theme.dart';

enum _Audience { all, absent, cars, manual }

/// رسالة جماعية جديدة: القالب ← العرض ← الزبائن ← العدد والكلفة ← تأكيد.
/// يرجع true إن بدأت الحملة.
class OilChangeWhatsappCampaignCreateScreen extends StatefulWidget {
  const OilChangeWhatsappCampaignCreateScreen({
    super.key,
    required this.templates,
    this.service,
  });

  /// القوالب المعتمدة فقط.
  final List<WaCampaignTemplate> templates;
  final WaCampaignService? service;

  static Future<bool?> open(
    BuildContext context, {
    required List<WaCampaignTemplate> templates,
  }) {
    return Navigator.of(context).push<bool>(
      FastContentPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) =>
            OilChangeWhatsappCampaignCreateScreen(templates: templates),
      ),
    );
  }

  @override
  State<OilChangeWhatsappCampaignCreateScreen> createState() =>
      _CreateState();
}

class _CreateState extends State<OilChangeWhatsappCampaignCreateScreen> {
  WaCampaignService get _svc => widget.service ?? WaCampaignService.instance;

  late WaCampaignTemplate _tpl = widget.templates.first;
  final _offer = TextEditingController();
  _Audience _mode = _Audience.all;
  int _absentDays = 60;
  final Set<String> _cars = {};
  final Set<String> _phones = {};
  List<({String car, int count})>? _carList;
  List<WaAudienceRow>? _people;
  String _search = '';

  WaAudiencePreview? _preview;
  bool _counting = false;
  bool _countFailed = false;
  bool _sending = false;
  Timer? _debounce;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _offer.addListener(() => setState(() {}));
    unawaited(_count());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _offer.dispose();
    super.dispose();
  }

  WaAudienceFilter get _filter => switch (_mode) {
        _Audience.all => const WaAudienceFilter(),
        _Audience.absent => WaAudienceFilter(absentDays: _absentDays),
        _Audience.cars => WaAudienceFilter(cars: _cars.toList()),
        _Audience.manual => WaAudienceFilter(phones: _phones.toList()),
      };

  bool get _filterReady => switch (_mode) {
        _Audience.cars => _cars.isNotEmpty,
        _Audience.manual => _phones.isNotEmpty,
        _ => true,
      };

  void _changed() {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _count());
  }

  Future<void> _count() async {
    if (!_filterReady) {
      setState(() => _preview = null);
      return;
    }
    final mine = ++_seq;
    setState(() {
      _counting = true;
      _countFailed = false;
    });
    try {
      final p = await _svc.preview(_filter, limit: 3);
      if (!mounted || mine != _seq) return;
      setState(() {
        _preview = p;
        _counting = false;
      });
    } catch (_) {
      if (!mounted || mine != _seq) return;
      setState(() {
        _counting = false;
        _countFailed = true;
      });
    }
  }

  Future<void> _loadCars() async {
    if (_carList != null) return;
    try {
      final list = await _svc.carList();
      if (mounted) setState(() => _carList = list);
    } catch (_) {
      if (mounted) setState(() => _carList = const []);
    }
  }

  Future<void> _loadPeople() async {
    if (_people != null) return;
    try {
      final p = await _svc.preview(const WaAudienceFilter(), limit: 500);
      if (mounted) setState(() => _people = p.rows);
    } catch (_) {
      if (mounted) setState(() => _people = const []);
    }
  }

  void _setMode(_Audience m) {
    _mode = m;
    if (m == _Audience.cars) unawaited(_loadCars());
    if (m == _Audience.manual) unawaited(_loadPeople());
    _changed();
  }

  String? get _blocker {
    if (_tpl.needsOffer && _offer.text.trim().isEmpty) {
      return 'اكتب العرض (يظهر مكان {العرض} في الرسالة).';
    }
    if (!_filterReady) {
      return _mode == _Audience.cars ? 'اختر سيارة واحدة على الأقل.' : 'اختر زبوناً واحداً على الأقل.';
    }
    final p = _preview;
    if (p == null) return null;
    if (!p.allowed) return 'الرسائل الجماعية تحتاج رقم واتساب خاصاً بمحلك.';
    if (p.count == 0) return 'لا يوجد زبائن بهذا الاختيار.';
    if (!p.enoughBalance) {
      return 'الرصيد لا يكفي: تحتاج ${p.unitsNeeded} رسالة ورصيدك ${p.balance}. اشحن المحفظة أو قلّل الزبائن.';
    }
    return null;
  }

  Future<void> _send() async {
    final p = _preview;
    if (p == null || _blocker != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إرسال لـ ${p.count} زبون؟'),
        content: Text(
          'يُخصم ${p.unitsNeeded} رسالة من رصيدك (رصيدك ${p.balance}).\n'
          'تُرسل بين 10 صباحاً و9 مساءً على دفعات، ويمكنك إلغاء الباقي في أي وقت.\n'
          'من لم تصله الرسالة يرجع رصيده.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            key: const Key('campaign-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('أرسل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _sending = true);
    try {
      final res = await _svc.create(
        templateId: _tpl.id,
        filter: _filter,
        offer: _tpl.needsOffer ? _offer.text : null,
        title: _tpl.titleAr,
      );
      if (!mounted) return;
      if (res['ok'] == true) {
        Navigator.pop(context, true);
        return;
      }
      _snack(waCampaignCreateErrorAr(res['error'] as String?, res));
    } catch (_) {
      _snack('تعذّر الإرسال الآن. تأكد من الإنترنت وأعد المحاولة.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: OilChangeFormTheme.wrap(context, Theme.of(context)),
      child: Builder(
        builder: (context) => Scaffold(
          backgroundColor: Theme.of(context).colorScheme.surface,
          appBar: OilChangeFormTheme.appBar(
            context: context,
            title: 'رسالة جماعية جديدة',
            actions: const [],
          ),
          body: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
            children: [
              _step(context, '1', 'القالب', [
                for (final t in widget.templates)
                  RadioListTile<String>(
                    value: t.id,
                    groupValue: _tpl.id,
                    contentPadding: EdgeInsets.zero,
                    title: Text(t.titleAr),
                    subtitle: Text(
                      t.bodyAr,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onChanged: (_) => setState(() => _tpl = t),
                  ),
                if (_tpl.needsOffer) ...[
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('campaign-offer'),
                    controller: _offer,
                    maxLength: 300,
                    decoration: OilChangeFormTheme.field(
                      context: context,
                      labelText: 'العرض',
                      hintText: 'مثل: خصم 10% على الزيت حتى نهاية الشهر',
                    ),
                  ),
                ],
              ]),
              _step(context, '2', 'لمن؟', [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final (m, label) in [
                      (_Audience.all, 'كل الزبائن'),
                      (_Audience.absent, 'من غاب عن المحل'),
                      (_Audience.cars, 'حسب السيارة'),
                      (_Audience.manual, 'أختار بنفسي'),
                    ])
                      ChoiceChip(
                        key: Key('campaign-aud-${m.name}'),
                        label: Text(label),
                        selected: _mode == m,
                        onSelected: (_) => _setMode(m),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                ..._audienceDetail(context),
              ]),
              _step(context, '3', 'هكذا تصل', [
                WaMessageBubble(
                  text:
                      '${waCampaignRender(_tpl.bodyAr, customer: _preview?.rows.firstOrNull?.name, car: _preview?.rows.firstOrNull?.car, offer: _offer.text)}\n\n$waCampaignFooterAr',
                ),
              ]),
            ],
          ),
          bottomNavigationBar: _bottom(context),
        ),
      ),
    );
  }

  List<Widget> _audienceDetail(BuildContext context) {
    switch (_mode) {
      case _Audience.all:
        return const [];
      case _Audience.absent:
        return [
          Wrap(
            spacing: 8,
            children: [
              for (final d in const [30, 60, 90, 180])
                ChoiceChip(
                  label: Text('أكثر من $d يوماً'),
                  selected: _absentDays == d,
                  onSelected: (_) {
                    _absentDays = d;
                    _changed();
                  },
                ),
            ],
          ),
        ];
      case _Audience.cars:
        final list = _carList;
        if (list == null) {
          return const [Center(child: CircularProgressIndicator())];
        }
        if (list.isEmpty) return const [Text('لا سيارات مسجلة بعد.')];
        return [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final c in list)
                FilterChip(
                  label: Text('${c.car} (${c.count})'),
                  selected: _cars.contains(c.car),
                  onSelected: (on) {
                    on ? _cars.add(c.car) : _cars.remove(c.car);
                    _changed();
                  },
                ),
            ],
          ),
        ];
      case _Audience.manual:
        final people = _people;
        if (people == null) {
          return const [Center(child: CircularProgressIndicator())];
        }
        final q = _search.trim();
        final shown = q.isEmpty
            ? people
            : people
                .where(
                  (p) =>
                      (p.name ?? '').contains(q) ||
                      p.phone.contains(q) ||
                      (p.car ?? '').contains(q),
                )
                .toList();
        return [
          TextField(
            decoration: OilChangeFormTheme.field(
              context: context,
              labelText: 'ابحث بالاسم أو الرقم أو السيارة',
              prefixIcon: const Icon(Icons.search_rounded),
              isDense: true,
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
          const SizedBox(height: 6),
          Text('اخترت ${_phones.length}'),
          SizedBox(
            height: 320,
            child: ListView.builder(
              itemCount: shown.length,
              itemBuilder: (_, i) {
                final p = shown[i];
                return CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _phones.contains(p.phone),
                  title: Text((p.name ?? '').isEmpty ? p.phone : p.name!),
                  subtitle: Text(
                    [p.phone, if ((p.car ?? '').isNotEmpty) p.car!].join(' · '),
                  ),
                  onChanged: (on) {
                    on == true ? _phones.add(p.phone) : _phones.remove(p.phone);
                    _changed();
                  },
                );
              },
            ),
          ),
        ];
    }
  }

  Widget _bottom(BuildContext context) {
    final p = _preview;
    final blocker = _blocker;
    final summary = _counting
        ? 'يحسب العدد…'
        : _countFailed
            ? 'تعذّر الحساب. تأكد من الإنترنت.'
            : p == null
                ? ''
                : '${p.count} زبون · يحتاج ${p.unitsNeeded} رسالة · رصيدك ${p.balance}';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              summary,
              key: const Key('campaign-summary'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            if (blocker != null && !_counting) ...[
              const SizedBox(height: 4),
              Text(
                blocker,
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('campaign-send'),
              onPressed: _sending ||
                      _counting ||
                      p == null ||
                      blocker != null
                  ? null
                  : _send,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                backgroundColor: AppColors.primary,
              ),
              child: _sending
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    )
                  : Text(
                      p == null ? 'أرسل' : 'أرسل لـ ${p.count} زبون',
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _step(
    BuildContext context,
    String n,
    String title,
    List<Widget> children,
  ) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: gold.withValues(alpha: 0.35)),
        color: gold.withValues(alpha: 0.04),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: gold.withValues(alpha: 0.2),
                child: Text(
                  n,
                  style: TextStyle(color: gold, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 8),
              Text(title, style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

/// فقاعة رسالة واتساب للمعاينة.
class WaMessageBubble extends StatelessWidget {
  const WaMessageBubble({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final dark = OilChangeFormTheme.isDark(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF1F3B33) : const Color(0xFFDCF8C6),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          text,
          style: TextStyle(color: dark ? Colors.white : Colors.black87),
        ),
      ),
    );
  }
}
