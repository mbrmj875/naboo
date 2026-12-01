// خطة الاستيراد، المرحلة 6: «هل كنت تستخدم تطبيقاً آخر؟» أعلى الرئيسية.
//
// تظهر لصاحب المحل الجديد فقط: لا فاتورة بيع بعد، ولا استيراد سابق، ولم
// يجب بـ«لا». تختفي نهائياً بعد أول بيع أو أول استيراد أو «لا».

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../home/employee_access_policy.dart';
import '../../home/home_dashboard_resolver.dart';
import '../../models/invoice.dart';
import '../../navigation/content_navigation.dart';
import '../../providers/auth_provider.dart';
import '../../providers/business_features_provider.dart';
import '../../providers/permissions_provider.dart';
import '../../services/app_settings_repository.dart';
import '../../services/business_setup_settings.dart';
import '../../services/database_helper.dart';
import '../../services/license_service.dart';
import '../../services/tenant_context_service.dart';
import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../staging_store.dart';
import 'import_hub_screen.dart';

class ImportFirstRunCard extends StatefulWidget {
  const ImportFirstRunCard({super.key});

  static const dismissKey = 'import_first_run_dismissed';

  /// قرار الظهور، منفصل للاختبار.
  static bool shouldShow({
    required bool isOwner,
    required bool canImport,
    required bool dismissed,
    required int salesCount,
    required int importBatches,
  }) =>
      isOwner && canImport && !dismissed && salesCount == 0 && importBatches == 0;

  @override
  State<ImportFirstRunCard> createState() => _ImportFirstRunCardState();
}

class _ImportFirstRunCardState extends State<ImportFirstRunCard> {
  bool _show = false;

  int get _tenantId =>
      TenantContextService.instance.activeTenantId.clamp(1, 999999999);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  bool _canImport() {
    final features = context.read<BusinessFeaturesProvider>().data;
    return EmployeeAccessPolicy(
      can: context.read<PermissionsProvider>().can,
      features: features,
      restricted:
          LicenseService.instance.state.status == LicenseStatus.restricted,
      hiddenRouteIds: HomeDashboardResolver.resolve(features).hideNavRouteIds,
    ).isVisible(AppContentRoutes.settingsRestore);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final isOwner = context.read<AuthProvider>().isOwner;
    final canImport = _canImport();
    if (!isOwner || !canImport) return;
    try {
      final dismissed = await AppSettingsRepository.instance.getForTenant(
        ImportFirstRunCard.dismissKey,
        tenantId: _tenantId,
      );
      if (dismissed == '1') return;
      final db = await DatabaseHelper().database;
      final sales = await db.rawQuery(
        'SELECT 1 FROM invoices WHERE tenantId = ? AND deleted_at IS NULL '
        'AND IFNULL(type, 0) != ? LIMIT 1',
        [_tenantId, InvoiceType.openingDebt.index],
      );
      await ImportStagingStore.ensureSchema(db);
      final batches = await ImportStagingStore.recentBatches(
        db,
        tenantId: _tenantId,
        limit: 1,
      );
      if (!mounted) return;
      setState(
        () => _show = ImportFirstRunCard.shouldShow(
          isOwner: isOwner,
          canImport: canImport,
          dismissed: false,
          salesCount: sales.length,
          importBatches: batches.length,
        ),
      );
    } catch (_) {
      // البطاقة اختيارية: أي خطأ يخفيها.
    }
  }

  Future<void> _dismiss() async {
    setState(() => _show = false);
    try {
      await AppSettingsRepository.instance.setForTenant(
        ImportFirstRunCard.dismissKey,
        '1',
        tenantId: _tenantId,
      );
    } catch (_) {}
  }

  Future<void> _open() async {
    final features = context.read<BusinessFeaturesProvider>().data;
    final oil = features.enableOilChange ||
        features.effectiveVertical == BusinessVertical.oilChange;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ImportHubScreen(showVehicles: oil),
      ),
    );
    // بعد العودة: إن استورد شيئاً تختفي.
    if (mounted) unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    final ink = OilChangeFormTheme.emphasisText(context);
    final dark = OilChangeFormTheme.isDark(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          0,
        ),
        child: Material(
          color: dark ? const Color(0xFF1B2430) : Colors.white,
          borderRadius: OilChangeFormTheme.radiusOf(context),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: OilChangeFormTheme.radiusOf(context),
              border: Border.all(color: gold.withValues(alpha: 0.55)),
            ),
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.move_down_rounded, color: gold, size: 28),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'هل كنت تستخدم تطبيقاً آخر؟',
                        style: TextStyle(
                          color: ink,
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'انقل موادك وزبائنك وديونهم من ملف Excel أو من برنامجك القديم. '
                  'ترى كل شيء قبل الحفظ.',
                  style: TextStyle(color: sec, height: 1.45),
                ),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  alignment: WrapAlignment.start,
                  children: [
                    FilledButton.icon(
                      onPressed: _open,
                      icon: const Icon(Icons.upload_file_rounded),
                      label: const Text('نعم، انقل بياناتي'),
                    ),
                    TextButton(
                      onPressed: _dismiss,
                      child: const Text('لا، أبدأ من الصفر'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
