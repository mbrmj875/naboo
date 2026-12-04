import '../navigation/content_navigation.dart';
import '../services/business_setup_settings.dart';
import '../services/license/restricted_mode_policy.dart';
import '../services/permission_service.dart';

/// قرار وصول الموظف إلى مسار — مكان واحد للصلاحيات والميزات والوضع المقيّد،
/// فلا يعتمد الأمان على تذكّر كل شاشة أو قائمة تطبيق هذه الشروط.
class EmployeeAccessPolicy {
  const EmployeeAccessPolicy({
    required this.can,
    required this.features,
    required this.restricted,
    this.hiddenRouteIds = const {},
  });

  final bool Function(String key) can;
  final BusinessSetupSettingsData features;
  final bool restricted;

  /// مسارات يخفيها التخصص من التنقل (`HomeDashboardSpec.hideNavRouteIds`).
  final Set<String> hiddenRouteIds;

  static String? permissionKeyForRoute(String routeId) {
    if (routeId.startsWith(AppContentRoutes.reportsPrefix)) {
      return PermissionKeys.reportsAccess;
    }
    switch (routeId) {
      case AppContentRoutes.invoices:
        return PermissionKeys.salesPos;
      case AppContentRoutes.customers:
        return PermissionKeys.customersView;
      case AppContentRoutes.loyaltySettings:
      case AppContentRoutes.loyaltyLedger:
        return PermissionKeys.loyaltyAccess;
      case AppContentRoutes.installments:
        return PermissionKeys.installmentsPlans;
      case AppContentRoutes.debts:
        return PermissionKeys.debtsPanel;
      case AppContentRoutes.inventory:
        return PermissionKeys.inventoryView;
      case AppContentRoutes.cash:
        return PermissionKeys.cashView;
      case AppContentRoutes.expenses:
        return PermissionKeys.expensesView;
      case AppContentRoutes.printing:
        return PermissionKeys.printingAccess;
      case AppContentRoutes.users:
      case AppContentRoutes.employeeIdentity:
        return PermissionKeys.usersView;
      case AppContentRoutes.staffShiftsWeek:
        return PermissionKeys.shiftsAccess;
      // ── بنود شاشة الإعدادات: ما يغيّر إعدادات المحل كله لا يراه الموظف
      // إلا بصلاحيته. المالك والمدير يملكان كل المفاتيح.
      case AppContentRoutes.debtSettings:
        return PermissionKeys.debtsSettings;
      case AppContentRoutes.installmentSettings:
        return PermissionKeys.installmentsSettings;
      case AppContentRoutes.inventorySettings:
        return PermissionKeys.inventoryPoliciesManage;
      case AppContentRoutes.settingsPrintingInline:
        return PermissionKeys.printingAccess;
      case AppContentRoutes.settingsRestore:
        return PermissionKeys.inventoryProductsManage;
      // ── ك2-ب: شاشات داخلية صار لها معرّف يفتحه المساعد؛ كل واحدة بصلاحية
      // الشاشة التي كانت تُفتح منها، فلا يصل الموظف بالمساعد إلى ما لا يصله بيده.
      case AppContentRoutes.addInvoice:
      case AppContentRoutes.onlineOrders:
        return PermissionKeys.salesPos;
      case AppContentRoutes.parkedSales:
        return PermissionKeys.salesParked;
      case AppContentRoutes.invoiceReturn:
        return PermissionKeys.salesReturns;
      case AppContentRoutes.inventoryPriceLists:
      case AppContentRoutes.inventoryStockVoucher:
      case AppContentRoutes.supplierDetail:
        return PermissionKeys.inventoryView;
      case AppContentRoutes.inventoryCategories:
      case AppContentRoutes.inventoryBrands:
      case AppContentRoutes.inventoryBarcodeSettings:
      case AppContentRoutes.inventoryUnitTemplates:
      case AppContentRoutes.inventoryProductSettings:
      case AppContentRoutes.inventoryPurchaseOrderNew:
      case AppContentRoutes.productEdit:
        return PermissionKeys.inventoryProductsManage;
      case AppContentRoutes.inventoryPolicyCenter:
        return PermissionKeys.inventoryPoliciesManage;
      case AppContentRoutes.workShiftsCalendar:
        return PermissionKeys.shiftsAccess;
      case AppContentRoutes.debtLinking:
        return PermissionKeys.debtsPanel;
      // فحص قيود الصندوق يظهر للمالك وحده في الإعدادات.
      case AppContentRoutes.cashLedgerAudit:
        return PermissionKeys.ownerKpiFinancial;
      case AppContentRoutes.pushSettings:
      case AppContentRoutes.pushRecipients:
      case AppContentRoutes.salePosSettings:
      case AppContentRoutes.settingsBusinessFeatures:
      case AppContentRoutes.settingsSubscriptionAccount:
      case AppContentRoutes.settingsDashboardLayout:
      case AppContentRoutes.settingsOilHub:
      // الرسائل الجماعية تصرف من رصيد المحل.
      case AppContentRoutes.oilWhatsappCampaigns:
        return PermissionKeys.settingsApp;
      default:
        return null;
    }
  }

  bool blockedByRestrictedMode(String routeId) =>
      restricted && !RestrictedModePolicy.isRouteAllowed(routeId);

  bool canOpen(String routeId) =>
      isVisible(routeId) && !blockedByRestrictedMode(routeId);

  /// يظهر في التنقل — الوضع المقيّد يعطّله ولا يخفيه.
  bool isVisible(String routeId) {
    if (hiddenRouteIds.contains(routeId)) return false;
    if (isContentRouteBlocked(routeId, features)) return false;
    final key = permissionKeyForRoute(routeId);
    return key == null || can(key);
  }
}
