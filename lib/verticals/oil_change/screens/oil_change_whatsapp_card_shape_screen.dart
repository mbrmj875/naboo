import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../navigation/content_navigation.dart';
import '../../../printing/printing_center_screen.dart';
import '../../../printing/receipt_model.dart';
import '../../../services/effective_store_branding.dart';
import '../../../services/service_orders_repository.dart';
import '../../../utils/app_logger.dart';
import '../models/tenant_whatsapp_gateway_record.dart';
import '../services/oil_card_whatsapp_settings.dart';
import '../services/oil_change_whatsapp_card_image.dart';
import '../utils/oil_card_lines.dart';
import '../utils/oil_change_auto_whatsapp_message.dart';
import '../widgets/oil_change_form_theme.dart';
import '../services/wa_custom_text_service.dart';
import '../widgets/wa_custom_text_section.dart';
import '../widgets/wa_kind_messages_section.dart';

/// «شكل بطاقة واتساب» — المرحلة 4 من docs/specs/oil_card_whatsapp_shape_plan_ar.md.
///
/// صاحب المحل يختار ما يصل الزبون بعد كل غيار: صورة الإيصال أو نص، ويخفي
/// أسطراً لا يريدها، ويرى المعاينة من بطاقاته الحقيقية الأخيرة.
class OilChangeWhatsappCardShapeScreen extends StatefulWidget {
  const OilChangeWhatsappCardShapeScreen({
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
        builder: (_) => OilChangeWhatsappCardShapeScreen(
          provider: provider,
          isOfficialTransport: isOfficialTransport,
        ),
      ),
    );
  }

  @override
  State<OilChangeWhatsappCardShapeScreen> createState() =>
      _OilChangeWhatsappCardShapeScreenState();
}

class _OilChangeWhatsappCardShapeScreenState
    extends State<OilChangeWhatsappCardShapeScreen> {
  final _svc = OilCardWhatsappSettingsService.instance;

  bool _loading = true;
  Object? _error;
  bool _saving = false;
  OilCardWhatsappSettings _settings = OilCardWhatsappSettings.defaults;
  OilCardTemplateStatus? _templates;

  List<Map<String, dynamic>> _cards = const [];
  int _cardIndex = 0;
  Map<String, Map<String, dynamic>> _itemsByCard = {};
  final _imageCache = <int, Uint8List?>{};
  String _storeTitle = '';
  String _storeFooter = '';

  String get _uid => Supabase.instance.client.auth.currentUser?.id ?? '';

  /// QR يرسل رسالة حرة فقط؛ الصورة على الربط الرسمي.
  bool get _imageAvailable => widget.isOfficialTransport;

  OilCardWhatsappMode get _effectiveMode =>
      _imageAvailable ? _settings.mode : OilCardWhatsappMode.text;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final brandingFuture = EffectiveStoreBranding.resolveFromContext(context);
    try {
      // الشكل من آخر إعداد محفوظ على الجهاز، والبطاقات من الجهاز نفسه:
      // الصفحة تظهر فوراً بإنترنت أو بدونه، ثم يُقرأ الإعداد من الخادم.
      final cached = await _svc.loadCachedLocal(_uid);
      final branding = await brandingFuture;
      final cards = await _recentCards();
      if (!mounted) return;
      setState(() {
        _settings = cached ?? _settings;
        _storeTitle = branding.storeTitleLine;
        _storeFooter = branding.footerExtra;
        _cards = cards;
        _cardIndex = 0;
        if (cached != null) _loading = false;
      });
      unawaited(_loadItemsFor(0));
      if (widget.isOfficialTransport) {
        final t = await _svc.loadTemplateStatusCached(widget.provider);
        if (t != null && mounted) setState(() => _templates ??= t);
        unawaited(_loadTemplates());
      }
      try {
        final settings = await _svc.load(_uid, fresh: true);
        if (!mounted) return;
        setState(() {
          if (!_saving) _settings = settings;
          _loading = false;
        });
      } catch (e) {
        if (!mounted) return;
        setState(() {
          if (cached == null) _error = e;
          _loading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _loadTemplates() async {
    try {
      final t = await _svc.loadTemplateStatus(_uid, widget.provider);
      if (mounted) setState(() => _templates = t);
    } catch (e) {
      AppLogger.warn('oil_card_shape', 'templates: $e');
    }
  }

  /// آخر بطاقات غيار حقيقية لها فاتورة (المعاينة من بيانات المحل نفسه).
  Future<List<Map<String, dynamic>>> _recentCards() async {
    final rows = await ServiceOrdersRepository.instance.getOilChangeLogPage(
      limit: 30,
    );
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      if (((r['invoiceId'] as num?)?.toInt() ?? 0) <= 0) continue;
      out.add(r);
      if (out.length >= 12) break;
    }
    return out;
  }

  String _cardKey(Map<String, dynamic> c) =>
      (c['global_id'] ?? c['globalId'] ?? c['id'] ?? '').toString();

  Future<void> _loadItemsFor(int index) async {
    if (index >= _cards.length) return;
    final card = _cards[index];
    final key = _cardKey(card);
    if (_itemsByCard.containsKey(key)) return;
    try {
      final gid = (card['global_id'] ?? card['globalId'] ?? '').toString();
      final items = gid.isEmpty
          ? const <Map<String, dynamic>>[]
          : await ServiceOrdersRepository.instance.getItemsForOrderGlobalId(
              gid,
            );
      if (!mounted) return;
      setState(() {
        _itemsByCard = {
          ..._itemsByCard,
          key: {'items': items},
        };
      });
    } catch (_) {}
  }

  String _productsSummary(Map<String, dynamic> card) {
    final items =
        (_itemsByCard[_cardKey(card)]?['items'] as List?)
            ?.cast<Map<String, dynamic>>() ??
        const [];
    return items
        .map((i) {
          final name = (i['productName'] ?? '').toString().trim();
          final q = (i['quantity'] as num?)?.toInt() ?? 1;
          if (name.isEmpty) return '';
          return q > 1 ? '$name ×$q' : name;
        })
        .where((e) => e.isNotEmpty)
        .join('، ');
  }

  Future<Uint8List?> _imageFor(int invoiceId) async {
    if (_imageCache.containsKey(invoiceId)) return _imageCache[invoiceId];
    Uint8List? png;
    try {
      png = await OilChangeWhatsappCardImageService.renderInvoicePng(
        invoiceId,
      );
    } catch (e) {
      AppLogger.warn('oil_card_shape', 'render: $e');
    }
    _imageCache[invoiceId] = png;
    return png;
  }

  Future<void> _apply(OilCardWhatsappSettings next) async {
    if (next == _settings || _saving) return;
    final before = _settings;
    setState(() {
      _settings = next;
      _saving = true;
    });
    try {
      await _svc.save(_uid, next);
      OilChangeWhatsappCardImageService.instance.forgetMode();
    } catch (e) {
      AppLogger.warn('oil_card_shape', 'save: $e');
      if (!mounted) return;
      setState(() => _settings = before);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذّر الحفظ. تأكد من الإنترنت وحاول مرة أخرى.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _nextCard() {
    if (_cards.length < 2) return;
    final next = (_cardIndex + 1) % _cards.length;
    setState(() => _cardIndex = next);
    unawaited(_loadItemsFor(next));
  }

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Scaffold(
        appBar: OilChangeFormTheme.appBar(
          context: context,
          title: 'شكل بطاقة واتساب',
          actions: [
            if (_saving)
              const Padding(
                padding: EdgeInsetsDirectional.only(end: 16),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? _ErrorView(onRetry: _load)
            : LayoutBuilder(
                builder: (context, c) {
                  final wide = c.maxWidth >= 900;
                  final controls = _controls(context);
                  final preview = _preview(context);
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: wide ? 1080 : 640,
                        ),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: controls),
                                  const SizedBox(width: 20),
                                  Expanded(child: preview),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  controls,
                                  const SizedBox(height: 18),
                                  preview,
                                ],
                              ),
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Widget _controls(BuildContext context) {
    final mode = _effectiveMode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const WaKindMessagesSection(kind: WaMessageKind.card),
        _SectionTitle(
          'ماذا يصل الزبون بعد الغيار؟',
          subtitle: _imageAvailable
              ? 'يُطبّق على كل البطاقات القادمة من كل أجهزة المحل.'
              : 'ربط QR يرسل البطاقة نصاً. الصورة متاحة مع الربط الرسمي.',
        ),
        const SizedBox(height: 12),
        if (_imageAvailable) ...[
          Row(
            children: [
              Expanded(
                child: _ModeCard(
                  key: const ValueKey('card-shape-image'),
                  selected: mode == OilCardWhatsappMode.image,
                  icon: Icons.receipt_long_rounded,
                  title: 'صورة البطاقة',
                  body: 'إيصال المحل بتصميمه وشعاره، صورة واضحة فوق الرسالة.',
                  onTap: () => _apply(
                    _settings.copyWith(mode: OilCardWhatsappMode.image),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ModeCard(
                  key: const ValueKey('card-shape-text'),
                  selected: mode == OilCardWhatsappMode.text,
                  icon: Icons.notes_rounded,
                  title: 'نص',
                  body: 'أسطر بخط عريض، والزبون يستطيع نسخ الأرقام.',
                  onTap: () => _apply(
                    _settings.copyWith(mode: OilCardWhatsappMode.text),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _TemplateStatusLine(status: _templates, mode: mode),
          const SizedBox(height: 18),
        ],
        if (mode == OilCardWhatsappMode.image)
          _ImageDesignLink(
            onTap: () => Navigator.of(context).push<void>(
              FastContentPageRoute<void>(
                builder: (_) => const PrintingCenterScreen(
                  kinds: [ReceiptKind.oilChange],
                ),
              ),
            ).then((_) {
              _imageCache.clear();
              if (mounted) setState(() {});
            }),
          )
        else ...[
          const _SectionTitle(
            'الأسطر في الرسالة',
            subtitle:
                'اسحب من ⠿ لترتيبها، واضغط القلم لتغيير اسم الحقل. '
                'ما لم يحدث في الزيارة لا يُكتب أصلاً، وأطفئ ما لا تريد إرساله أبداً.',
          ),
          const SizedBox(height: 8),
          Container(
            decoration: OilChangeFormTheme.fieldContainerDecoration(context),
            child: ReorderableListView(
              key: const ValueKey('card-shape-lines'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorder: _saving ? (_, _) {} : _reorderField,
              children: [
                for (final (i, key)
                    in resolveOilCardFieldOrder(_settings.fieldOrder).indexed)
                  _FieldRow(
                    key: ValueKey('card-shape-line-$key'),
                    index: i,
                    name: oilCardFieldNamesAr[key] ?? key,
                    label: _settings.fieldLabels[key],
                    canHide: oilCardHideableFields.containsKey(key),
                    shown: !_settings.hiddenFields.contains(key),
                    enabled: !_saving,
                    onShown: (show) {
                      final hidden = {..._settings.hiddenFields};
                      show ? hidden.remove(key) : hidden.add(key);
                      _apply(_settings.copyWith(hiddenFields: hidden));
                    },
                    onEditLabel: () => unawaited(_editLabel(key)),
                  ),
              ],
            ),
          ),
          if (_settings.fieldOrder.isNotEmpty ||
              _settings.fieldLabels.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('card-shape-reset-order'),
                onPressed: _saving
                    ? null
                    : () => _apply(
                        _settings.copyWith(
                          fieldOrder: const [],
                          fieldLabels: const {},
                        ),
                      ),
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('رجوع للترتيب والأسماء الأصلية'),
              ),
            ),
          if (!widget.isOfficialTransport) ...[
            const SizedBox(height: 8),
            Container(
              decoration: OilChangeFormTheme.fieldContainerDecoration(context),
              child: SwitchListTile.adaptive(
                key: const ValueKey('card-shape-rating'),
                title: const Text(
                  'طلب تقييم المحل في آخر الرسالة',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                value: _settings.ratingAsk,
                onChanged: _saving
                    ? null
                    : (v) => _apply(_settings.copyWith(ratingAsk: v)),
              ),
            ),
          ],
        ],
        // في الوضعين: القالب الذي يختاره المالك يغلب الصورة والنص الجاهز (§10).
        const SizedBox(height: 18),
        WaCustomTextSection(
          kind: WaCustomTextKind.oilCard,
          previewValues: _customPreviewValues(),
          readyHintAr: mode == OilCardWhatsappMode.image
              ? 'صورة البطاقة كما تضبطها في هذه الصفحة'
              : 'بالشكل والترتيب الذي تضبطه في هذه الصفحة',
        ),
      ],
    );
  }

  /// قيم آخر بطاقة حقيقية لمعاينة «نصك الخاص».
  Map<String, String> _customPreviewValues() {
    if (_cards.isEmpty) return const {};
    final card = _cards[_cardIndex];
    return oilCardCustomTextValues(
      order: card,
      storeTitle: _storeTitle,
      productsSummary: _productsSummary(card),
      settings: _settings,
    );
  }

  void _reorderField(int from, int to) {
    final order = resolveOilCardFieldOrder(_settings.fieldOrder);
    if (to > from) to -= 1;
    final key = order.removeAt(from);
    order.insert(to, key);
    HapticFeedback.selectionClick();
    unawaited(_apply(_settings.copyWith(fieldOrder: order)));
  }

  Future<void> _editLabel(String key) async {
    final ctrl = TextEditingController(text: _settings.fieldLabels[key] ?? '');
    final res = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('اسم «${oilCardFieldNamesAr[key] ?? key}» في الرسالة'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: oilCardLabelMaxLength,
          decoration: const InputDecoration(
            hintText: 'مثل: زيت المحرك 🛢️',
            helperText: 'اتركه فارغاً للاسم الأصلي',
          ),
          onSubmitted: (v) => Navigator.pop(d, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, ctrl.text),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res == null || !mounted) return;
    final labels = {..._settings.fieldLabels};
    final clean = cleanOilCardLabel(res);
    clean.isEmpty ? labels.remove(key) : labels[key] = clean;
    await _apply(_settings.copyWith(fieldLabels: labels));
  }

  Widget _preview(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hasCards = _cards.isNotEmpty;
    final card = hasCards ? _cards[_cardIndex] : null;
    final customer = (card?['customerNameSnapshot'] ?? '').toString().trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _SectionTitle(
                'معاينة',
                subtitle: hasCards
                    ? 'من بطاقتك الحقيقية${customer.isEmpty ? '' : ' · $customer'}'
                          '${_cards.length > 1 ? ' (${_cardIndex + 1} من ${_cards.length})' : ''}'
                    : 'لا توجد بطاقة غيار محفوظة بعد.',
              ),
            ),
            if (_cards.length > 1)
              TextButton.icon(
                key: const ValueKey('card-shape-next'),
                onPressed: _nextCard,
                icon: const Icon(Icons.swap_horiz_rounded),
                label: const Text('بطاقة أخرى'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (card == null)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: OilChangeFormTheme.fieldContainerDecoration(context),
            child: Text(
              'احفظ أول بطاقة غيار وسترى هنا ما يصل الزبون بالضبط.',
              style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
            ),
          )
        else
          _ChatBubble(child: _bubbleContent(context, card)),
      ],
    );
  }

  Widget _bubbleContent(BuildContext context, Map<String, dynamic> card) {
    final customer = (card['customerNameSnapshot'] ?? '').toString().trim();
    final name = customer.isEmpty ? 'عميلنا الكريم' : customer;
    final shop = _storeTitle.trim().isEmpty ? 'المحل' : _storeTitle.trim();
    if (_effectiveMode == OilCardWhatsappMode.image) {
      final invoiceId = (card['invoiceId'] as num).toInt();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FutureBuilder<Uint8List?>(
            key: ValueKey('img-$invoiceId'),
            future: _imageFor(invoiceId),
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const SizedBox(
                  height: 220,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final png = snap.data;
              if (png == null) {
                return const SizedBox(
                  height: 120,
                  child: Center(
                    child: Text('تعذّر رسم الإيصال لهذه البطاقة'),
                  ),
                );
              }
              return ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 520),
                  child: Image.memory(png, fit: BoxFit.contain),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          _WaText(
            'مرحباً $name،\nشكراً لزيارتكم *$shop* 🙏\n\n'
            'تفاصيل زيارتكم في الصورة المرفقة.\n\n'
            'نراكم عند موعد الصيانة القادمة ✨\n\n'
            '$oilChangeWhatsAppRatingAskText',
          ),
        ],
      );
    }
    if (widget.isOfficialTransport) {
      // نص قالب الأسطر الرسمي كما يصل (oil_card_l{N}_ar في البوابة).
      final lines = buildOilCardLines(
        order: card,
        productsSummary: _productsSummary(card),
        hiddenFields: _settings.hiddenFields,
        fieldOrder: _settings.fieldOrder,
        fieldLabels: _settings.fieldLabels,
      ).map((l) => l.text).join('\n');
      return _WaText(
        'مرحباً $name،\nشكراً لزيارتكم *$shop* 🙏\n\n'
        'تفاصيل الزيارة:\n$lines\n\n'
        'نراكم عند موعد الصيانة القادمة ✨\n\n'
        '$oilChangeWhatsAppRatingAskText',
      );
    }
    return _WaText(
      buildOilChangeAutoWhatsAppMessage(
        order: card,
        storeTitle: _storeTitle,
        storeFooter: _storeFooter,
        productsSummary: _productsSummary(card),
        hiddenFields: _settings.hiddenFields,
        fieldOrder: _settings.fieldOrder,
        fieldLabels: _settings.fieldLabels,
        includeRatingAsk: _settings.ratingAsk,
      ),
    );
  }
}

/// سطر حقل في قائمة الترتيب: مقبض سحب، الاسم (واسم المحل إن غيّره)، قلم، ومفتاح إظهار.
class _FieldRow extends StatelessWidget {
  const _FieldRow({
    super.key,
    required this.index,
    required this.name,
    required this.label,
    required this.canHide,
    required this.shown,
    required this.enabled,
    required this.onShown,
    required this.onEditLabel,
  });

  final int index;
  final String name;
  final String? label;
  final bool canHide;
  final bool shown;
  final bool enabled;
  final ValueChanged<bool> onShown;
  final VoidCallback onEditLabel;

  @override
  Widget build(BuildContext context) {
    final custom = (label ?? '').isNotEmpty;
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        contentPadding: const EdgeInsetsDirectional.only(start: 4, end: 4),
        leading: ReorderableDragStartListener(
          index: index,
          enabled: enabled,
          child: Semantics(
            label: 'اسحب لترتيب $name',
            child: const SizedBox(
              width: 44,
              height: 44,
              child: Icon(Icons.drag_indicator_rounded),
            ),
          ),
        ),
        title: Text(
          custom ? label! : name,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: shown ? null : OilChangeFormTheme.secondaryText(context),
          ),
        ),
        subtitle: custom ? Text('بدل «$name»') : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'غيّر اسم الحقل',
              onPressed: enabled ? onEditLabel : null,
              icon: const Icon(Icons.edit_outlined),
            ),
            if (canHide)
              Switch.adaptive(
                value: shown,
                onChanged: enabled ? onShown : null,
              )
            else
              const SizedBox(width: 56),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title, {this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 16,
            color: OilChangeFormTheme.emphasisText(context),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: OilChangeFormTheme.secondaryText(context),
            ),
          ),
        ],
      ],
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({
    super.key,
    required this.selected,
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String body;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final radius = OilChangeFormTheme.radiusOf(context);
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      child: Material(
        color: selected
            ? gold.withValues(alpha: 0.14)
            : (OilChangeFormTheme.isDark(context)
                  ? Colors.white.withValues(alpha: 0.04)
                  : Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? gold : gold.withValues(alpha: 0.4),
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, color: gold, size: 26),
                    const Spacer(),
                    Icon(
                      selected
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected ? gold : cs.outline,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: OilChangeFormTheme.emphasisText(context),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    color: OilChangeFormTheme.secondaryText(context),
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

class _TemplateStatusLine extends StatelessWidget {
  const _TemplateStatusLine({required this.status, required this.mode});

  final OilCardTemplateStatus? status;
  final OilCardWhatsappMode mode;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final ready = s?.readyFor(mode) ?? false;
    final pending = s?.pendingFor(mode) ?? false;
    final (IconData icon, Color color, String text) = s == null
        ? (
            Icons.hourglass_empty_rounded,
            OilChangeFormTheme.secondaryText(context),
            'جاري فحص موافقة واتساب…',
          )
        : ready
        ? (
            Icons.verified_rounded,
            const Color(0xFF16A34A),
            'جاهز — وافق واتساب على هذا الشكل',
          )
        : (
            Icons.schedule_rounded,
            const Color(0xFFD97706),
            pending
                ? 'بانتظار موافقة واتساب — نرسل بالشكل السابق مؤقتاً'
                : 'لم يُرفع لواتساب بعد — يُرفع تلقائياً عند فتح شاشة الربط، ونرسل بالشكل السابق مؤقتاً',
          );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ),
      ],
    );
  }
}

class _ImageDesignLink extends StatelessWidget {
  const _ImageDesignLink({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: ListTile(
        key: const ValueKey('card-shape-design'),
        onTap: onTap,
        leading: Icon(Icons.palette_outlined, color: gold),
        title: const Text(
          'غيّر تصميم الصورة',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: const Text(
          'الصورة هي إيصال الغيار نفسه: الشعار والألوان والحقول من مركز الطباعة.',
        ),
        trailing: Icon(Icons.chevron_left_rounded, color: gold),
      ),
    );
  }
}

/// فقاعة رسالة واتساب للمعاينة.
class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = OilChangeFormTheme.isDark(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF0B141A) : const Color(0xFFEFEAE2),
        borderRadius: OilChangeFormTheme.radiusOf(context),
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF202C33) : Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// نص واتساب: `*عريض*` يُرسم عريضاً كما يراه الزبون.
class _WaText extends StatelessWidget {
  const _WaText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final dark = OilChangeFormTheme.isDark(context);
    final base = TextStyle(
      fontSize: 14,
      height: 1.5,
      color: dark ? const Color(0xFFE9EDEF) : const Color(0xFF111B21),
    );
    final spans = <TextSpan>[];
    final re = RegExp(r'\*([^*\n]+)\*');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      spans.add(
        TextSpan(
          text: m.group(1),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      );
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return SelectableText.rich(TextSpan(style: base, children: spans));
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'تعذّر تحميل الإعدادات. تأكد من الإنترنت.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('إعادة المحاولة')),
          ],
        ),
      ),
    );
  }
}
