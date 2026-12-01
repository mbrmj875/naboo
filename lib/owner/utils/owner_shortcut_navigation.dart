import 'package:flutter/material.dart';

import '../../navigation/content_navigation.dart';
import '../../screens/cash/cash_screen.dart';
import '../../screens/customers/customers_screen.dart';
import '../../screens/inventory/inventory_hub_screen.dart';
import '../../screens/reports/reports_screen.dart';
import '../../verticals/oil_change/screens/oil_change_form_screen.dart';
import '../../screens/invoices/add_invoice_screen.dart';
import '../../verticals/oil_change/screens/oil_change_hub_screen.dart';
import '../../verticals/oil_change/screens/oil_change_ratings_screen.dart';
import '../../screens/settings/return_policy_settings_screen.dart';
import '../../screens/settings/settings_screen.dart';
import '../../screens/users/users_screen.dart';
import '../../verticals/car_wash/screens/wash_offers_settings_screen.dart';
import '../specs/owner_kpi_catalog_entry.dart';

/// تنقل اختصارات catalog v3 من لوحة المالk.
abstract final class OwnerShortcutNavigation {
  OwnerShortcutNavigation._();

  static void open(
    BuildContext context,
    OwnerShortcutCatalogEntry entry, {
    VoidCallback? onPurchasePdf,
  }) {
    openRoute(context, entry.routeId, onPurchasePdf: onPurchasePdf);
  }

  /// يفتح الشاشة المرتبطة بـ [routeId] (أزرار «إدارة المحل» واختصارات الكتالوج).
  static void openRoute(
    BuildContext context,
    String routeId, {
    VoidCallback? onPurchasePdf,
  }) {
    switch (routeId) {
      case 'reports':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: RouteSettings(name: AppContentRoutes.reports(0)),
            builder: (_) => const ReportsScreen(),
          ),
        );
      case 'owner_purchase_pdf':
        onPurchasePdf?.call();
      case 'oil_services_log':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.oilServicesLog),
            builder: (_) => const OilChangeHubScreen(),
          ),
        );
      case 'customers':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.customers),
            builder: (_) => const CustomersScreen(),
          ),
        );
      case 'inventory':
        // مركز المخزون كما في شاشة الموظفين: منه المنتجات وقوائم المشتريات
        // والنقل والجرد. كان يفتح المنتجات وحدها فلا يصل المالك للقوائم.
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.inventory),
            builder: (_) => const InventoryHubScreen(),
          ),
        );
      case 'cash':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.cash),
            builder: (_) => const CashScreen(),
          ),
        );
      case 'oil_change_create':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.oilChangeCreate),
            builder: (_) => const OilChangeFormScreen(),
          ),
        );
      case 'users':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.users),
            builder: (_) => const UsersScreen(),
          ),
        );
      case 'oil_change_ratings':
        OilChangeRatingsScreen.open(context);
      case 'return_policy':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(
              name: AppContentRoutes.settingsReturnPolicy,
            ),
            builder: (_) => const ReturnPolicySettingsScreen(),
          ),
        );
      case 'wash_offers':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(
              name: AppContentRoutes.settingsWashOffers,
            ),
            builder: (_) => const WashOffersSettingsScreen(),
          ),
        );
      case 'store_settings':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.settings),
            builder: (_) => const SettingsScreen(),
          ),
        );
      case 'add_invoice':
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: AppContentRoutes.addInvoice),
            builder: (_) => const AddInvoiceScreen(),
          ),
        );
    }
  }
}
