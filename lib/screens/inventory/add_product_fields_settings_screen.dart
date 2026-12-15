import 'package:flutter/material.dart';

import '../../services/add_product_fields.dart';
import '../../services/app_settings_repository.dart';
import '../../theme/design_tokens.dart';
import '../../utils/screen_layout.dart';

/// إعدادات المخزون ← «حقول إضافة منتج»: إظهار وإخفاء كل حقل اختياري.
class AddProductFieldsSettingsScreen extends StatefulWidget {
  const AddProductFieldsSettingsScreen({super.key});

  @override
  State<AddProductFieldsSettingsScreen> createState() =>
      _AddProductFieldsSettingsScreenState();
}

class _AddProductFieldsSettingsScreenState
    extends State<AddProductFieldsSettingsScreen> {
  final _repo = AppSettingsRepository.instance;
  AddProductFieldVisibility? _v;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final v = await AddProductFieldVisibility.load(_repo);
    if (mounted) setState(() => _v = v);
  }

  Future<void> _toggle(String id, bool on) async {
    if (_busy.contains(id)) return;
    setState(() => _busy.add(id));
    try {
      final v = await AddProductFieldVisibility.setShown(_repo, id, on);
      if (mounted) setState(() => _v = v);
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  static const _groupTitles = {
    AddProductFieldGroup.identity: 'بيانات المنتج',
    AddProductFieldGroup.pricing: 'التسعير',
    AddProductFieldGroup.inventory: 'إدارة المخزون',
  };

  static const _icons = <String, IconData>{
    'name': Icons.label_outline,
    'stock_type': Icons.category_outlined,
    'buy_price': Icons.shopping_cart_outlined,
    'sell_price': Icons.sell_outlined,
    'qty': Icons.inventory_2_outlined,
    'track_inventory': Icons.track_changes_outlined,
    AddProductFields.description: Icons.notes_outlined,
    AddProductFields.image: Icons.image_outlined,
    AddProductFields.category: Icons.folder_outlined,
    AddProductFields.brand: Icons.branding_watermark_outlined,
    AddProductFields.warehouse: Icons.warehouse_outlined,
    AddProductFields.extraUnits: Icons.straighten_outlined,
    AddProductFields.supplier: Icons.local_shipping_outlined,
    AddProductFields.barcode: Icons.qr_code_2_outlined,
    AddProductFields.advancedPricing: Icons.percent_outlined,
    AddProductFields.lowStock: Icons.notifications_active_outlined,
    AddProductFields.datesWeight: Icons.event_outlined,
    AddProductFields.internalNotes: Icons.sticky_note_2_outlined,
    AddProductFields.tags: Icons.sell_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? AppColors.primaryDark : const Color(0xFFF1F5F9);
    final fg = isDark ? Colors.white : AppColors.primaryDark;
    final v = _v;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: bg,
        appBar: AppBar(
          backgroundColor: bg,
          foregroundColor: fg,
          iconTheme: IconThemeData(color: fg),
          elevation: 0,
          title: Text(
            'حقول إضافة منتج',
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: 18,
            ),
          ),
        ),
        body: v == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: EdgeInsetsDirectional.only(
                  start: ScreenLayout.of(context).pageHorizontalGap,
                  end: ScreenLayout.of(context).pageHorizontalGap,
                  top: 12,
                  bottom: 32,
                ),
                children: [
                  _intro(context, v),
                  for (final g in AddProductFieldGroup.values) ...[
                    const SizedBox(height: 14),
                    _groupCard(context, g, v),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _intro(BuildContext context, AddProductFieldVisibility v) {
    final cs = Theme.of(context).colorScheme;
    final hidden = v.hiddenCount;
    return _card(
      context,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.accentGold.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.visibility_outlined,
              color: AppColors.accentGold,
              size: 20,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hidden == 0
                      ? 'كل الحقول ظاهرة'
                      : 'مخفي الآن: $hidden من ${AddProductFields.optional.length}',
                  key: const Key('apf_hidden_count'),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'أطفئ ما لا تستعمله فتقصر شاشة «إضافة منتج». الإخفاء لا يحذف شيئاً: '
                  'الحقل الذي فيه قيمة يظهر كما هو، والأساسية لا تُخفى. '
                  'رمز المنتج (SKU) يُولَّد تلقائياً عند الحفظ. '
                  'يسري على كل أجهزة المحل.',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupCard(
    BuildContext context,
    AddProductFieldGroup g,
    AddProductFieldVisibility v,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final title = isDark ? Colors.white : AppColors.primaryDark;
    final req = AddProductFields.required.where((s) => s.group == g);
    final opt = AddProductFields.optional.where((s) => s.group == g);
    final rows = <Widget>[
      for (final s in req) _lockedRow(context, s),
      for (final s in opt) _switchRow(context, s, v),
    ];
    return _card(
      context,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _groupTitles[g]!,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: title,
            ),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              Divider(
                height: 1,
                color: AppColors.accentGold.withValues(alpha: 0.18),
              ),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _lockedRow(BuildContext context, AddProductFieldSpec s) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      label: '${s.label}، حقل أساسي لا يُخفى',
      excludeSemantics: true,
      child: Padding(
        key: Key('apf_locked_${s.id}'),
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(_icons[s.id], size: 20, color: cs.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                s.label,
                style: TextStyle(fontSize: 14, color: cs.onSurface),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'أساسي',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchRow(
    BuildContext context,
    AddProductFieldSpec s,
    AddProductFieldVisibility v,
  ) {
    final cs = Theme.of(context).colorScheme;
    final on = v.isOn(s.id);
    final forced = !on && v.requiredIds.contains(s.id);
    return SwitchListTile(
      key: Key('apf_switch_${s.id}'),
      contentPadding: EdgeInsets.zero,
      secondary: Icon(
        _icons[s.id],
        size: 20,
        color: on ? AppColors.accentGold : cs.onSurfaceVariant,
      ),
      title: Text(
        s.label,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: cs.onSurface,
        ),
      ),
      subtitle: Text(
        forced ? 'ظاهر لأنه إلزامي في «إعدادات المنتجات»' : s.hint,
        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
      ),
      value: on,
      activeThumbColor: Colors.white,
      activeTrackColor: AppColors.accentGold,
      inactiveThumbColor: cs.outline,
      inactiveTrackColor: cs.surfaceContainerHighest,
      onChanged: _busy.contains(s.id) ? null : (x) => _toggle(s.id, x),
    );
  }

  Widget _card(BuildContext context, {required Widget child}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      decoration: BoxDecoration(
        color: isDark ? AppColors.primary : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? AppColors.accentGold.withValues(alpha: 0.45)
              : AppColors.accentGold.withValues(alpha: 0.8),
          width: 1.5,
        ),
      ),
      child: child,
    );
  }
}
