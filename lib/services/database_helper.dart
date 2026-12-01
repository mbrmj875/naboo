import 'oil_pack_names.dart';
import '../import/staging_store.dart';
import '../verticals/oil_change/utils/oil_change_lookup_normalize.dart';
import '../verticals/oil_change/services/vehicle_registry.dart';
import 'shared_db_transaction.dart';
import 'dart:async' show unawaited;
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'package:uuid/uuid.dart';
import 'catalog_identity.dart';
import 'change_capture.dart';
import 'sync_safety.dart';
import 'sync_tombstones.dart';
import 'stock_ledger.dart';
import 'stock/stock_engine.dart';
import 'stock/stock_metrics.dart';
import 'stock/purchase_list_repository.dart';
import 'stock/stock_actions_repository.dart';
import 'stock/negative_stock_alerts.dart';
import 'price_list_repository.dart';
import 'stock/negative_stock_policy.dart';
import 'units/product_units.dart';
import 'local_device.dart';
import 'cloud_sync_service.dart';
import 'db_file_parking.dart';
import 'marketplace/marketplace_catalog_sync_service.dart';
import 'customer_delete_guard.dart';
import 'supplier_statement.dart';
import 'cash_ledger_audit.dart';
import 'password_hashing.dart';
import 'sync_queue_service.dart';
import 'tenant_context.dart';
import '../models/invoice.dart';
import '../models/installment.dart';
import '../models/installment_settings_data.dart';
import '../models/debt_settings_data.dart';
import '../models/credit_debt_invoice.dart';
import '../models/customer_debt_models.dart';
import '../models/supplier_ap_models.dart';
import '../models/loyalty_settings_data.dart';
import '../models/recent_activity_entry.dart';
import '../utils/app_logger.dart';
import '../utils/db_migration_safety.dart';
import '../utils/loyalty_math.dart';
import '../utils/customer_validation.dart';
import '../utils/iqd_money.dart';
import '../utils/money_sql.dart';
import '../utils/staff_activity_filter.dart';
import '../owner/owner_command_center_refresh_bridge.dart';
import '../owner/models/owner_section_ttl.dart';
import '../owner/services/business_audit_log_service.dart';
import '../verticals/pharmacy/services/pharmacy_db_schema.dart';
import '../verticals/restaurant/services/restaurant_db_schema.dart';
import 'returns/returns_offers_db_schema.dart';
import '../utils/qa_build.dart';

part 'db_settings.dart';
part 'db_stock.dart';
part 'db_suppliers.dart';
part 'db_debts.dart';
part 'db_loyalty.dart';
part 'db_invoices.dart';
part 'db_cash.dart';
part 'db_shifts.dart';
part 'db_installments.dart';
part 'db_customers.dart';
part 'db_users.dart';
part 'db_parked_sales.dart';
part 'db_notifications.dart';
part 'db_reports.dart';
part 'db_expenses.dart';
part 'db_product_variants.dart';
part 'db_oil_product_grades.dart';
part 'db_products_sync.dart';
part 'db_financial_sync.dart';

class DatabaseHelper {
  static final DatabaseHelper _instance = DatabaseHelper._internal();
  factory DatabaseHelper() => _instance;
  DatabaseHelper._internal();

  /// يُشغَّل مرة بعد اكتمال فتح القاعدة (من [InvoiceProvider] أو غيره) لتفادي استدعاء مزامنة داخل [onOpen].
  static bool _didPostOpenInstallmentSync = false;

  /// رمز رقمي مكوّن من 6 أرقام لبطاقة الوردية (ليس كلمة مرور الدخول).
  static String newRandomShiftAccessPin() {
    final r = Random();
    final b = StringBuffer();
    for (var i = 0; i < 6; i++) {
      b.write(r.nextInt(10));
    }
    return b.toString();
  }

  static Database? _database;
  static Future<Database>? _opening;

  Future<Database> get database async {
    final shared = SharedDbTransaction.current();
    if (shared != null) return shared;
    if (_database != null) return _database!;
    final opening = _opening;
    if (opening != null) return opening;
    final f = _initDatabase();
    _opening = f;
    try {
      _database = await f;
      return _database!;
    } finally {
      _opening = null;
    }
  }

  /// ينفّذ [action] في معاملة واحدة: كل ما يكتبه أي مستودع داخلها ينجح معاً
  /// أو يُلغى معاً. انظر [SharedDbTransaction].
  Future<T> runInOneTransaction<T>(Future<T> Function() action) async {
    return SharedDbTransaction.run(await database, action);
  }

  /// ترحيلات حرجة وقت الإقلاع، تُنفَّذ صراحةً حتى لو لم يُستدعَ onOpen مبكراً.
  Future<void> runStartupCriticalMigrations() async {
    final db = await database;
    if (kDebugMode) {
      AppLogger.info('DatabaseHelper', 'DB PATH: ${db.path}');
    }
    await ensureExpensesSchema(db);
    await _ensureMoneyFilsColumns(db);
    await _ensureInvoiceActorShiftColumns(db);
    await _ensureCashLedgerActorShiftColumns(db);
    await ensureCashLedgerGlobalIdSchema(db);
    await ensureWorkShiftsGlobalIdSchema(db);
    await ensureCustomersGlobalIdSchema(db);
    await ensureSuppliersGlobalIdSchema(db);
    await ensureCategoriesBrandsGlobalIdSchema(db);
    await ensureProductsGlobalIdSchema(db);
    await StockLedger.ensureSchema(db);
    await StockActionsRepository.ensureSchema(db);
    await PurchaseListRepository.ensureSchema(db);
    await PriceListRepository.ensureUnitSchema(db);
    await ensureInvoicesGlobalIdSchema(db);
    await ensureFinancialGlobalIdSchema(db);
    await ensureUserDirectoryGlobalIdSchema(db);
    await ensureBusinessAuditEventsTable(db);
    await ImportStagingStore.ensureSchema(db);
    await ensureServiceOrdersReadRepair();
    await ensureOwnerDashboardQueryIndexes(db);
    await renameLegacyOilPackNames(db);
    await _flushMigrationIssues(db);
  }

  /// جدول تدقيق محلي لمركز قيادة المالك — retention 90 يوم.
  Future<void> ensureBusinessAuditEventsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS business_audit_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tenant_id INTEGER NOT NULL,
        user_id INTEGER,
        username TEXT,
        event_type TEXT NOT NULL,
        entity_type TEXT,
        entity_id TEXT,
        warehouse_id INTEGER,
        old_value_json TEXT,
        new_value_json TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_bae_tenant_created
      ON business_audit_events(tenant_id, created_at DESC, id DESC)
    ''');
  }

  /// فهارس مركّبة لاستعلامات لوحة المالk v3 (tenant + تاريخ/حالة).
  Future<void> ensureOwnerDashboardQueryIndexes(Database db) async {
    if (await _tableExists(db, 'invoices') &&
        await _tableHasColumn(db, 'invoices', 'tenantId')) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_invoices_tenant_date_active
        ON invoices(tenantId, date, deleted_at, isReturned)
      ''');
      if (await _tableHasColumn(db, 'invoices', 'createdByUserName')) {
        await db.execute('''
          CREATE INDEX IF NOT EXISTS idx_invoices_tenant_staff_date
          ON invoices(tenantId, createdByUserName, date)
        ''');
      }
    }
    if (!await _tableExists(db, 'service_orders') ||
        !await _tableHasColumn(db, 'service_orders', 'tenantId')) {
      return;
    }
    if (await _tableHasColumn(db, 'service_orders', 'createdAt')) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_service_orders_tenant_created
        ON service_orders(tenantId, deletedAt, createdAt)
      ''');
    }
    await _ensureServiceOrdersOrderKind(db);
    if (await _tableHasColumn(db, 'service_orders', 'orderKind')) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_service_orders_tenant_status_kind
        ON service_orders(tenantId, status, orderKind)
      ''');
    }
    if (await _tableExists(db, 'invoice_items')) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_invoice_items_invoice_deleted
        ON invoice_items(invoiceId, deleted_at)
      ''');
      if (await _tableHasColumn(db, 'invoice_items', 'productId')) {
        await db.execute('''
          CREATE INDEX IF NOT EXISTS idx_invoice_items_product_invoice
          ON invoice_items(productId, invoiceId)
        ''');
      }
      if (await _tableHasColumn(db, 'invoice_items', 'productVariantId')) {
        await db.execute('''
          CREATE INDEX IF NOT EXISTS idx_invoice_items_variant_invoice
          ON invoice_items(productVariantId, invoiceId)
        ''');
      }
    }
    if (await _tableExists(db, 'product_variants')) {
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_product_variants_tenant_deleted_qty
        ON product_variants(tenantId, deleted_at, quantity)
      ''');
    }
  }

  /// تبديل الحساب السحابي دون حذف شيء (البند 5.1): يُحفظ ملف المالك السابق
  /// جانباً باسمه، ويُستعاد ملف الحساب الجديد إن كان محفوظاً على هذا الجهاز.
  /// يعيد true إن استُعيد ملف. على الويب يبقى السلوك القديم (حذف).
  ///
  /// إن تعذر نقل الملف يُرمى خطأ ولا يُحذف شيء، فضياع بيع أسوأ من تعثر دخول.
  Future<bool> closeAndSwapAccountDatabaseFile({
    required String parkAs,
    required String restoreFor,
  }) async {
    final parking = DbFileParking.instance;
    if (!parking.supported) {
      await closeAndDeleteDatabaseFile();
      return false;
    }
    await _closeDatabase();
    final path = join(await getDatabasesPath(), 'business_app.db');
    final parked = await parking.park(path, parkAs);
    final restored = await parking.restore(path, restoreFor);
    AppLogger.info(
      'DatabaseHelper',
      'account file swap: parked=${parked != null} restored=$restored',
    );
    return restored;
  }

  Future<void> _closeDatabase() async {
    final pending = _opening;
    _opening = null;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }

  /// إغلاق ملف SQLite وحذفه — عند تبديل حساب سحابي (يُعاد إنشاء الملف عند أول وصول لاحق).
  Future<void> closeAndDeleteDatabaseFile() async {
    final pending = _opening;
    _opening = null;
    if (pending != null) {
      try {
        await pending;
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('closeAndDeleteDatabaseFile#1', e, st);
      }
    }
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
    final path = join(await getDatabasesPath(), 'business_app.db');
    try {
      await deleteDatabase(path);
    } catch (e) {
      if (kDebugMode) {
        AppLogger.warn('DatabaseHelper', 'deleteDatabase failed: $e');
      }
    }
  }

  /// حذف بيانات العمل من كل الجداول ما عدا [users] — تبديل مستخدمين محليين دون خلط فواتير/مخزون.
  Future<void> wipeBusinessDataKeepUsers() async {
    final db = await database;
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      await db.transaction((txn) async {
        final rows = await txn.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
        );
        // الإفراغ ليس حذفاً يُرسل لبقية الأجهزة: الالتقاط متوقف أثناءه.
        await ChangeCapture.setPaused(txn, true);
        const keep = {'users', 'android_metadata', ChangeCapture.ctlTable};
        for (final r in rows) {
          final name = (r['name'] ?? '').toString();
          if (name.isEmpty || keep.contains(name)) continue;
          await txn.delete(name);
        }
        await ChangeCapture.setPaused(txn, false);
      });
    } catch (e, st) {
      if (kDebugMode) {
        AppLogger.error(
          'DatabaseHelper',
          'wipeBusinessDataKeepUsers failed',
          e,
          st,
        );
      }
      rethrow;
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }
    // مسح الصفوف يفرّغ `tenants` بينما onOpen لا يُعاد — أعد بذرة المستأجر الافتراضي
    // حتى لا تفشل TenantContextService وكل القراءات المعزولة.
    await _ensureTenantsMinimumSeed(db);
  }

  /// يضمن وجود صف في [tenants] (مثلاً بعد مسح البيانات أو قاعدة تالفة جزئياً).
  Future<void> ensureDefaultTenantSeedIfNeeded() async {
    final db = await database;
    await _ensureTenantsMinimumSeed(db);
  }

  /// أعمدة وجداول تذاكر الصيانة قبل أي قراءة — يُكمّل ما قد يفوته مسار onOpen.
  Future<void>? _serviceOrdersReadRepairInFlight;
  bool _serviceOrdersReadRepairDone = false;

  Future<void> ensureServiceOrdersReadRepair() async {
    if (_serviceOrdersReadRepairDone) return;
    final pending = _serviceOrdersReadRepairInFlight;
    if (pending != null) {
      await pending;
      return;
    }
    final job = () async {
      final db = await database;
      await _ensureServiceOrdersSchema(db);
      await _ensureServiceOrdersCamelDeletedAt(db);
      await _ensureServiceOrdersOilChangeColumns(db);
      await _ensureServiceOrdersOrderKind(db);
      await _ensureServiceOrderItemsSchema(db);
      await _ensureServiceOrderItemsCamelDeletedAt(db);
      await _migrateServiceOrdersAllowSuspendedStatus(db);
      _serviceOrdersReadRepairDone = true;
    }();
    _serviceOrdersReadRepairInFlight = job;
    try {
      await job;
    } finally {
      if (identical(_serviceOrdersReadRepairInFlight, job)) {
        _serviceOrdersReadRepairInFlight = null;
      }
    }
  }

  /// جدول خدمات غيار الزيت الإضافية (اسم + سعر).
  Future<void> ensureOilChangeServicesSchema() async {
    final db = await database;
    await _ensureOilChangeServicesTable(db);
  }

  /// جدول أنواع غسيل السيارات (اسم + سعر) — كتالوج مستقل عن خدمات الزيت.
  Future<void> ensureCarWashServicesSchema() async {
    final db = await database;
    await _ensureCarWashServicesTable(db);
    await CatalogIdentity.ensure(db);
  }

  Future<void> ensureOilChangeOilCatalogSchema() async {
    final db = await database;
    await _ensureOilChangeOilCatalogTable(db);
    await CatalogIdentity.ensure(db);
  }

  Future<void> ensureOilChangeHydraulicCatalogSchema() async {
    final db = await database;
    await _ensureOilChangeHydraulicCatalogTable(db);
    await CatalogIdentity.ensure(db);
  }

  Future<void> ensureOilChangeFilterCatalogSchema() async {
    final db = await database;
    await _ensureOilChangeFilterKindsTable(db);
    await _ensureOilChangeFilterCatalogTable(db);
    await _ensureServiceOrdersOilChangeFilterColumns(db);
    await CatalogIdentity.ensure(db);
  }

  Future<void> _ensureOilChangeFilterKindsTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS oil_change_filter_kinds (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          code TEXT NOT NULL,
          labelAr TEXT NOT NULL,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          isBuiltin INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_oil_change_filter_kinds_tenant '
        'ON oil_change_filter_kinds(tenantId, deletedAt, sortOrder)',
      );
      try {
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS uq_oil_change_filter_kinds_code
          ON oil_change_filter_kinds(tenantId, code)
          WHERE deletedAt IS NULL
        ''');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureOilChangeFilterKindsTable#1', e, st);
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeFilterKindsTable#2', e, st);
    }
  }

  /// Migration 49: Pharmacy vertical catalog
  /// جداول: drug_reference · manufacturers · dosage_forms ·
  ///         product_profile · batches · stock_policy
  Future<void> ensurePharmacyCatalogSchema() async {
    final db = await database;
    await ensurePharmacyCatalogTables(db);
  }

  /// Migration 50: Restaurant vertical (§3 spec)
  Future<void> ensureRestaurantSchema() async {
    final db = await database;
    await ensureRestaurantTables(db);
    await ensureReturnsAndOffersSchema(db);
  }

  Future<void> _ensureOilChangeServicesTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS oil_change_services (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          name TEXT NOT NULL,
          priceFils INTEGER NOT NULL DEFAULT 0,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_oil_change_services_tenant '
        'ON oil_change_services(tenantId, deletedAt, sortOrder)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeServicesTable#1', e, st);
    }
  }

  Future<void> _ensureCarWashServicesTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS car_wash_services (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          name TEXT NOT NULL,
          priceFils INTEGER NOT NULL DEFAULT 0,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_car_wash_services_tenant '
        'ON car_wash_services(tenantId, deletedAt, sortOrder)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureCarWashServicesTable#1', e, st);
    }
  }

  Future<void> _ensureOilChangeOilCatalogTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS oil_change_oil_catalog (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          brandName TEXT NOT NULL,
          viscosity TEXT NOT NULL,
          sellPerLiterFils INTEGER NOT NULL DEFAULT 0,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_oil_change_oil_catalog_tenant '
        'ON oil_change_oil_catalog(tenantId, deletedAt, brandName)',
      );
      try {
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS uq_oil_change_oil_catalog_brand_vis
          ON oil_change_oil_catalog(
            tenantId,
            LOWER(TRIM(brandName)),
            UPPER(REPLACE(TRIM(viscosity), ' ', ''))
          )
          WHERE deletedAt IS NULL
        ''');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureOilChangeOilCatalogTable#1', e, st);
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeOilCatalogTable#2', e, st);
    }
  }

  Future<void> _ensureOilChangeHydraulicCatalogTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS oil_change_hydraulic_catalog (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          brandName TEXT NOT NULL,
          grade TEXT NOT NULL,
          sellPerLiterFils INTEGER NOT NULL DEFAULT 0,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_oil_change_hydraulic_catalog_tenant '
        'ON oil_change_hydraulic_catalog(tenantId, deletedAt, brandName)',
      );
      try {
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS uq_oil_change_hydraulic_catalog_brand_grade
          ON oil_change_hydraulic_catalog(
            tenantId,
            LOWER(TRIM(brandName)),
            UPPER(REPLACE(TRIM(grade), ' ', ''))
          )
          WHERE deletedAt IS NULL
        ''');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureOilChangeHydraulicCatalogTable#1', e, st);
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeHydraulicCatalogTable#2', e, st);
    }
  }

  Future<void> _ensureOilChangeFilterCatalogTable(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS oil_change_filter_catalog (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          tenantId INTEGER NOT NULL,
          filterKind TEXT NOT NULL,
          name TEXT NOT NULL,
          priceFils INTEGER NOT NULL DEFAULT 0,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_oil_change_filter_catalog_tenant '
        'ON oil_change_filter_catalog(tenantId, deletedAt, filterKind)',
      );
      try {
        // قديم: كان يمنع أكثر من صنف بلا اسم لنفس الفئة.
        await db.execute(
          'DROP INDEX IF EXISTS uq_oil_change_filter_catalog_kind_name',
        );
        await db.execute('''
          CREATE UNIQUE INDEX IF NOT EXISTS uq_oil_change_filter_catalog_kind_name
          ON oil_change_filter_catalog(
            tenantId,
            filterKind,
            LOWER(TRIM(name))
          )
          WHERE deletedAt IS NULL AND LENGTH(TRIM(name)) > 0
        ''');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureOilChangeFilterCatalogTable#1', e, st);
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeFilterCatalogTable#2', e, st);
    }
  }

  /// الإصدار 52 — استثناء العميل من إعدادات الدين العامة (من صفحته):
  /// فترة تسديد وسقف خاصان (null = العام)، و«نقداً فقط» (لا دين جديد).
  Future<void> _ensureCustomerDebtExceptionColumns(Database db) async {
    try {
      for (final (name, type) in const [
        ('debtPeriodDays', 'INTEGER'),
        ('debtCapFils', 'INTEGER'),
        ('cashOnly', 'INTEGER NOT NULL DEFAULT 0'),
      ]) {
        if (!await _tableHasColumn(db, 'customers', name)) {
          await db.execute('ALTER TABLE customers ADD COLUMN $name $type');
        }
      }
    } catch (e, st) {
      AppLogger.error('DatabaseHelper', 'customer debt exception columns', e, st);
    }
  }

  /// الإصدار 53: وحدة عداد السيارة في بطاقة الغيار: 'km' أو 'mi'
  /// (null في البطاقات القديمة = كيلومتر). تُنسخ من آخر زيارة للسيارة.
  Future<void> _ensureServiceOrdersOdometerUnit(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'service_orders', 'odometerUnit')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN odometerUnit TEXT',
        );
      }
    } catch (e, st) {
      AppLogger.error('DatabaseHelper', 'service_orders odometerUnit', e, st);
    }
  }

  /// الإصدار 54: الغسيل داخل بطاقة الغيار (`cardWashJson`، `cardWashNetFils`)،
  /// وربط طلب الغسيل ببطاقته (`parentOrderGlobalId`).
  Future<void> _ensureServiceOrdersCardWash(Database db) async {
    try {
      for (final (col, type) in const [
        ('cardWashJson', 'TEXT'),
        ('cardWashNetFils', 'INTEGER'),
        ('parentOrderGlobalId', 'TEXT'),
        // عروض الغسيل: كانت تُضاف فقط عند فتح شاشة العروض أو تقرير الغسيل.
        ('washOfferCode', 'TEXT'),
        ('washOfferNote', 'TEXT'),
      ]) {
        if (!await _tableHasColumn(db, 'service_orders', col)) {
          await db.execute('ALTER TABLE service_orders ADD COLUMN $col $type');
        }
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_parent_gid '
        'ON service_orders(parentOrderGlobalId)',
      );
    } catch (e, st) {
      AppLogger.error('DatabaseHelper', 'service_orders card wash', e, st);
    }
  }

  Future<void> _ensureServiceOrdersOilChangeFilterColumns(Database db) async {
    try {
      final cols = <(String, String)>[
        ('engineFilterName', 'TEXT'),
        ('engineFilterPriceFils', 'INTEGER'),
        ('airFilterName', 'TEXT'),
        ('airFilterPriceFils', 'INTEGER'),
        ('gearFilterName', 'TEXT'),
        ('gearFilterPriceFils', 'INTEGER'),
        // JSON: [{code,name,priceFils,catalogEntryId?,customerProvided?,laborFils?}]
        ('oilFiltersJson', 'TEXT'),
        // الإصدار 51: أجور اليد المحفوظة في البطاقة، وسعر لتر هيدروليك الكتالوج
        // (null في البطاقات القديمة: تُحسب الأجرة من الإعدادات كما كانت).
        ('oilLaborFils', 'INTEGER'),
        ('hydraulicLaborFils', 'INTEGER'),
        ('powerHydraulicLaborFils', 'INTEGER'),
        ('hydraulicSellPerLiterFils', 'INTEGER'),
        ('powerHydraulicSellPerLiterFils', 'INTEGER'),
      ];
      for (final (col, type) in cols) {
        if (!await _tableHasColumn(db, 'service_orders', col)) {
          await db.execute('ALTER TABLE service_orders ADD COLUMN $col $type');
        }
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersOilChangeFilterColumns#1', e, st);
    }
  }

  Future<Database> _initDatabase() async {
    String path = join(await getDatabasesPath(), 'business_app.db');
    return await openDatabase(
      path,
      version: 54,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        // Reduce "database locked" warnings under concurrent access.
        // - busy_timeout: wait longer for locks instead of failing early
        // - WAL: better read/write concurrency (where supported)
        try {
          // On some Darwin builds, `execute` on PRAGMA may surface as
          // "not an error" due to driver quirks during open.
          await db.rawQuery('PRAGMA busy_timeout = 30000');
        } catch (_) {
          try {
            await db.rawQuery('PRAGMA busy_timeout(30000)');
          } catch (_) {}
        }
        try {
          await db.execute('PRAGMA journal_mode = WAL');
          await db.execute('PRAGMA synchronous = NORMAL');
        } catch (_) {
          // Some platforms/configurations may not support WAL; ignore safely.
        }
        // ترقية القاعدة وإصلاحات الفتح صيانة محلية يجريها كل جهاز بنفسه:
        // لا تُلتقط، وإلا وصل حذف إصلاح محلي إلى كل الأجهزة. يعود الالتقاط
        // في آخر [_onOpen].
        await ChangeCapture.setPaused(db, true);
      },
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
      onOpen: _onOpen,
    );
  }

  Future<void> _onOpen(Database db) async {
    await _ensureLoyaltySchema(db);
    await _ensureInstallmentTables(db);
    await _ensureInstallmentSettingsTable(db);
    await _ensureDebtSettingsTable(db);
    await _ensureCustomerDebtPaymentsTable(db);
    await _ensureSupplierApTables(db);
    await _ensureSupplierBillStockLinkColumns(db);
    await _ensureInstallmentFinanceColumns(db);
    await ensureExpensesSchema(db);
    await _ensureMoneyFilsColumns(db);
    await _ensureInvoiceActorShiftColumns(db);
    await _ensureCashLedgerActorShiftColumns(db);
    await _ensureMultiTenantFoundation(db);
    await _ensureStockVoucherSourceColumns(db);
    await _ensureRbacFoundation(db);
    await _ensureUserProfilesTable(db);
    await ensureUserDirectoryGlobalIdSchema(db);
    await _ensureBranchTopology(db);
    await _repairInstallmentInvoiceLinkage(db);
    await _reconcileInstallmentPlanPaidAmounts(db);
    await _ensureInventoryProductExtendedCols(db);
    await _ensureProductBatchesTable(db);
    await _ensurePurchaseOrdersTables(db);
    await ensureCashLedgerGlobalIdSchema(db);
    await ensureWorkShiftsGlobalIdSchema(db);
    await ensureCustomersGlobalIdSchema(db);
    await ensureSuppliersGlobalIdSchema(db);
    await ensureCategoriesBrandsGlobalIdSchema(db);
    await ensureProductsGlobalIdSchema(db);
    await StockLedger.ensureSchema(db);
    await StockActionsRepository.ensureSchema(db);
    await PurchaseListRepository.ensureSchema(db);
    await PriceListRepository.ensureUnitSchema(db);
    await ensureInvoicesGlobalIdSchema(db);
    await _ensureInvoiceItemsUnitCost(db);
    await _ensureProductUnitVariantsSchema(db);
    await _ensureInvoiceItemsUnitSnapshots(db);
    await _ensureInvoiceItemsClothingVariantSnapshots(db);
    await _ensureProductsBaseStockKind(db);
    await _ensureProductPinning(db);
    await _ensureProductsTenantScopedProductCodeUnique(db);
    await ensureProductColorsAndVariantsSchema(db);
    await _ensureProductVariantsGlobalIds(db);
    await _ensureServicesAndJobTicketsSchema(db);
    await _ensureOilVolumeStockPhase1Schema(db);
    await _ensureOilChangeStockLinkColumns(db);
    await _ensureOilChangeOilCatalogTable(db);
    await _ensureOilChangeHydraulicCatalogTable(db);
    await _ensureOilChangeFilterCatalogTable(db);
    // البند 1.9: الاستيراد من السحابة يتخطى الجداول غير الموجودة محلياً، فكانت
    // هذه الثلاثة تُنشأ فارغة لاحقاً وتُرفع فارغة فوق بيانات الخادم.
    await _ensureOilChangeFilterKindsTable(db);
    await _ensureOilChangeServicesTable(db);
    await _ensureCarWashServicesTable(db);
    await _ensureServiceOrdersOilChangeFilterColumns(db);
    await _ensureCustomerDebtExceptionColumns(db);
    await _ensureServiceOrdersOdometerUnit(db);
    await _ensureServiceOrdersCardWash(db);
    await CatalogIdentity.ensure(db);
    await ensureOilProductGradesSchema(db);
    await ensureBusinessAuditEventsTable(db);
    await LogIdentity.ensure(db);
    await ensureOwnerDashboardQueryIndexes(db);
    await ensurePharmacyCatalogTables(db);
    await ensureRestaurantTables(db);
    // سجل السيارات: الجدول، ثم ربط البطاقات القديمة (مرة واحدة فعلياً).
    try {
      await VehicleRegistry.ensureSchema(db);
      await VehicleRegistry.reconcile(db);
    } catch (e, st) {
      AppLogger.error('DatabaseHelper', 'vehicle registry setup failed', e, st);
    }
    // مرآة رصيد المستودع تحتاج عمود الكلفة الذي يُضاف أعلاه، فتُبنى بعده
    // (وإلا لا تعمل في أول جلسة على تثبيت جديد).
    await StockLedger.ensureWarehouseMirror(db);
    // آخر خطوة: المشغّلات تُبنى على الجداول والأعمدة بعد اكتمال الترقية.
    await ChangeCapture.ensure(db);
    await ChangeCapture.setPaused(db, false);
    await _flushMigrationIssues(db);
  }

  /// يحفظ أخطاء الترقية التي أُهملت في جدول محلي (آخر 200 فقط).
  /// لا يرمي أبداً: فتح القاعدة أهم من حفظ السجل.
  Future<void> _flushMigrationIssues(Database db) async {
    final issues = DbMigrationSafety.takePending();
    if (issues.isEmpty) return;
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS local_migration_issues (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          label TEXT NOT NULL,
          error TEXT NOT NULL,
          at TEXT NOT NULL
        )
      ''');
      final batch = db.batch();
      for (final i in issues) {
        batch.insert('local_migration_issues', {
          'label': i.label,
          'error': i.error,
          'at': i.at.toIso8601String(),
        });
      }
      batch.execute(
        'DELETE FROM local_migration_issues WHERE id NOT IN '
        '(SELECT id FROM local_migration_issues ORDER BY id DESC LIMIT '
        '${DbMigrationSafety.maxStoredIssues})',
      );
      await batch.commit(noResult: true);
    } catch (e, st) {
      AppLogger.error('Migration', 'flush issues failed', e, st);
    }
  }

  /// ربط بطاقة الغيار بصرف المخزون (زيت المحل).
  Future<void> _ensureOilChangeStockLinkColumns(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'service_orders', 'oilProductId')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN oilProductId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'oilLitersUsed')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN oilLitersUsed REAL',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'oilCustomerProvided')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN oilCustomerProvided '
          'INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'stockVoucherId')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN stockVoucherId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'oilWarehouseId')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN oilWarehouseId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'oilSellPerLiterFils')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN oilSellPerLiterFils INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'hydraulicType')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicType TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'hydraulicGrade')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicGrade TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'hydraulicSize')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicSize TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'hydraulicProductId')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicProductId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'hydraulicLitersUsed')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicLitersUsed REAL',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'hydraulicCustomerProvided',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicCustomerProvided '
          'INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'hydraulicWarehouseId',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicWarehouseId INTEGER',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'hydraulicStockVoucherId',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN hydraulicStockVoucherId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'powerHydraulicType')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicType TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'powerHydraulicGrade')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicGrade TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'powerHydraulicSize')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicSize TEXT',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'powerHydraulicProductId',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicProductId INTEGER',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'powerHydraulicLitersUsed',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicLitersUsed REAL',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'powerHydraulicCustomerProvided',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicCustomerProvided '
          'INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'powerHydraulicWarehouseId',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicWarehouseId INTEGER',
        );
      }
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'powerHydraulicStockVoucherId',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN powerHydraulicStockVoucherId INTEGER',
        );
      }
      await _ensureServiceOrdersOilChangeFilterColumns(db);
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilChangeStockLinkColumns#1', e, st);
    }
  }

  /// مرحلة 1 زيوت: متوسط تكلفة/مستودع + لقطات وحدة على بنود السند.
  Future<void> _ensureOilVolumeStockPhase1Schema(Database db) async {
    try {
      if (!await _tableHasColumn(
        db,
        'product_warehouse_stock',
        'avgCostFils',
      )) {
        await db.execute(
          'ALTER TABLE product_warehouse_stock '
          'ADD COLUMN avgCostFils INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(db, 'products', 'unitTemplateId')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN unitTemplateId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'stock_voucher_items', 'enteredQty')) {
        await db.execute(
          'ALTER TABLE stock_voucher_items ADD COLUMN enteredQty REAL',
        );
      }
      if (!await _tableHasColumn(db, 'stock_voucher_items', 'unitFactor')) {
        await db.execute(
          'ALTER TABLE stock_voucher_items ADD COLUMN unitFactor REAL',
        );
      }
      if (!await _tableHasColumn(db, 'stock_voucher_items', 'unitLabel')) {
        await db.execute(
          'ALTER TABLE stock_voucher_items ADD COLUMN unitLabel TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'stock_voucher_items', 'baseQty')) {
        await db.execute(
          'ALTER TABLE stock_voucher_items ADD COLUMN baseQty REAL',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureOilVolumeStockPhase1Schema#1', e, st);
    }
  }

  Future<void> _ensureServicesAndJobTicketsSchema(Database db) async {
    await _ensureProductsServiceColumns(db);
    await _ensureServiceOrdersSchema(db);
    await _ensureServiceOrdersCamelDeletedAt(db);
    await _ensureServiceOrdersEtaColumns(db);
    await _ensureServiceOrdersWorkStartedAtColumn(db);
    await _ensureServiceOrdersOilChangeColumns(db);
    await _ensureServiceOrderItemsSchema(db);
    await _ensureServiceOrderItemsCamelDeletedAt(db);
    await _migrateServiceOrdersAllowSuspendedStatus(db);
  }

  /// يسمح بحالة [suspended] لتعليق فاتورة غيار الزيت — القيد القديم كان يمنعها.
  Future<void> _migrateServiceOrdersAllowSuspendedStatus(Database db) async {
    try {
      if (!await _tableExists(db, 'service_orders')) return;

      final ddlRows = await db.rawQuery(
        "SELECT sql FROM sqlite_master WHERE type='table' AND name='service_orders'",
      );
      if (ddlRows.isEmpty) return;
      final ddl = ddlRows.first['sql']?.toString() ?? '';
      if (ddl.contains("'suspended'")) return;
      if (!ddl.toUpperCase().contains('CHECK')) return;

      const updatedCheck =
          "CHECK(status IN ('pending', 'in_progress', 'completed', "
          "'delivered', 'cancelled', 'suspended'))";
      final patched = ddl.replaceAll(
        RegExp(
          r'CHECK\s*\(\s*status\s+IN\s*\([^)]+\)\s*\)',
          caseSensitive: false,
        ),
        updatedCheck,
      );
      if (patched == ddl) return;

      var createNew = patched.replaceFirst(
        'CREATE TABLE service_orders',
        'CREATE TABLE service_orders_new',
      );
      if (createNew == patched) {
        createNew = patched.replaceFirst(
          'CREATE TABLE "service_orders"',
          'CREATE TABLE service_orders_new',
        );
      }
      if (createNew == patched) return;

      await db.execute('PRAGMA foreign_keys = OFF');
      await db.transaction((txn) async {
        await txn.execute(createNew);
        await txn.execute(
          'INSERT INTO service_orders_new SELECT * FROM service_orders',
        );
        await txn.execute('DROP TABLE service_orders');
        await txn.execute(
          'ALTER TABLE service_orders_new RENAME TO service_orders',
        );
      });
      await db.execute('PRAGMA foreign_keys = ON');
      await _recreateServiceOrdersIndexes(db);
      AppLogger.info(
        'database',
        'service_orders.status now allows suspended (oil change park)',
      );
    } catch (e, st) {
      AppLogger.error(
        'DatabaseHelper',
        '_migrateServiceOrdersAllowSuspendedStatus failed',
        e,
        st,
      );
    }
  }

  Future<void> _recreateServiceOrdersIndexes(Database db) async {
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_lookup '
        'ON service_orders(tenantId, deletedAt, status)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_customer_lookup '
        'ON service_orders(tenantId, deletedAt, customerId)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_invoice_lookup '
        'ON service_orders(tenantId, invoiceId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_recreateServiceOrdersIndexes#1', e, st);
    }
  }

  /// إصدارات قديمة قد تكون أنشأت الجدول بدون عمود الحذف الناعم (camelCase).
  Future<void> _ensureServiceOrdersCamelDeletedAt(Database db) async {
    try {
      if (await _tableExists(db, 'service_orders') &&
          !await _tableHasColumn(db, 'service_orders', 'deletedAt')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN deletedAt TEXT',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersCamelDeletedAt#1', e, st);
    }
  }

  Future<void> _ensureServiceOrderItemsCamelDeletedAt(Database db) async {
    try {
      if (await _tableExists(db, 'service_order_items') &&
          !await _tableHasColumn(db, 'service_order_items', 'deletedAt')) {
        await db.execute(
          'ALTER TABLE service_order_items ADD COLUMN deletedAt TEXT',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrderItemsCamelDeletedAt#1', e, st);
    }
  }

  /// بعد مسح بيانات العمل: يضمن وجود صف مستأجر نشط واحد على الأقل.
  ///
  /// **سبب شائع لفشل شاشة التذاكر:** صف `id=1` موجود لكن `isActive=0`؛ عندها
  /// `INSERT OR IGNORE` لا يُحدّث الصف وتبقى `TenantContextService` بلا مستأجر نشط.
  Future<void> _ensureTenantsMinimumSeed(Database db) async {
    final nowIso = DateTime.now().toIso8601String();
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS tenants (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          code TEXT NOT NULL UNIQUE,
          name TEXT NOT NULL,
          isActive INTEGER NOT NULL DEFAULT 1,
          createdAt TEXT NOT NULL
        )
      ''');
      await db.insert('tenants', {
        'id': 1,
        'code': 'default',
        'name': 'Default Tenant',
        'isActive': 1,
        'createdAt': nowIso,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      // تنشيط صريح لـ id=1 إن وُجد معطّلاً سابقاً. لا كتابة إن كان نشطاً، فلا
      // يُلتقط تعديل وهمي عند كل فتح (المرحلة 3).
      await db.update(
        'tenants',
        {'isActive': 1},
        where: 'id = ? AND isActive IS NOT 1',
        whereArgs: <Object?>[1],
      );

      final countRows = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM tenants WHERE isActive = 1',
      );
      final activeCount = (countRows.first['c'] as num?)?.toInt() ?? 0;
      if (activeCount == 0) {
        final any = await db.query('tenants', orderBy: 'id ASC', limit: 1);
        if (any.isNotEmpty) {
          final id = (any.first['id'] as num?)?.toInt();
          if (id != null && id > 0) {
            await db.update(
              'tenants',
              {'isActive': 1},
              where: 'id = ?',
              whereArgs: <Object?>[id],
            );
          }
        } else {
          await db.insert('tenants', {
            'code': 'default',
            'name': 'Default Tenant',
            'isActive': 1,
            'createdAt': nowIso,
          });
        }
      }
    } catch (e, st) {
      AppLogger.error(
        'DatabaseHelper',
        '_ensureTenantsMinimumSeed failed',
        e,
        st,
      );
    }
  }

  /// مدة الخدمة المتوقعة وموعد التسليم المقترح — لتذاكر الصيانة.
  Future<void> _ensureServiceOrdersEtaColumns(Database db) async {
    try {
      if (!await _tableHasColumn(
        db,
        'service_orders',
        'expectedDurationMinutes',
      )) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN expectedDurationMinutes INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'service_orders', 'promisedDeliveryAt')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN promisedDeliveryAt TEXT',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersEtaColumns#1', e, st);
    }
  }

  /// وقت بدء العمل الفعلي — أساس عدّ موعد التسليم بعد زر «بدء العمل».
  Future<void> _ensureServiceOrdersWorkStartedAtColumn(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'service_orders', 'workStartedAt')) {
        await db.execute(
          'ALTER TABLE service_orders ADD COLUMN workStartedAt TEXT',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersWorkStartedAtColumn#1', e, st);
    }
  }

  /// نوع السجل: repair | oil_change — فصل غيار الزيت عن تذاكر الصيانة.
  Future<void> _ensureServiceOrdersOrderKind(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'service_orders', 'orderKind')) {
        await db.execute(
          "ALTER TABLE service_orders ADD COLUMN orderKind TEXT NOT NULL DEFAULT 'repair'",
        );
      }
      await db.execute('''
        UPDATE service_orders
        SET orderKind = 'oil_change'
        WHERE orderKind = 'repair'
          AND (
            (oilType IS NOT NULL AND TRIM(oilType) != '')
            OR (odometerCurrent IS NOT NULL AND TRIM(odometerCurrent) != '')
          )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersOrderKind#1', e, st);
    }
  }

  /// أعمدة إضافية لبطاقة صيانة وتغيير زيت السيارات
  Future<void> _ensureServiceOrdersOilChangeColumns(Database db) async {
    try {
      final cols = [
        'carModel',
        'engineSize',
        'odometerCurrent',
        'odometerNext',
        'oilType',
        'oilViscosity',
        'oilSize',
        'filterType',
        'requestedServices',
        'customerPhone',
      ];
      for (final col in cols) {
        if (!await _tableHasColumn(db, 'service_orders', col)) {
          await db.execute('ALTER TABLE service_orders ADD COLUMN $col TEXT');
        }
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersOilChangeColumns#1', e, st);
    }
  }

  Future<void> _ensureProductsServiceColumns(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'products', 'isService')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN isService INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(db, 'products', 'serviceKind')) {
        await db.execute('ALTER TABLE products ADD COLUMN serviceKind TEXT');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_isService '
        'ON products(tenantId, isService)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductsServiceColumns#1', e, st);
    }
  }

  Future<void> _ensureServiceOrdersSchema(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS service_orders (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          global_id TEXT UNIQUE,
          tenantId INTEGER NOT NULL DEFAULT 1,
          customerId INTEGER,
          customerNameSnapshot TEXT NOT NULL,
          deviceName TEXT NOT NULL,
          deviceSerial TEXT,
          serviceId INTEGER,
          estimatedPriceFils INTEGER NOT NULL DEFAULT 0,
          agreedPriceFils INTEGER,
          advancePaymentFils INTEGER NOT NULL DEFAULT 0,
          status TEXT NOT NULL DEFAULT 'pending'
            CHECK(status IN ('pending', 'in_progress', 'completed', 'delivered', 'cancelled', 'suspended')),
          technicianId INTEGER,
          technicianName TEXT,
          issueDescription TEXT,
          completionNotes TEXT,
          invoiceId INTEGER,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT,
          FOREIGN KEY(customerId) REFERENCES customers(id) ON DELETE SET NULL,
          FOREIGN KEY(serviceId) REFERENCES products(id) ON DELETE SET NULL,
          FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE SET NULL
        )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersSchema#1', e, st);
    }

    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_lookup '
        'ON service_orders(tenantId, deletedAt, status)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_customer_lookup '
        'ON service_orders(tenantId, deletedAt, customerId)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_orders_invoice_lookup '
        'ON service_orders(tenantId, invoiceId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrdersSchema#2', e, st);
    }
  }

  Future<void> _ensureServiceOrderItemsSchema(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS service_order_items (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          global_id TEXT UNIQUE,
          tenantId INTEGER NOT NULL DEFAULT 1,
          orderGlobalId TEXT NOT NULL,
          productId INTEGER NOT NULL,
          productName TEXT NOT NULL,
          quantity INTEGER NOT NULL DEFAULT 1,
          priceFils INTEGER NOT NULL,
          totalFils INTEGER NOT NULL,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL,
          deletedAt TEXT,
          FOREIGN KEY(productId) REFERENCES products(id) ON DELETE RESTRICT
        )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrderItemsSchema#1', e, st);
    }

    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_order_items_lookup '
        'ON service_order_items(tenantId, deletedAt, orderGlobalId)',
      );
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_service_order_items_product_stats '
        'ON service_order_items(tenantId, deletedAt, productId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureServiceOrderItemsSchema#2', e, st);
    }
  }

  Future<void> _ensureInvoiceItemsClothingVariantSnapshots(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'invoice_items', 'productVariantId')) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN productVariantId INTEGER',
        );
      }
      if (!await _tableHasColumn(
        db,
        'invoice_items',
        'variantColorNameSnapshot',
      )) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN variantColorNameSnapshot TEXT',
        );
      }
      if (!await _tableHasColumn(db, 'invoice_items', 'variantSizeSnapshot')) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN variantSizeSnapshot TEXT',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsClothingVariantSnapshots#1', e, st);
    }

    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_invoice_items_productVariantId '
        'ON invoice_items(productVariantId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsClothingVariantSnapshots#2', e, st);
    }
  }

  // PR-4: global_id حرج للمزامنة — استبدلنا catch (_) {} الصامت بـ runIdempotent.
  Future<void> _ensureProductVariantsGlobalIds(Database db) async {
    if (!await _tableHasColumn(db, 'product_colors', 'global_id')) {
      await DbMigrationSafety.runIdempotent(
        'add product_colors.global_id',
        () =>
            db.execute('ALTER TABLE product_colors ADD COLUMN global_id TEXT'),
      );
    }
    if (!await _tableHasColumn(db, 'product_variants', 'global_id')) {
      await DbMigrationSafety.runIdempotent(
        'add product_variants.global_id',
        () => db.execute(
          'ALTER TABLE product_variants ADD COLUMN global_id TEXT',
        ),
      );
    }

    try {
      final uuid = const Uuid();
      final colors = await db.query(
        'product_colors',
        columns: ['id'],
        where: 'global_id IS NULL OR TRIM(global_id) = ""',
      );
      for (final r in colors) {
        final id = (r['id'] as num?)?.toInt();
        if (id == null || id <= 0) continue;
        await db.update(
          'product_colors',
          {'global_id': uuid.v4()},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductVariantsGlobalIds#1', e, st);
    }

    try {
      final uuid = const Uuid();
      final vars = await db.query(
        'product_variants',
        columns: ['id'],
        where: 'global_id IS NULL OR TRIM(global_id) = ""',
      );
      for (final r in vars) {
        final id = (r['id'] as num?)?.toInt();
        if (id == null || id <= 0) continue;
        await db.update(
          'product_variants',
          {'global_id': uuid.v4()},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductVariantsGlobalIds#2', e, st);
    }

    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_product_colors_global_id '
        'ON product_colors(global_id)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductVariantsGlobalIds#3', e, st);
    }
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_product_variants_global_id '
        'ON product_variants(global_id)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductVariantsGlobalIds#4', e, st);
    }
  }

  // PR-4 (roadmap_phase2_execution_v1 §4): migrations مالية حرجة مع
  // runIdempotent — يبتلع "duplicate column" بصمت لكن يُسجّل ويرمي
  // أي خطأ حقيقي (صلاحيات، disk، schema corruption) بدلاً من ابتلاعه.
  Future<void> _ensureMoneyFilsColumns(Database db) async {
    Future<void> addIntFilsColumn(String table, String column) async {
      if (!await _tableExists(db, table)) return;
      if (await _tableHasColumn(db, table, column)) return;
      await DbMigrationSafety.runIdempotent(
        'add $table.$column (INTEGER fils)',
        () => db.execute(
          'ALTER TABLE $table ADD COLUMN $column INTEGER NOT NULL DEFAULT 0',
        ),
      );
    }

    await addIntFilsColumn('invoices', 'discountFils');
    await addIntFilsColumn('invoices', 'taxFils');
    await addIntFilsColumn('invoices', 'advancePaymentFils');
    await addIntFilsColumn('invoices', 'totalFils');
    await addIntFilsColumn('invoices', 'loyaltyDiscountFils');

    await addIntFilsColumn('invoice_items', 'priceFils');
    await addIntFilsColumn('invoice_items', 'totalFils');
    await addIntFilsColumn('invoice_items', 'unitCostFils');

    await addIntFilsColumn('cash_ledger', 'amountFils');
    await addIntFilsColumn('expenses', 'amountFils');

    // PR-5 (roadmap_phase2_execution_v1 §4): أعمدة *Fils للأقساط لإغلاق
    // فجوة "الأقساط بدون fils". تُحوّل القيم القديمة في backfill بعد ALTER.
    await addIntFilsColumn('installment_plans', 'totalAmountFils');
    await addIntFilsColumn('installment_plans', 'paidAmountFils');
    await addIntFilsColumn('installments', 'amountFils');

    await _backfillInstallmentFilsColumns(db);
    await _backfillExpenseFilsColumns(db);
  }

  /// تحويل `expenses.amount` (REAL دينار) إلى `amountFils` للتقارير.
  Future<void> _backfillExpenseFilsColumns(Database db) async {
    if (!await _tableExists(db, 'expenses')) return;
    if (!await _tableHasColumn(db, 'expenses', 'amountFils')) return;
    await DbMigrationSafety.runIdempotent(
      'backfill expenses.amountFils',
      () => db.execute(
        "UPDATE expenses SET "
        "amountFils = CAST(ROUND(IFNULL(amount, 0) * 1000) AS INTEGER) "
        "WHERE IFNULL(amountFils, 0) = 0 AND IFNULL(amount, 0) > 0",
      ),
    );
  }

  /// PR-5: تحويل أعمدة REAL القديمة إلى INTEGER fils لكل صفوف الأقساط.
  /// idempotent — يتعامل فقط مع الصفوف التي لم تُحوَّل بعد.
  Future<void> _backfillInstallmentFilsColumns(Database db) async {
    if (await _tableHasColumn(db, 'installment_plans', 'totalAmountFils') &&
        await _tableHasColumn(db, 'installment_plans', 'paidAmountFils')) {
      await DbMigrationSafety.runIdempotent(
        'backfill installment_plans.*Fils',
        () => db.execute(
          "UPDATE installment_plans SET "
          "totalAmountFils = CAST(ROUND(IFNULL(totalAmount, 0) * 1000) AS INTEGER), "
          "paidAmountFils = CAST(ROUND(IFNULL(paidAmount, 0) * 1000) AS INTEGER) "
          "WHERE (totalAmountFils = 0 AND IFNULL(totalAmount, 0) != 0) "
          "   OR (paidAmountFils = 0 AND IFNULL(paidAmount, 0) != 0)",
        ),
      );
    }
    if (await _tableHasColumn(db, 'installments', 'amountFils')) {
      await DbMigrationSafety.runIdempotent(
        'backfill installments.amountFils',
        () => db.execute(
          "UPDATE installments SET "
          "amountFils = CAST(ROUND(IFNULL(amount, 0) * 1000) AS INTEGER) "
          "WHERE amountFils = 0 AND IFNULL(amount, 0) != 0",
        ),
      );
    }
  }

  /// جدول آمن للمزامنة: بيانات المستخدم العامة فقط بدون حقول تسجيل الدخول الحساسة.
  Future<void> _ensureUserProfilesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_profiles (
        id INTEGER PRIMARY KEY,
        username TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'staff',
        email TEXT,
        phone TEXT,
        phone2 TEXT NOT NULL DEFAULT '',
        displayName TEXT,
        jobTitle TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        pinHash TEXT,
        pinSalt TEXT,
        createdAt TEXT NOT NULL,
        updatedAt TEXT
      )
    ''');
    await _ensureUserProfilesPinColumns(db);
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_profiles_active ON user_profiles(isActive)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_profiles_username ON user_profiles(username)',
    );

    final users = await db.query(
      'users',
      columns: const [
        'id',
        'username',
        'role',
        'email',
        'phone',
        'phone2',
        'displayName',
        'jobTitle',
        'isActive',
        'createdAt',
        'updatedAt',
      ],
    );
    if (users.isEmpty) return;
    final now = DateTime.now().toIso8601String();
    final batch = db.batch();
    for (final u in users) {
      final idNum = u['id'] as num?;
      if (idNum == null) continue;
      batch.insert('user_profiles', {
        'id': idNum.toInt(),
        'username': (u['username'] ?? '').toString().trim().toLowerCase(),
        'role': ((u['role'] ?? 'staff').toString().trim().isEmpty)
            ? 'staff'
            : (u['role'] ?? 'staff').toString().trim(),
        'email': (u['email'] ?? '').toString().trim(),
        'phone': (u['phone'] ?? '').toString().trim(),
        'phone2': (u['phone2'] ?? '').toString().trim(),
        'displayName': (u['displayName'] ?? '').toString().trim(),
        'jobTitle': (u['jobTitle'] ?? '').toString().trim(),
        'isActive': ((u['isActive'] as num?)?.toInt() ?? 1) == 1 ? 1 : 0,
        'createdAt': ((u['createdAt'] ?? '').toString().trim().isEmpty)
            ? now
            : (u['createdAt'] ?? '').toString(),
        'updatedAt': ((u['updatedAt'] ?? '').toString().trim().isEmpty)
            ? now
            : (u['updatedAt'] ?? '').toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  /// أعمدة hash PIN للموظفين — تُزامَن عبر [user_profiles] (بدون plaintext).
  Future<void> _ensureUserProfilesPinColumns(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'user_profiles', 'pinHash')) {
        await db.execute('ALTER TABLE user_profiles ADD COLUMN pinHash TEXT');
      }
      if (!await _tableHasColumn(db, 'user_profiles', 'pinSalt')) {
        await db.execute('ALTER TABLE user_profiles ADD COLUMN pinSalt TEXT');
      }
      await db.rawUpdate('''
        UPDATE user_profiles
        SET
          pinHash = (SELECT u.passwordHash FROM users u WHERE u.id = user_profiles.id),
          pinSalt = (SELECT u.passwordSalt FROM users u WHERE u.id = user_profiles.id)
        WHERE IFNULL(user_profiles.role, 'staff') != 'owner'
          AND (IFNULL(user_profiles.pinHash, '') = '' OR IFNULL(user_profiles.pinSalt, '') = '')
          AND EXISTS (
            SELECT 1 FROM users u
            WHERE u.id = user_profiles.id
              AND IFNULL(u.passwordHash, '') != ''
              AND IFNULL(u.passwordSalt, '') != ''
          )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureUserProfilesPinColumns#1', e, st);
    }
  }

  /// منتجات مثبّتة في لوحة التحكم — بطاقة وصول سريع لفاتورة جديدة.
  Future<void> _ensureProductPinning(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'products', 'isPinned')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN isPinned INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(db, 'products', 'pinnedAt')) {
        await db.execute('ALTER TABLE products ADD COLUMN pinnedAt INTEGER');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_products_pinned ON products(isPinned, pinnedAt)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductPinning#1', e, st);
    }
  }

  Future<void> _ensureProductsTenantScopedProductCodeUnique(Database db) async {
    if (!await _tableHasColumn(db, 'products', 'tenantId')) return;
    if (!await _tableHasColumn(db, 'products', 'productCode')) return;

    await db.execute(
      "UPDATE products SET productCode = NULL WHERE productCode IS NOT NULL AND TRIM(productCode) = ''",
    );

    final rows = await db.rawQuery(
      "SELECT sql FROM sqlite_master WHERE type='table' AND name='products' LIMIT 1",
    );
    final tableSql = rows.isEmpty
        ? ''
        : (rows.first['sql'] ?? '').toString().toLowerCase();
    final hasLegacyGlobalUnique = tableSql.contains('productcode text unique');

    if (!hasLegacyGlobalUnique) {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS uq_products_tenant_product_code ON products(tenantId, productCode)',
      );
      return;
    }

    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      await db.transaction((txn) async {
        await txn.execute('''
          CREATE TABLE products_new (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            barcode TEXT UNIQUE,
            productCode TEXT,
            categoryId INTEGER,
            brandId INTEGER,
            buyPrice REAL NOT NULL DEFAULT 0,
            sellPrice REAL NOT NULL DEFAULT 0,
            minSellPrice REAL NOT NULL DEFAULT 0,
            qty REAL NOT NULL DEFAULT 0,
            lowStockThreshold REAL NOT NULL DEFAULT 0,
            status TEXT NOT NULL DEFAULT 'instock',
            isActive INTEGER NOT NULL DEFAULT 1,
            createdAt TEXT NOT NULL,
            updatedAt TEXT,
            description TEXT,
            imagePath TEXT,
            imageUrl TEXT,
            internalNotes TEXT,
            tags TEXT,
            saleUnit TEXT,
            supplierName TEXT,
            taxPercent REAL NOT NULL DEFAULT 0,
            discountPercent REAL NOT NULL DEFAULT 0,
            discountAmount REAL NOT NULL DEFAULT 0,
            buyConversionLabel TEXT,
            trackInventory INTEGER NOT NULL DEFAULT 1,
            allowNegativeStock INTEGER NOT NULL DEFAULT 0,
            supplierItemCode TEXT,
            netWeightGrams REAL,
            manufacturingDate TEXT,
            expiryDate TEXT,
            grade TEXT,
            batchNumber TEXT,
            expiryAlertDaysBefore INTEGER,
            tenantId INTEGER NOT NULL DEFAULT 1,
            stockBaseKind INTEGER NOT NULL DEFAULT 0,
            isPinned INTEGER NOT NULL DEFAULT 0,
            pinnedAt INTEGER,
            FOREIGN KEY(categoryId) REFERENCES categories(id) ON DELETE SET NULL,
            FOREIGN KEY(brandId) REFERENCES brands(id) ON DELETE SET NULL
          )
        ''');

        await txn.execute('''
          INSERT INTO products_new (
            id, name, barcode, productCode, categoryId, brandId, buyPrice, sellPrice,
            minSellPrice, qty, lowStockThreshold, status, isActive, createdAt, updatedAt,
            description, imagePath, imageUrl, internalNotes, tags, saleUnit, supplierName,
            taxPercent, discountPercent, discountAmount, buyConversionLabel, trackInventory,
            allowNegativeStock, supplierItemCode, netWeightGrams, manufacturingDate, expiryDate,
            grade, batchNumber, expiryAlertDaysBefore, tenantId, stockBaseKind, isPinned, pinnedAt
          )
          SELECT
            id, name, barcode, productCode, categoryId, brandId, buyPrice, sellPrice,
            minSellPrice, qty, lowStockThreshold, status, isActive, createdAt, updatedAt,
            description, imagePath, imageUrl, internalNotes, tags, saleUnit, supplierName,
            taxPercent, discountPercent, discountAmount, buyConversionLabel, trackInventory,
            allowNegativeStock, supplierItemCode, netWeightGrams, manufacturingDate, expiryDate,
            grade, batchNumber, expiryAlertDaysBefore, tenantId, stockBaseKind, isPinned, pinnedAt
          FROM products
        ''');

        await txn.execute('DROP TABLE products');
        await txn.execute('ALTER TABLE products_new RENAME TO products');

        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_name ON products(name)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_barcode ON products(barcode)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_code ON products(productCode)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_status ON products(status)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_createdAt ON products(createdAt)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_tenantId ON products(tenantId)',
        );
        await txn.execute(
          'CREATE INDEX IF NOT EXISTS idx_products_pinned ON products(isPinned, pinnedAt)',
        );
        await txn.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS uq_products_tenant_product_code ON products(tenantId, productCode)',
        );
      });
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }
  }

  /// نظام وحدات/تحويلات لكل منتج (قطعة/طبقة/باكيت/غم/كغم...) مع باركود لكل وحدة (اختياري).
  ///
  /// هذا لا يغيّر سلوك النظام الحالي مباشرة: يُنشئ جداول/فهارس فقط ويترك الاستخدام للطبقات الأعلى.
  Future<void> _ensureProductUnitVariantsSchema(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_unit_variants(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          productId INTEGER NOT NULL,
          unitName TEXT NOT NULL,
          unitSymbol TEXT,
          factorToBase REAL NOT NULL,
          barcode TEXT,
          sellPrice REAL,
          minSellPrice REAL,
          isDefault INTEGER NOT NULL DEFAULT 0,
          isActive INTEGER NOT NULL DEFAULT 1,
          createdAt TEXT NOT NULL,
          FOREIGN KEY(productId) REFERENCES products(id) ON DELETE CASCADE
        )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductUnitVariantsSchema#1', e, st);
    }
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_puv_productId ON product_unit_variants(productId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductUnitVariantsSchema#2', e, st);
    }
    // Unique barcode when present (SQLite supports partial indexes).
    try {
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS uq_puv_barcode
        ON product_unit_variants(barcode)
        WHERE barcode IS NOT NULL AND TRIM(barcode) != ''
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductUnitVariantsSchema#3', e, st);
    }
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_puv_active ON product_unit_variants(productId, isActive)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductUnitVariantsSchema#4', e, st);
    }
  }

  /// تخزين معلومات الوحدة المُدخلة وقت البيع، مع إبقاء `quantity` = الكمية الأساسية لضمان عدم كسر المخزون والتقارير.
  Future<void> _ensureInvoiceItemsUnitSnapshots(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'invoice_items', 'unitVariantId')) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN unitVariantId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'invoice_items', 'unitLabel')) {
        await db.execute('ALTER TABLE invoice_items ADD COLUMN unitLabel TEXT');
      }
      if (!await _tableHasColumn(db, 'invoice_items', 'unitFactor')) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN unitFactor REAL',
        );
      }
      if (!await _tableHasColumn(db, 'invoice_items', 'enteredQty')) {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN enteredQty REAL',
        );
      }
      if (!await _tableHasColumn(db, 'invoice_items', 'baseQty')) {
        await db.execute('ALTER TABLE invoice_items ADD COLUMN baseQty REAL');
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsUnitSnapshots#1', e, st);
    }

    // Backfill القديمة: عامل 1، المُدخل = الأساسي.
    try {
      await db.rawUpdate('''
        UPDATE invoice_items
        SET
          unitFactor = COALESCE(unitFactor, 1),
          enteredQty = COALESCE(enteredQty, quantity),
          baseQty = COALESCE(baseQty, quantity),
          unitLabel = COALESCE(
            unitLabel,
            (SELECT COALESCE(NULLIF(TRIM(p.saleUnit), ''), 'قطعة')
             FROM products p
             WHERE p.id = invoice_items.productId)
          )
        WHERE unitFactor IS NULL OR enteredQty IS NULL OR baseQty IS NULL OR unitLabel IS NULL
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsUnitSnapshots#2', e, st);
    }

    // فهارس مساعدة للفواتير/التقارير.
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_invoice_items_unitVariantId ON invoice_items(unitVariantId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsUnitSnapshots#3', e, st);
    }
  }

  /// نوع وحدة المخزون الأساسية للمنتج:
  /// - 0 = عدد (قطعة كأساس)
  /// - 1 = وزن (**كيلوغرام** كأساس — اعتُمد اعتباراً من ترقية قاعدة 40؛ قبلها كانت الغرام)
  ///
  /// لا نغيّر القيم القديمة تلقائياً؛ الافتراضي 0 لضمان عدم تغيير سلوك المتاجر الحالية.
  Future<void> _ensureProductsBaseStockKind(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'products', 'stockBaseKind')) {
        await db.execute(
          'ALTER TABLE products ADD COLUMN stockBaseKind INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductsBaseStockKind#1', e, st);
    }
    // إنشاء variant افتراضي (factor=1) لكل منتج نشط بلا وحدة — دفعة واحدة
    // لتفادي معاملة طويلة (N×استعلام) تسبب قفل SQLite وتحذيرات busy_timeout.
    try {
      final now = DateTime.now().toIso8601String();
      await db.execute('''
        INSERT INTO product_unit_variants (
          productId,
          unitName,
          unitSymbol,
          factorToBase,
          barcode,
          sellPrice,
          minSellPrice,
          isDefault,
          isActive,
          createdAt
        )
        SELECT
          p.id,
          CASE
            WHEN p.saleUnit IS NULL OR TRIM(p.saleUnit) = '' THEN 'قطعة'
            ELSE TRIM(p.saleUnit)
          END,
          NULL,
          1.0,
          NULL,
          p.sellPrice,
          p.minSellPrice,
          1,
          1,
          '$now'
        FROM products p
        WHERE p.isActive = 1
          AND NOT EXISTS (
            SELECT 1 FROM product_unit_variants v
            WHERE v.productId = p.id
            LIMIT 1
          )
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureProductsBaseStockKind#2', e, st);
    }
  }

  /// عمود التكلفة المثبّتة وقت البيع على سطر الفاتورة.
  /// - يضاف كعمود اختياري (NULL = غير مثبّت).
  /// - Backfill بالدفعة الواحدة لأي سطور قديمة بدون تكلفة (من products.buyPrice).
  Future<void> _ensureInvoiceItemsUnitCost(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'invoice_items', 'unitCost')) {
        await db.execute('ALTER TABLE invoice_items ADD COLUMN unitCost REAL');
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsUnitCost#1', e, st);
    }
    try {
      await db.rawUpdate('''
        UPDATE invoice_items
        SET unitCost = COALESCE(
          (SELECT p.buyPrice FROM products p WHERE p.id = invoice_items.productId),
          0
        )
        WHERE unitCost IS NULL
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInvoiceItemsUnitCost#2', e, st);
    }
  }

  /// [paidAmount] في الخطة = مقدّم الفاتورة + مجموع أقساط الجدول المسدّدة (لا مجموع الأقساط وحده).
  Future<void> _setPlanPaidAmountCombined(
    DatabaseExecutor ex, {
    required int planId,
    required int? invoiceId,
  }) async {
    var advance = 0.0;
    if (invoiceId != null && invoiceId > 0) {
      final inv = await ex.query(
        'invoices',
        columns: ['advancePayment'],
        where: 'id = ?',
        whereArgs: [invoiceId],
        limit: 1,
      );
      if (inv.isNotEmpty) {
        advance = (inv.first['advancePayment'] as num?)?.toDouble() ?? 0;
      }
    }
    final sumRows = await ex.rawQuery(
      'SELECT IFNULL(SUM(amount), 0) AS s FROM installments WHERE planId = ? AND paid = 1',
      [planId],
    );
    final instPaid = (sumRows.first['s'] as num?)?.toDouble() ?? 0.0;
    var combined = advance + instPaid;
    final planRows = await ex.query(
      'installment_plans',
      columns: ['totalAmount'],
      where: 'id = ?',
      whereArgs: [planId],
      limit: 1,
    );
    if (planRows.isNotEmpty) {
      final total = (planRows.first['totalAmount'] as num?)?.toDouble() ?? 0;
      final combinedFils = (combined * 1000).round();
      final totalFils = (total * 1000).round();
      if (combinedFils > totalFils) combined = total;
    }
    await ex.update(
      'installment_plans',
      {
        'paidAmount': combined,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [planId],
    );
  }

  Future<void> _reconcileInstallmentPlanPaidAmounts(Database db) async {
    try {
      final plans = await db.query(
        'installment_plans',
        columns: ['id', 'invoiceId'],
      );
      for (final row in plans) {
        await _setPlanPaidAmountCombined(
          db,
          planId: row['id'] as int,
          invoiceId: row['invoiceId'] as int?,
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_reconcileInstallmentPlanPaidAmounts#1', e, st);
    }
  }

  /// قواعد قديمة قد تفتقد جداول التقسيط (لم تُنشأ في [onUpgrade] السابق).
  Future<void> _ensureInstallmentTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installment_plans(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoiceId INTEGER,
        customerName TEXT,
        customerId INTEGER,
        totalAmount REAL,
        paidAmount REAL,
        numberOfInstallments INTEGER,
        FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installments(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        planId INTEGER,
        dueDate TEXT,
        amount REAL,
        paid INTEGER,
        paidDate TEXT,
        FOREIGN KEY(planId) REFERENCES installment_plans(id) ON DELETE CASCADE
      )
    ''');
    try {
      if (!await _tableHasColumn(db, 'installment_plans', 'customerId')) {
        await db.execute(
          'ALTER TABLE installment_plans ADD COLUMN customerId INTEGER',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureInstallmentTables#1', e, st);
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE invoices(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        customerName TEXT,
        date TEXT,
        type INTEGER,
        discount REAL,
        discountFils INTEGER NOT NULL DEFAULT 0,
        tax REAL,
        taxFils INTEGER NOT NULL DEFAULT 0,
        advancePayment REAL,
        advancePaymentFils INTEGER NOT NULL DEFAULT 0,
        total REAL,
        totalFils INTEGER NOT NULL DEFAULT 0,
        isReturned INTEGER,
        originalInvoiceId INTEGER,
        deliveryAddress TEXT,
        createdByUserName TEXT,
        actorUserId INTEGER,
        shiftOwnerUserId INTEGER,
        discountPercent REAL NOT NULL DEFAULT 0,
        workShiftId INTEGER,
        customerId INTEGER,
        loyaltyDiscount REAL NOT NULL DEFAULT 0,
        loyaltyDiscountFils INTEGER NOT NULL DEFAULT 0,
        loyaltyPointsRedeemed INTEGER NOT NULL DEFAULT 0,
        loyaltyPointsEarned INTEGER NOT NULL DEFAULT 0,
        updatedAt TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE invoice_items(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        invoice_global_id TEXT,
        product_global_id TEXT,
        updatedAt TEXT,
        invoiceId INTEGER,
        productName TEXT,
        quantity INTEGER,
        price REAL,
        priceFils INTEGER NOT NULL DEFAULT 0,
        total REAL,
        totalFils INTEGER NOT NULL DEFAULT 0,
        unitCostFils INTEGER NOT NULL DEFAULT 0,
        productId INTEGER,
        FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE CASCADE,
        FOREIGN KEY(productId) REFERENCES products(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE cash_ledger(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        transactionType TEXT NOT NULL,
        amount REAL NOT NULL,
        amountFils INTEGER NOT NULL DEFAULT 0,
        description TEXT,
        invoiceId INTEGER,
        workShiftId INTEGER,
        actorUserId INTEGER,
        shiftOwnerUserId INTEGER,
        createdAt TEXT NOT NULL,
        updatedAt TEXT,
        FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE installment_plans(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        invoiceId INTEGER,
        customerName TEXT,
        customerId INTEGER,
        totalAmount REAL,
        paidAmount REAL,
        numberOfInstallments INTEGER,
        FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE installments(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        planId INTEGER,
        dueDate TEXT,
        amount REAL,
        paid INTEGER,
        paidDate TEXT,
        FOREIGN KEY(planId) REFERENCES installment_plans(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE parked_sales (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT,
        payload TEXT NOT NULL,
        createdAt TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');

    await _createRelationalCore(db);
    await _createPriceAndStocktaking(db);
    await _createWorkShiftsTable(db);
    await _createPrintSettingsTable(db);
    await _createLoyaltyTables(db);
    await _createInstallmentSettingsTable(db);
    await _ensureSupplierApTables(db);
    await _ensureSupplierBillStockLinkColumns(db);
    await _ensureMultiTenantFoundation(db);
    await _ensureRbacFoundation(db);
    await _ensureBranchTopology(db);
  }

  Future<bool> _tableHasColumn(Database db, String table, String column) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    final want = column.toLowerCase();
    for (final r in rows) {
      final name = r['name'] as String?;
      if (name != null && name.toLowerCase() == want) return true;
    }
    return false;
  }

  Future<void> _insertActivityLogInTxn(
    DatabaseExecutor ex, {
    required String type,
    String? refTable,
    int? refId,
    required String title,
    String? details,
    double? amount,
    int? createdByUserId,
    int tenantId = 1,
  }) async {
    await ex.insert('activity_logs', {
      'type': type,
      'refTable': refTable,
      'refId': refId,
      'title': title,
      'details': details,
      'amount': amount,
      'createdByUserId': createdByUserId,
      'createdAt': DateTime.now().toIso8601String(),
      'tenantId': tenantId,
    });
  }

  Future<void> _ensureLoyaltySchema(Database db) async {
    try {
      if (!await _tableHasColumn(db, 'customers', 'loyaltyPoints')) {
        await db.execute(
          'ALTER TABLE customers ADD COLUMN loyaltyPoints INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureLoyaltySchema#1', e, st);
    }

    try {
      if (!await _tableHasColumn(db, 'invoices', 'customerId')) {
        await db.execute('ALTER TABLE invoices ADD COLUMN customerId INTEGER');
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureLoyaltySchema#2', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'invoices', 'loyaltyDiscount')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyDiscount REAL NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureLoyaltySchema#3', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'invoices', 'loyaltyPointsRedeemed')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyPointsRedeemed INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureLoyaltySchema#4', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'invoices', 'loyaltyPointsEarned')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyPointsEarned INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureLoyaltySchema#5', e, st);
    }
  }

  /// ترحيل لمرة واحدة: منتجات [stockBaseKind]=1 كانت تُخزَّن بالـ **غرام** وتُسعَّر للغرام؛
  /// أصبحت بالـ **كيلوغرام** مع سعر للكيلو. تُحافظ على إجماليات الأسطر والتكاليف.
  Future<void> _migrateWeightStockBaseGramsToKilograms(Database db) async {
    final hasPoItems = await _tableHasColumn(
      db,
      'purchase_order_items',
      'productId',
    );
    await db.transaction((txn) async {
      await txn.execute('''
        UPDATE product_unit_variants
        SET factorToBase = factorToBase / 1000.0
        WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
          AND factorToBase > 0
      ''');
      await txn.execute('''
        UPDATE product_warehouse_stock
        SET qty = qty / 1000.0
        WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
      ''');
      await txn.execute('''
        UPDATE product_batches
        SET qty = qty / 1000.0,
            unitCost = unitCost * 1000.0
        WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
      ''');
      if (hasPoItems) {
        await txn.execute('''
          UPDATE purchase_order_items
          SET orderedQty = orderedQty / 1000.0,
              receivedQty = receivedQty / 1000.0,
              unitPrice = unitPrice * 1000.0,
              total = (orderedQty / 1000.0) * (unitPrice * 1000.0)
          WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
        ''');
      }
      await txn.execute('''
        UPDATE stock_voucher_items
        SET qty = qty / 1000.0,
            unitPrice = unitPrice * 1000.0,
            total = (qty / 1000.0) * (unitPrice * 1000.0),
            stockBefore = stockBefore / 1000.0,
            stockAfter = stockAfter / 1000.0
        WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
      ''');
      await txn.execute('''
        UPDATE invoice_items
        SET quantity = quantity / 1000.0,
            price = price * 1000.0,
            total = (quantity / 1000.0) * (price * 1000.0),
            enteredQty = enteredQty / 1000.0,
            baseQty = baseQty / 1000.0,
            unitCost = unitCost * 1000.0
        WHERE productId IN (SELECT id FROM products WHERE stockBaseKind = 1)
      ''');
      await txn.execute('''
        UPDATE products
        SET qty = qty / 1000.0,
            lowStockThreshold = lowStockThreshold / 1000.0,
            sellPrice = sellPrice * 1000.0,
            minSellPrice = minSellPrice * 1000.0,
            buyPrice = buyPrice * 1000.0
        WHERE stockBaseKind = 1
      ''');
    });
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _createRelationalCore(db);
    }
    if (oldVersion < 3) {
      await _createPriceAndStocktaking(db);
    }
    if (oldVersion < 4) {
      await _migrateProductsExtended(db);
    }
    if (oldVersion < 5) {
      try {
        await db.execute(
          'ALTER TABLE products ADD COLUMN supplierItemCode TEXT',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#1', e, st);
      }
    }
    if (oldVersion < 6) {
      await _migrateCategoriesHierarchy(db);
    }
    if (oldVersion < 7) {
      await _migrateUnitTemplates(db);
    }
    if (oldVersion < 8) {
      try {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN createdByUserName TEXT',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#2', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN discountPercent REAL NOT NULL DEFAULT 0',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#3', e, st);
      }
    }
    if (oldVersion < 9) {
      try {
        await db.execute(
          'ALTER TABLE invoice_items ADD COLUMN productId INTEGER',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#4', e, st);
      }
      await db.execute('''
        CREATE TABLE IF NOT EXISTS cash_ledger(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          transactionType TEXT NOT NULL,
          amount REAL NOT NULL,
          description TEXT,
          invoiceId INTEGER,
          createdAt TEXT NOT NULL,
          FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE SET NULL
        )
      ''');
    }
    if (oldVersion < 10) {
      try {
        await db.execute('ALTER TABLE products ADD COLUMN netWeightGrams REAL');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#5', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE products ADD COLUMN manufacturingDate TEXT',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#6', e, st);
      }
      try {
        await db.execute('ALTER TABLE products ADD COLUMN expiryDate TEXT');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#7', e, st);
      }
    }
    if (oldVersion < 11) {
      try {
        await db.execute(
          'ALTER TABLE installment_plans ADD COLUMN customerId INTEGER',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#8', e, st);
      }
    }
    if (oldVersion < 12) {
      try {
        await db.execute('ALTER TABLE users ADD COLUMN displayName TEXT');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#9', e, st);
      }
      try {
        await db.execute('ALTER TABLE users ADD COLUMN passwordSalt TEXT');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#10', e, st);
      }
      try {
        await db.execute('ALTER TABLE users ADD COLUMN passwordHash TEXT');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#11', e, st);
      }
    }
    if (oldVersion < 13) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS parked_sales (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          title TEXT,
          payload TEXT NOT NULL,
          createdAt TEXT NOT NULL,
          updatedAt TEXT NOT NULL
        )
      ''');
    }
    if (oldVersion < 15) {
      if (!await _tableHasColumn(db, 'invoices', 'isReturned')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN isReturned INTEGER NOT NULL DEFAULT 0',
        );
      }
      if (!await _tableHasColumn(db, 'invoices', 'originalInvoiceId')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN originalInvoiceId INTEGER',
        );
      }
      if (!await _tableHasColumn(db, 'invoices', 'deliveryAddress')) {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN deliveryAddress TEXT',
        );
      }
    }
    if (oldVersion < 16) {
      await _createWorkShiftsTable(db);
    }
    if (oldVersion < 17) {
      try {
        await db.execute('ALTER TABLE invoices ADD COLUMN workShiftId INTEGER');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#12', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE work_shifts ADD COLUMN withdrawnAtClose REAL',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#13', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE work_shifts ADD COLUMN declaredCashInBoxAtClose REAL',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#14', e, st);
      }
    }
    if (oldVersion < 18) {
      try {
        await db.execute('ALTER TABLE customers ADD COLUMN notes TEXT');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#15', e, st);
      }
    }
    if (oldVersion < 19) {
      await _createPrintSettingsTable(db);
    }
    if (oldVersion < 20) {
      try {
        await db.execute(
          'ALTER TABLE customers ADD COLUMN loyaltyPoints INTEGER NOT NULL DEFAULT 0',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#16', e, st);
      }
      try {
        await db.execute('ALTER TABLE invoices ADD COLUMN customerId INTEGER');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#17', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyDiscount REAL NOT NULL DEFAULT 0',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#18', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyPointsRedeemed INTEGER NOT NULL DEFAULT 0',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#19', e, st);
      }
      try {
        await db.execute(
          'ALTER TABLE invoices ADD COLUMN loyaltyPointsEarned INTEGER NOT NULL DEFAULT 0',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#20', e, st);
      }
      await _createLoyaltyTables(db);
    }
    if (oldVersion < 21) {
      await _ensureInstallmentTables(db);
    }
    if (oldVersion < 22) {
      try {
        if (!await _tableHasColumn(db, 'users', 'jobTitle')) {
          await db.execute('ALTER TABLE users ADD COLUMN jobTitle TEXT');
        }
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#21', e, st);
      }
      try {
        if (!await _tableHasColumn(db, 'users', 'shiftAccessPin')) {
          await db.execute(
            "ALTER TABLE users ADD COLUMN shiftAccessPin TEXT NOT NULL DEFAULT ''",
          );
        }
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#22', e, st);
      }
      final users = await db.query('users');
      for (final u in users) {
        final pin = (u['shiftAccessPin'] as String?) ?? '';
        if (pin.isEmpty) {
          await db.update(
            'users',
            {'shiftAccessPin': newRandomShiftAccessPin()},
            where: 'id = ?',
            whereArgs: [u['id']],
          );
        }
      }
    }
    if (oldVersion < 23) {
      try {
        if (!await _tableHasColumn(db, 'cash_ledger', 'workShiftId')) {
          await db.execute(
            'ALTER TABLE cash_ledger ADD COLUMN workShiftId INTEGER',
          );
        }
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#23', e, st);
      }
      try {
        await db.execute('''
          UPDATE cash_ledger
          SET workShiftId = (
            SELECT i.workShiftId FROM invoices i WHERE i.id = cash_ledger.invoiceId
          )
          WHERE invoiceId IS NOT NULL
            AND workShiftId IS NULL
        ''');
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_onUpgrade#24', e, st);
      }
    }
    if (oldVersion < 24) {
      await _createInstallmentSettingsTable(db);
    }
    if (oldVersion < 25) {
      await _createDebtSettingsTable(db);
    }
    if (oldVersion < 26) {
      await _ensureInstallmentFinanceColumns(db);
    }
    if (oldVersion < 27) {
      await _repairInstallmentInvoiceLinkage(db);
    }
    if (oldVersion < 28) {
      await _ensureCustomerDebtPaymentsTable(db);
    }
    if (oldVersion < 29) {
      await _ensureSupplierApTables(db);
    }
    if (oldVersion < 30) {
      await _ensureSupplierBillStockLinkColumns(db);
    }
    if (oldVersion < 31) {
      await _ensureSupplierPayoutReceiptInvoiceColumn(db);
    }
    if (oldVersion < 32) {
      await _ensureMultiTenantFoundation(db);
    }
    if (oldVersion < 33) {
      await _ensureStockVoucherSourceColumns(db);
    }
    if (oldVersion < 34) {
      await _ensureInventoryProductExtendedCols(db);
      await _ensureProductBatchesTable(db);
      await _ensurePurchaseOrdersTables(db);
    }
    if (oldVersion < 35) {
      if (!await _tableHasColumn(db, 'users', 'supabaseUid')) {
        await db.execute('ALTER TABLE users ADD COLUMN supabaseUid TEXT');
      }
    }
    if (oldVersion < 36) {
      if (!await _tableHasColumn(db, 'users', 'phone2')) {
        await db.execute(
          "ALTER TABLE users ADD COLUMN phone2 TEXT NOT NULL DEFAULT ''",
        );
      }
    }
    if (oldVersion < 37) {
      if (!await _tableHasColumn(db, 'work_shifts', 'shiftStaffUserId')) {
        await db.execute(
          'ALTER TABLE work_shifts ADD COLUMN shiftStaffUserId INTEGER REFERENCES users(id)',
        );
      }
    }
    if (oldVersion < 38) {
      if (!await _tableHasColumn(db, 'products', 'expiryAlertDaysBefore')) {
        try {
          await db.execute(
            'ALTER TABLE products ADD COLUMN expiryAlertDaysBefore INTEGER',
          );
        } catch (e, st) {
          DbMigrationSafety.noteIgnored('_onUpgrade#25', e, st);
        }
      }
    }
    if (oldVersion < 39) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS customer_extra_phones (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          customerId INTEGER NOT NULL,
          phone TEXT NOT NULL,
          sortOrder INTEGER NOT NULL DEFAULT 0,
          createdAt TEXT NOT NULL,
          FOREIGN KEY(customerId) REFERENCES customers(id) ON DELETE CASCADE
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_customer_extra_phones_customerId '
        'ON customer_extra_phones(customerId)',
      );
    }
    if (oldVersion < 40) {
      await _migrateWeightStockBaseGramsToKilograms(db);
    }
    if (oldVersion < 41) {
      if (!await _tableHasColumn(db, 'products', 'imageUrl')) {
        try {
          await db.execute('ALTER TABLE products ADD COLUMN imageUrl TEXT');
        } catch (e, st) {
          DbMigrationSafety.noteIgnored('_onUpgrade#26', e, st);
        }
      }
    }
    if (oldVersion < 42) {
      await _ensureOilChangeServicesTable(db);
    }
    if (oldVersion < 43) {
      await _ensureOilVolumeStockPhase1Schema(db);
    }
    if (oldVersion < 44) {
      await _ensureOilChangeStockLinkColumns(db);
    }
    if (oldVersion < 45) {
      await _ensureOilChangeHydraulicCatalogTable(db);
      await _ensureOilChangeFilterCatalogTable(db);
      await _ensureServiceOrdersOilChangeFilterColumns(db);
    }
    if (oldVersion < 46) {
      await _ensureServiceOrdersOilChangeFilterColumns(db);
      await _migrateServiceOrdersAllowSuspendedStatus(db);
    }
    if (oldVersion < 47) {
      await ensureBusinessAuditEventsTable(db);
    }
    if (oldVersion < 48) {
      await ensureOwnerDashboardQueryIndexes(db);
    }
    if (oldVersion < 49) {
      await ensurePharmacyCatalogTables(db);
    }
    if (oldVersion < 50) {
      await ensureRestaurantTables(db);
    }
    if (oldVersion < 51) {
      await _ensureServiceOrdersOilChangeFilterColumns(db);
    }
    if (oldVersion < 52) {
      await _ensureCustomerDebtExceptionColumns(db);
    }
    if (oldVersion < 53) {
      await _ensureServiceOrdersOdometerUnit(db);
    }
    if (oldVersion < 54) {
      await _ensureServiceOrdersCardWash(db);
    }
    await _ensureRbacFoundation(db);
    await _ensureBranchTopology(db);
  }

  // ── Schema helpers (ensure/create) ────────────────────────────────────────

  Future<void> _ensureStockVoucherSourceColumns(Database db) async {
    if (!await _tableHasColumn(db, 'stock_vouchers', 'sourceType')) {
      await db.execute(
        "ALTER TABLE stock_vouchers ADD COLUMN sourceType TEXT NOT NULL DEFAULT 'manual'",
      );
    }
    if (!await _tableHasColumn(db, 'stock_vouchers', 'sourceName')) {
      await db.execute('ALTER TABLE stock_vouchers ADD COLUMN sourceName TEXT');
    }
    if (!await _tableHasColumn(db, 'stock_vouchers', 'sourceRefId')) {
      await db.execute(
        'ALTER TABLE stock_vouchers ADD COLUMN sourceRefId INTEGER',
      );
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stock_vouchers_sourceType ON stock_vouchers(sourceType)',
    );
  }

  /// جداول أوامر الشراء (Purchase Orders).
  Future<void> _ensurePurchaseOrdersTables(Database db) async {
    // رأس أمر الشراء
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_orders (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId      INTEGER NOT NULL DEFAULT 1,
        poNumber      TEXT NOT NULL,
        supplierId    INTEGER,
        supplierName  TEXT,
        status        TEXT NOT NULL DEFAULT 'draft',
        orderDate     TEXT NOT NULL,
        expectedDate  TEXT,
        notes         TEXT,
        totalAmount   REAL NOT NULL DEFAULT 0,
        receivedAmount REAL NOT NULL DEFAULT 0,
        createdByUserName TEXT,
        createdAt     TEXT NOT NULL,
        updatedAt     TEXT NOT NULL,
        FOREIGN KEY(supplierId) REFERENCES suppliers(id) ON DELETE SET NULL
      )
    ''');
    // بنود أمر الشراء
    await db.execute('''
      CREATE TABLE IF NOT EXISTS purchase_order_items (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId        INTEGER NOT NULL DEFAULT 1,
        poId            INTEGER NOT NULL,
        productId       INTEGER,
        productName     TEXT NOT NULL,
        orderedQty      REAL NOT NULL DEFAULT 0,
        receivedQty     REAL NOT NULL DEFAULT 0,
        unitPrice       REAL NOT NULL DEFAULT 0,
        total           REAL NOT NULL DEFAULT 0,
        FOREIGN KEY(poId)       REFERENCES purchase_orders(id) ON DELETE CASCADE,
        FOREIGN KEY(productId)  REFERENCES products(id) ON DELETE SET NULL
      )
    ''');
    // سجلات استلام البضاعة مقابل PO
    await db.execute('''
      CREATE TABLE IF NOT EXISTS po_receipts (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId        INTEGER NOT NULL DEFAULT 1,
        poId            INTEGER NOT NULL,
        stockVoucherId  INTEGER,
        receivedAt      TEXT NOT NULL,
        note            TEXT,
        createdByUserName TEXT,
        FOREIGN KEY(poId)           REFERENCES purchase_orders(id) ON DELETE CASCADE,
        FOREIGN KEY(stockVoucherId) REFERENCES stock_vouchers(id) ON DELETE SET NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_po_supplier   ON purchase_orders(supplierId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_po_status     ON purchase_orders(status)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_po_items_po   ON purchase_order_items(poId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_po_receipts   ON po_receipts(poId)',
    );
  }

  /// حقول إضافية لبطاقة المنتج: الرتبة/الدرجة (grade)، رقم الدفعة (batchNumber).
  Future<void> _ensureInventoryProductExtendedCols(Database db) async {
    final cols = <String, String>{
      'grade': 'TEXT',
      'batchNumber': 'TEXT',
      'expiryAlertDaysBefore': 'INTEGER',
      'imageUrl': 'TEXT',
      // نسبة الربح على الشراء لكل صنف (1-أ). فارغ = لا نسبة محفوظة.
      'markupPercent': 'REAL',
    };
    for (final e in cols.entries) {
      if (!await _tableHasColumn(db, 'products', e.key)) {
        try {
          await db.execute(
            'ALTER TABLE products ADD COLUMN ${e.key} ${e.value}',
          );
        } catch (e, st) {
          DbMigrationSafety.noteIgnored('_ensureInventoryProductExtendedCols#1', e, st);
        }
      }
    }
  }

  /// جدول الدفعات لكل منتج: يسجّل كل دفعة وارد مع تاريخ الانتهاء والكمية.
  Future<void> _ensureProductBatchesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_batches (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId        INTEGER NOT NULL DEFAULT 1,
        productId       INTEGER NOT NULL,
        warehouseId     INTEGER,
        batchNumber     TEXT NOT NULL,
        manufacturingDate TEXT,
        expiryDate      TEXT,
        qty             REAL NOT NULL DEFAULT 0,
        unitCost        REAL NOT NULL DEFAULT 0,
        stockVoucherId  INTEGER,
        note            TEXT,
        createdAt       TEXT NOT NULL,
        FOREIGN KEY(productId)      REFERENCES products(id)   ON DELETE CASCADE,
        FOREIGN KEY(warehouseId)    REFERENCES warehouses(id) ON DELETE SET NULL,
        FOREIGN KEY(stockVoucherId) REFERENCES stock_vouchers(id) ON DELETE SET NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_product_batches_product  ON product_batches(productId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_product_batches_expiry   ON product_batches(expiryDate)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_product_batches_tenant   ON product_batches(tenantId)',
    );
  }

  Future<void> _ensureRbacFoundation(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS role_permissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        roleKey TEXT NOT NULL,
        permissionKey TEXT NOT NULL,
        isAllowed INTEGER NOT NULL DEFAULT 1,
        updatedAt TEXT NOT NULL,
        UNIQUE(tenantId, roleKey, permissionKey)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_permissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        userId INTEGER NOT NULL,
        permissionKey TEXT NOT NULL,
        isAllowed INTEGER NOT NULL DEFAULT 1,
        updatedAt TEXT NOT NULL,
        UNIQUE(tenantId, userId, permissionKey),
        FOREIGN KEY(userId) REFERENCES users(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_role_permissions_lookup ON role_permissions(tenantId, roleKey)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_permissions_lookup ON user_permissions(tenantId, userId)',
    );
  }

  Future<void> _ensureBranchTopology(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS branches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        code TEXT NOT NULL,
        name TEXT NOT NULL,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL,
        UNIQUE(tenantId, code)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_branches_tenant ON branches(tenantId)',
    );
    if (!await _tableHasColumn(db, 'warehouses', 'branchId')) {
      await db.execute('ALTER TABLE warehouses ADD COLUMN branchId INTEGER');
    }
    final nowIso = DateTime.now().toIso8601String();
    await db.insert('branches', {
      'tenantId': 1,
      'code': 'main',
      'name': 'الفرع الرئيسي',
      'isActive': 1,
      'createdAt': nowIso,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    // warehouses.tenantId may not exist yet on new installs (added by _ensureMultiTenantFoundation).
    // Fall back to assigning the first branch to all warehouses without branchId.
    try {
      await db.execute('''
        UPDATE warehouses
        SET branchId = (
          SELECT id FROM branches b
          WHERE b.tenantId = warehouses.tenantId
          ORDER BY b.id ASC
          LIMIT 1
        )
        WHERE branchId IS NULL
      ''');
    } catch (_) {
      // tenantId column not yet present — assign first branch to all warehouses
      await db.execute('''
        UPDATE warehouses
        SET branchId = (SELECT id FROM branches ORDER BY id ASC LIMIT 1)
        WHERE branchId IS NULL
      ''');
    }
  }

  Future<void> _ensureMultiTenantFoundation(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS tenants (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');
    await db.insert('tenants', {
      'id': 1,
      'code': 'default',
      'name': 'Default Tenant',
      'isActive': 1,
      'createdAt': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);

    Future<void> ensureTenantColumn(
      String table, {
      String column = 'tenantId',
    }) async {
      if (!await _tableExists(db, table)) return;
      if (!await _tableHasColumn(db, table, column)) {
        await db.execute(
          'ALTER TABLE $table ADD COLUMN $column INTEGER NOT NULL DEFAULT 1',
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_${table}_$column ON $table($column)',
      );
    }

    await ensureTenantColumn('categories');
    await ensureTenantColumn('brands');
    await ensureTenantColumn('products');
    await ensureTenantColumn('warehouses');
    await ensureTenantColumn('product_warehouse_stock');
    await ensureTenantColumn('stock_vouchers');
    await ensureTenantColumn('stock_voucher_items');
    await ensureTenantColumn('price_lists');
    await ensureTenantColumn('price_list_items');
    await ensureTenantColumn('stocktaking_sessions');
    await ensureTenantColumn('stocktaking_items');
    await ensureTenantColumn('suppliers');
    await ensureTenantColumn('supplier_bills');
    await ensureTenantColumn('supplier_payouts');
    await ensureTenantColumn('customers');
    await ensureTenantColumn('invoices');
    await ensureTenantColumn('invoice_items');
    await ensureTenantColumn('installment_plans');
    await ensureTenantColumn('cash_ledger');
    await ensureTenantColumn('activity_logs');
    // Step 5 (tenant isolation in db_debts): customer_debt_payments was the
    // last financial table without tenantId. Idempotent ALTER + index keep
    // existing single-tenant installs (DEFAULT 1) safe.
    await ensureTenantColumn('customer_debt_payments');

    // Step 10 (soft-delete foundation): every read across db_debts, db_cash,
    // db_shifts, db_suppliers, and reports_repository now filters by
    // `deleted_at IS NULL`, so the column must exist on the five core
    // financial tables before any of those reads run. SQLite has no
    // `ADD COLUMN IF NOT EXISTS`, so we probe with PRAGMA via _tableHasColumn
    // and ALTER only when missing — this is safe to call on every boot.
    await _ensureSoftDeleteColumn(db, 'invoices');
    await _ensureSoftDeleteColumn(db, 'invoice_items');
    await _ensureSoftDeleteColumn(db, 'cash_ledger');
    await _ensureSoftDeleteColumn(db, 'work_shifts');
    // expenses uses its own ensureExpensesSchema migration, so the column
    // is added there during its first read; we mirror it here too so the
    // schema is consistent regardless of which call site warms the DB first.
    if (await _tableExists(db, 'expenses')) {
      await _ensureSoftDeleteColumn(db, 'expenses');
    }
  }

  /// Idempotently adds a `deleted_at TEXT` column to [table] and a partial
  /// index so soft-delete reads (`WHERE deleted_at IS NULL`) stay cheap.
  /// Logs and swallows any ALTER error so a constrained schema (e.g. a
  /// table that doesn't exist on this install) cannot brick startup.
  Future<void> _ensureSoftDeleteColumn(Database db, String table) async {
    if (!await _tableHasColumn(db, table, 'deleted_at')) {
      try {
        await db.execute('ALTER TABLE $table ADD COLUMN deleted_at TEXT');
      } catch (e, st) {
        if (kDebugMode) {
          AppLogger.error(
            'DatabaseHelper',
            '_ensureSoftDeleteColumn ALTER $table ADD deleted_at failed',
            e,
            st,
          );
        }
        return;
      }
    }
    try {
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_${table}_deleted_at ON $table(deleted_at)',
      );
    } catch (e, st) {
      if (kDebugMode) {
        AppLogger.error(
          'DatabaseHelper',
          '_ensureSoftDeleteColumn CREATE INDEX idx_${table}_deleted_at failed',
          e,
          st,
        );
      }
    }
  }

  Future<bool> _tableExists(Database db, String name) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name = ? LIMIT 1",
      [name],
    );
    return rows.isNotEmpty;
  }

  /// تنظيف وربط ذكي بين [invoices] و [installment_plans].
  Future<void> _repairInstallmentInvoiceLinkage(Database db) async {
    try {
      await db.execute('''
        DELETE FROM installment_plans
        WHERE invoiceId IS NOT NULL
          AND invoiceId NOT IN (SELECT id FROM invoices)
      ''');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_repairInstallmentInvoiceLinkage#1', e, st);
    }
    try {
      final dupInvoices = await db.rawQuery('''
        SELECT invoiceId FROM installment_plans
        WHERE invoiceId IS NOT NULL
        GROUP BY invoiceId
        HAVING COUNT(*) > 1
      ''');
      for (final row in dupInvoices) {
        final invId = row['invoiceId'] as int;
        final plans = await db.query(
          'installment_plans',
          where: 'invoiceId = ?',
          whereArgs: [invId],
          orderBy: 'id ASC',
        );
        if (plans.length < 2) continue;
        var keepId = plans.last['id'] as int;
        var bestPaid = -1;
        for (final p in plans) {
          final pid = p['id'] as int;
          final paid =
              Sqflite.firstIntValue(
                await db.rawQuery(
                  'SELECT COUNT(*) FROM installments WHERE planId = ? AND paid = 1',
                  [pid],
                ),
              ) ??
              0;
          if (paid > bestPaid) {
            bestPaid = paid;
            keepId = pid;
          }
        }
        for (final p in plans) {
          final pid = p['id'] as int;
          if (pid != keepId) {
            await db.delete(
              'installment_plans',
              where: 'id = ?',
              whereArgs: [pid],
            );
          }
        }
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_repairInstallmentInvoiceLinkage#2', e, st);
    }
    try {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS ux_installment_plans_invoiceId ON installment_plans(invoiceId)',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_repairInstallmentInvoiceLinkage#3', e, st);
    }
  }

  /// أعمدة فائدة التقسيط على الفاتورة وعلى خطة التقسيط (ترقية 26+).
  Future<void> _ensureInstallmentFinanceColumns(Database db) async {
    final invCols = <String, String>{
      'installmentInterestPct': 'REAL NOT NULL DEFAULT 0',
      'installmentPlannedMonths': 'INTEGER NOT NULL DEFAULT 0',
      'installmentFinancedAmount': 'REAL NOT NULL DEFAULT 0',
      'installmentInterestAmount': 'REAL NOT NULL DEFAULT 0',
      'installmentTotalWithInterest': 'REAL NOT NULL DEFAULT 0',
      'installmentSuggestedMonthly': 'REAL NOT NULL DEFAULT 0',
    };
    for (final e in invCols.entries) {
      if (!await _tableHasColumn(db, 'invoices', e.key)) {
        await db.execute('ALTER TABLE invoices ADD COLUMN ${e.key} ${e.value}');
      }
    }
    final planCols = <String, String>{
      'interestPct': 'REAL NOT NULL DEFAULT 0',
      'interestAmount': 'REAL NOT NULL DEFAULT 0',
      'financedAtSale': 'REAL NOT NULL DEFAULT 0',
      'totalWithInterest': 'REAL NOT NULL DEFAULT 0',
      'plannedMonths': 'INTEGER NOT NULL DEFAULT 0',
      'suggestedMonthly': 'REAL NOT NULL DEFAULT 0',
    };
    for (final e in planCols.entries) {
      if (!await _tableHasColumn(db, 'installment_plans', e.key)) {
        await db.execute(
          'ALTER TABLE installment_plans ADD COLUMN ${e.key} ${e.value}',
        );
      }
    }
  }

  // PR-4: actor/shift columns حرجة لتدقيق العمليات المالية.
  Future<void> _ensureInvoiceActorShiftColumns(Database db) async {
    const cols = <String, String>{
      'actorUserId': 'INTEGER',
      'shiftOwnerUserId': 'INTEGER',
    };
    for (final e in cols.entries) {
      if (await _tableHasColumn(db, 'invoices', e.key)) continue;
      await DbMigrationSafety.runIdempotent(
        'add invoices.${e.key}',
        () => db.execute('ALTER TABLE invoices ADD COLUMN ${e.key} ${e.value}'),
      );
    }
  }

  Future<void> _ensureCashLedgerActorShiftColumns(Database db) async {
    const cols = <String, String>{
      'actorUserId': 'INTEGER',
      'shiftOwnerUserId': 'INTEGER',
    };
    for (final e in cols.entries) {
      if (await _tableHasColumn(db, 'cash_ledger', e.key)) continue;
      await DbMigrationSafety.runIdempotent(
        'add cash_ledger.${e.key}',
        () => db.execute(
          'ALTER TABLE cash_ledger ADD COLUMN ${e.key} ${e.value}',
        ),
      );
    }
  }

  Future<void> _createInstallmentSettingsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS installment_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM installment_settings WHERE id = 1',
    );
    final n = rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
    if (n == 0) {
      await db.insert('installment_settings', {
        'id': 1,
        'payload': InstallmentSettingsData.defaults().toJsonString(),
        // وقت قديم عمداً: الصف الافتراضي لا يغلب أي حفظ حقيقي عند دمج المزامنة.
        'updatedAt': kSettingsDefaultRowStamp,
      });
    }
  }

  Future<void> _ensureInstallmentSettingsTable(Database db) async {
    await _createInstallmentSettingsTable(db);
  }

  Future<void> _createDebtSettingsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS debt_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM debt_settings WHERE id = 1',
    );
    final n = rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
    if (n == 0) {
      await db.insert('debt_settings', {
        'id': 1,
        'payload': DebtSettingsData.defaults().toJsonString(),
        // وقت قديم عمداً: الصف الافتراضي لا يغلب أي حفظ حقيقي عند دمج المزامنة.
        'updatedAt': kSettingsDefaultRowStamp,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  }

  Future<void> _ensureDebtSettingsTable(Database db) async {
    await _createDebtSettingsTable(db);
  }

  Future<void> _ensureCustomerDebtPaymentsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_debt_payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        customer_global_id TEXT,
        customerId INTEGER,
        customerNameSnapshot TEXT NOT NULL,
        amount REAL NOT NULL,
        debtBefore REAL NOT NULL,
        debtAfter REAL NOT NULL,
        createdAt TEXT NOT NULL,
        updatedAt TEXT,
        createdByUserName TEXT,
        note TEXT,
        tenantId INTEGER NOT NULL DEFAULT 1
      )
    ''');
    // تثبيت قديم: الجدول وُجد بدون أعمدة المزامنة — أضفها بأمان.
    Future<void> addCol(String name, String type) async {
      if (await _tableHasColumn(db, 'customer_debt_payments', name)) return;
      try {
        await db.execute(
          'ALTER TABLE customer_debt_payments ADD COLUMN $name $type',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureCustomerDebtPaymentsTable#1', e, st);
      }
    }

    await addCol('global_id', 'TEXT');
    await addCol('customer_global_id', 'TEXT');
    await addCol('updatedAt', 'TEXT');
    await addCol('tenantId', 'INTEGER NOT NULL DEFAULT 1');
    // المرحلة 5 — الشريحة 3: توزيع الدفعة على الفواتير (JSON) وحالة الإلغاء.
    await addCol('allocationsJson', 'TEXT');
    await addCol('receipt_invoice_global_id', 'TEXT');
    await addCol('voidedAt', 'TEXT');
    await addCol('voidedByUserName', 'TEXT');
    await addCol('voidReason', 'TEXT');
    try {
      await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS ux_customer_debt_payments_global_id '
        'ON customer_debt_payments(global_id) WHERE global_id IS NOT NULL',
      );
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_ensureCustomerDebtPaymentsTable#2', e, st);
    }
  }

  /// موردون + وصولاتهم (ذمم دائنة AP) + دفعات للمورد.
  Future<void> _ensureSupplierApTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS suppliers(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        name TEXT NOT NULL,
        phone TEXT,
        notes TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL,
        updatedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_bills(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        supplierId INTEGER NOT NULL,
        theirReference TEXT,
        theirBillDate TEXT,
        amount REAL NOT NULL,
        note TEXT,
        imagePath TEXT,
        createdAt TEXT NOT NULL,
        createdByUserName TEXT,
        FOREIGN KEY(supplierId) REFERENCES suppliers(id) ON DELETE CASCADE
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS supplier_payouts(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        supplierId INTEGER NOT NULL,
        amount REAL NOT NULL,
        note TEXT,
        createdAt TEXT NOT NULL,
        createdByUserName TEXT,
        affectsCash INTEGER NOT NULL DEFAULT 1,
        receiptInvoiceId INTEGER,
        FOREIGN KEY(supplierId) REFERENCES suppliers(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS ix_supplier_bills_supplierId ON supplier_bills(supplierId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS ix_supplier_payouts_supplierId ON supplier_payouts(supplierId)',
    );
    await _ensureSupplierPayoutReceiptInvoiceColumn(db);
    // المرحلة 5 — الشريحة 3: الدفعة المعكوسة تبقى ظاهرة «ملغاة».
    for (final col in const ['voidedAt', 'voidedByUserName', 'voidReason']) {
      if (!await _tableHasColumn(db, 'supplier_payouts', col)) {
        try {
          await db.execute('ALTER TABLE supplier_payouts ADD COLUMN $col TEXT');
        } catch (_) {}
      }
    }
  }

  Future<void> _ensureSupplierPayoutReceiptInvoiceColumn(Database db) async {
    if (!await _tableHasColumn(db, 'supplier_payouts', 'receiptInvoiceId')) {
      try {
        await db.execute(
          'ALTER TABLE supplier_payouts ADD COLUMN receiptInvoiceId INTEGER',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureSupplierPayoutReceiptInvoiceColumn#1', e, st);
      }
    }
  }

  Future<void> _ensureSupplierBillStockLinkColumns(Database db) async {
    // المرحلة 5 — الشريحة 4: «يُدفع قبل» اختياري على الوصل (تاريخ yyyy-MM-dd).
    if (!await _tableHasColumn(db, 'supplier_bills', 'dueDate')) {
      try {
        await db.execute('ALTER TABLE supplier_bills ADD COLUMN dueDate TEXT');
      } catch (_) {}
    }
    if (!await _tableHasColumn(db, 'supplier_bills', 'linkedStockVoucherId')) {
      try {
        await db.execute(
          'ALTER TABLE supplier_bills ADD COLUMN linkedStockVoucherId INTEGER',
        );
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_ensureSupplierBillStockLinkColumns#1', e, st);
      }
    }
  }

  Future<void> _createPrintSettingsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS print_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM print_settings WHERE id = 1',
    );
    final n = rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
    if (n == 0) {
      await db.insert('print_settings', {
        'id': 1,
        'payload':
            '{"paperFormat":"thermal80","receiptShowBarcode":true,"receiptShowQr":true,"receiptShowBuyerAddressQr":false,"storeTitleLine":"","footerExtra":""}',
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }
  }

  /// إعدادات الولاء + سجل النقاط.
  Future<void> _createLoyaltyTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS loyalty_settings (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        payload TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS loyalty_ledger (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customerId INTEGER NOT NULL,
        invoiceId INTEGER,
        kind TEXT NOT NULL,
        points INTEGER NOT NULL,
        balanceAfter INTEGER NOT NULL,
        note TEXT,
        createdAt TEXT NOT NULL,
        FOREIGN KEY(customerId) REFERENCES customers(id) ON DELETE CASCADE,
        FOREIGN KEY(invoiceId) REFERENCES invoices(id) ON DELETE SET NULL
      )
    ''');
    try {
      if (!await _tableHasColumn(db, 'loyalty_ledger', 'points')) {
        await db.execute(
          'ALTER TABLE loyalty_ledger ADD COLUMN points INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_createLoyaltyTables#1', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'loyalty_ledger', 'balanceAfter')) {
        await db.execute(
          'ALTER TABLE loyalty_ledger ADD COLUMN balanceAfter INTEGER NOT NULL DEFAULT 0',
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_createLoyaltyTables#2', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'loyalty_ledger', 'kind')) {
        await db.execute(
          "ALTER TABLE loyalty_ledger ADD COLUMN kind TEXT NOT NULL DEFAULT 'earn'",
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_createLoyaltyTables#3', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'loyalty_ledger', 'createdAt')) {
        await db.execute(
          "ALTER TABLE loyalty_ledger ADD COLUMN createdAt TEXT NOT NULL DEFAULT ''",
        );
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_createLoyaltyTables#4', e, st);
    }
    try {
      if (!await _tableHasColumn(db, 'loyalty_ledger', 'note')) {
        await db.execute('ALTER TABLE loyalty_ledger ADD COLUMN note TEXT');
      }
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_createLoyaltyTables#5', e, st);
    }
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_loyalty_ledger_customer ON loyalty_ledger(customerId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_loyalty_ledger_created ON loyalty_ledger(createdAt)',
    );
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM loyalty_settings WHERE id = 1',
    );
    final n = rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
    if (n == 0) {
      await db.insert('loyalty_settings', {
        'id': 1,
        'payload': LoyaltySettingsData.defaults().toJsonString(),
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }
  }

  /// جلسات العمل (فتح / إغلاق وردية) مع ربط الصندوق.
  Future<void> _createWorkShiftsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS work_shifts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sessionUserId INTEGER NOT NULL,
        shiftStaffUserId INTEGER,
        openedAt TEXT NOT NULL,
        closedAt TEXT,
        systemBalanceAtOpen REAL NOT NULL,
        declaredPhysicalCash REAL NOT NULL,
        addedCashAtOpen REAL NOT NULL DEFAULT 0,
        shiftStaffName TEXT NOT NULL,
        shiftStaffPin TEXT NOT NULL,
        declaredClosingCash REAL,
        systemBalanceAtClose REAL,
        withdrawnAtClose REAL,
        declaredCashInBoxAtClose REAL,
        FOREIGN KEY(sessionUserId) REFERENCES users(id),
        FOREIGN KEY(shiftStaffUserId) REFERENCES users(id)
      )
    ''');
  }

  Future<void> _migrateUnitTemplates(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS unit_templates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        baseUnitName TEXT NOT NULL,
        baseUnitSymbol TEXT NOT NULL,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS unit_template_conversions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        templateId INTEGER NOT NULL,
        sortOrder INTEGER NOT NULL DEFAULT 0,
        unitName TEXT NOT NULL,
        unitSymbol TEXT NOT NULL,
        factorToBase REAL NOT NULL,
        FOREIGN KEY(templateId) REFERENCES unit_templates(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_unit_conv_template ON unit_template_conversions(templateId)',
    );
  }

  Future<void> _migrateCategoriesHierarchy(Database db) async {
    try {
      await db.execute('ALTER TABLE categories ADD COLUMN parentId INTEGER');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_migrateCategoriesHierarchy#1', e, st);
    }
    try {
      await db.execute('ALTER TABLE categories ADD COLUMN description TEXT');
    } catch (e, st) {
      DbMigrationSafety.noteIgnored('_migrateCategoriesHierarchy#2', e, st);
    }
  }

  /// حقول إضافية للمنتج (وصف، صورة، ضريبة، saleUnit قديم اختياري، ملاحظات، وسوم، إلخ).
  Future<void> _migrateProductsExtended(Database db) async {
    Future<void> addCol(String sql) async {
      try {
        await db.execute(sql);
      } catch (e, st) {
        DbMigrationSafety.noteIgnored('_migrateProductsExtended#1', e, st);
      }
    }

    await addCol('ALTER TABLE products ADD COLUMN description TEXT');
    await addCol('ALTER TABLE products ADD COLUMN imagePath TEXT');
    await addCol('ALTER TABLE products ADD COLUMN internalNotes TEXT');
    await addCol('ALTER TABLE products ADD COLUMN tags TEXT');
    await addCol('ALTER TABLE products ADD COLUMN saleUnit TEXT');
    await addCol('ALTER TABLE products ADD COLUMN supplierName TEXT');
    await addCol(
      'ALTER TABLE products ADD COLUMN taxPercent REAL NOT NULL DEFAULT 0',
    );
    await addCol(
      'ALTER TABLE products ADD COLUMN discountPercent REAL NOT NULL DEFAULT 0',
    );
    await addCol(
      'ALTER TABLE products ADD COLUMN discountAmount REAL NOT NULL DEFAULT 0',
    );
    await addCol('ALTER TABLE products ADD COLUMN buyConversionLabel TEXT');
    await addCol(
      'ALTER TABLE products ADD COLUMN trackInventory INTEGER NOT NULL DEFAULT 1',
    );
    await addCol(
      'ALTER TABLE products ADD COLUMN allowNegativeStock INTEGER NOT NULL DEFAULT 0',
    );
  }

  /// Core relational schema.
  Future<void> _createRelationalCore(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        username TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'staff',
        email TEXT,
        phone TEXT,
        phone2 TEXT NOT NULL DEFAULT '',
        displayName TEXT,
        jobTitle TEXT,
        shiftAccessPin TEXT NOT NULL DEFAULT '',
        passwordSalt TEXT,
        passwordHash TEXT,
        supabaseUid TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL,
        updatedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS user_profiles (
        id INTEGER PRIMARY KEY,
        global_id TEXT,
        username TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'staff',
        email TEXT,
        phone TEXT,
        phone2 TEXT NOT NULL DEFAULT '',
        displayName TEXT,
        jobTitle TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        pinHash TEXT,
        pinSalt TEXT,
        createdAt TEXT NOT NULL,
        updatedAt TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_profiles_active ON user_profiles(isActive)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_user_profiles_username ON user_profiles(username)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS customers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        global_id TEXT,
        tenantId INTEGER NOT NULL DEFAULT 1,
        name TEXT NOT NULL,
        phone TEXT,
        email TEXT,
        address TEXT,
        notes TEXT,
        balance REAL NOT NULL DEFAULT 0,
        loyaltyPoints INTEGER NOT NULL DEFAULT 0,
        priceListId INTEGER,
        createdAt TEXT NOT NULL,
        updatedAt TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS customer_extra_phones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        customerId INTEGER NOT NULL,
        phone TEXT NOT NULL,
        sortOrder INTEGER NOT NULL DEFAULT 0,
        createdAt TEXT NOT NULL,
        FOREIGN KEY(customerId) REFERENCES customers(id) ON DELETE CASCADE
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_customer_extra_phones_customerId '
      'ON customer_extra_phones(customerId)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS categories (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        code TEXT,
        parentId INTEGER,
        description TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL,
        FOREIGN KEY(parentId) REFERENCES categories(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS brands (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        code TEXT,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS products (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        barcode TEXT UNIQUE,
        productCode TEXT,
        categoryId INTEGER,
        brandId INTEGER,
        buyPrice REAL NOT NULL DEFAULT 0,
        sellPrice REAL NOT NULL DEFAULT 0,
        minSellPrice REAL NOT NULL DEFAULT 0,
        qty REAL NOT NULL DEFAULT 0,
        lowStockThreshold REAL NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'instock',
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL,
        updatedAt TEXT,
        description TEXT,
        imagePath TEXT,
        imageUrl TEXT,
        internalNotes TEXT,
        tags TEXT,
        saleUnit TEXT,
        supplierName TEXT,
        taxPercent REAL NOT NULL DEFAULT 0,
        discountPercent REAL NOT NULL DEFAULT 0,
        discountAmount REAL NOT NULL DEFAULT 0,
        buyConversionLabel TEXT,
        trackInventory INTEGER NOT NULL DEFAULT 1,
        allowNegativeStock INTEGER NOT NULL DEFAULT 0,
        supplierItemCode TEXT,
        netWeightGrams REAL,
        manufacturingDate TEXT,
        expiryDate TEXT,
        grade TEXT,
        batchNumber TEXT,
        expiryAlertDaysBefore INTEGER,
        FOREIGN KEY(categoryId) REFERENCES categories(id) ON DELETE SET NULL,
        FOREIGN KEY(brandId) REFERENCES brands(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS warehouses (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        code TEXT,
        location TEXT,
        isDefault INTEGER NOT NULL DEFAULT 0,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS product_warehouse_stock (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        productId INTEGER NOT NULL,
        warehouseId INTEGER NOT NULL,
        qty REAL NOT NULL DEFAULT 0,
        updatedAt TEXT NOT NULL,
        UNIQUE(productId, warehouseId),
        FOREIGN KEY(productId) REFERENCES products(id) ON DELETE CASCADE,
        FOREIGN KEY(warehouseId) REFERENCES warehouses(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_vouchers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        voucherNo TEXT NOT NULL UNIQUE,
        voucherType TEXT NOT NULL,
        voucherDate TEXT NOT NULL,
        warehouseFromId INTEGER,
        warehouseToId INTEGER,
        referenceNo TEXT,
        notes TEXT,
        supplierName TEXT,
        sourceType TEXT NOT NULL DEFAULT 'manual',
        sourceName TEXT,
        sourceRefId INTEGER,
        createdByUserId INTEGER,
        createdAt TEXT NOT NULL,
        FOREIGN KEY(warehouseFromId) REFERENCES warehouses(id) ON DELETE SET NULL,
        FOREIGN KEY(warehouseToId) REFERENCES warehouses(id) ON DELETE SET NULL,
        FOREIGN KEY(createdByUserId) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stock_voucher_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        voucherId INTEGER NOT NULL,
        productId INTEGER NOT NULL,
        qty REAL NOT NULL,
        unitPrice REAL NOT NULL DEFAULT 0,
        total REAL NOT NULL DEFAULT 0,
        stockBefore REAL NOT NULL DEFAULT 0,
        stockAfter REAL NOT NULL DEFAULT 0,
        FOREIGN KEY(voucherId) REFERENCES stock_vouchers(id) ON DELETE CASCADE,
        FOREIGN KEY(productId) REFERENCES products(id) ON DELETE RESTRICT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT,
        updatedAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS activity_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        refTable TEXT,
        refId INTEGER,
        title TEXT NOT NULL,
        details TEXT,
        amount REAL,
        createdByUserId INTEGER,
        createdAt TEXT NOT NULL,
        FOREIGN KEY(createdByUserId) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS unit_templates (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        baseUnitName TEXT NOT NULL,
        baseUnitSymbol TEXT NOT NULL,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS unit_template_conversions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        templateId INTEGER NOT NULL,
        sortOrder INTEGER NOT NULL DEFAULT 0,
        unitName TEXT NOT NULL,
        unitSymbol TEXT NOT NULL,
        factorToBase REAL NOT NULL,
        FOREIGN KEY(templateId) REFERENCES unit_templates(id) ON DELETE CASCADE
      )
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_unit_conv_template ON unit_template_conversions(templateId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_products_name ON products(name)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_products_barcode ON products(barcode)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_products_code ON products(productCode)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_products_status ON products(status)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_products_createdAt ON products(createdAt)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoice_items_invoiceId ON invoice_items(invoiceId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoice_items_productId ON invoice_items(productId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_date ON invoices(date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_returned_date ON invoices(isReturned, date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_type_date ON invoices(type, date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_customerId ON invoices(customerId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_shift ON invoices(workShiftId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_type_returned ON invoices(type, isReturned)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_invoices_shift_type_returned ON invoices(workShiftId, type, isReturned)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stock_voucher_items_voucherId ON stock_voucher_items(voucherId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cash_ledger_createdAt ON cash_ledger(createdAt)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cash_ledger_workShift_createdAt ON cash_ledger(workShiftId, createdAt)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_cash_ledger_invoice_type ON cash_ledger(invoiceId, transactionType)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_customers_balance ON customers(balance)',
    );
    // Customers list/search speed-ups (large datasets).
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_customers_name_nocase ON customers(name COLLATE NOCASE)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_customers_createdAt ON customers(createdAt)',
    );
    // Finance badges batch counts: speed up grouping by customerId.
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_installment_plans_customerId ON installment_plans(customerId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_activity_logs_createdAt ON activity_logs(createdAt)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_activity_logs_type_createdAt ON activity_logs(type, createdAt)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_activity_logs_ref ON activity_logs(refTable, refId)',
    );
  }

  Future<void> _createPriceAndStocktaking(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS price_lists (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        description TEXT,
        isDefault INTEGER NOT NULL DEFAULT 0,
        isActive INTEGER NOT NULL DEFAULT 1,
        createdAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS price_list_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        priceListId INTEGER NOT NULL,
        productId INTEGER NOT NULL,
        price REAL NOT NULL DEFAULT 0,
        minQty REAL NOT NULL DEFAULT 1,
        isActive INTEGER NOT NULL DEFAULT 1,
        UNIQUE(priceListId, productId),
        FOREIGN KEY(priceListId) REFERENCES price_lists(id) ON DELETE CASCADE,
        FOREIGN KEY(productId) REFERENCES products(id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stocktaking_sessions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        warehouseId INTEGER,
        title TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'open',
        notes TEXT,
        startedAt TEXT NOT NULL,
        closedAt TEXT,
        createdByUserId INTEGER,
        FOREIGN KEY(warehouseId) REFERENCES warehouses(id) ON DELETE SET NULL,
        FOREIGN KEY(createdByUserId) REFERENCES users(id) ON DELETE SET NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS stocktaking_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sessionId INTEGER NOT NULL,
        productId INTEGER NOT NULL,
        systemQty REAL NOT NULL DEFAULT 0,
        countedQty REAL,
        difference REAL,
        adjustmentVoucherId INTEGER,
        FOREIGN KEY(sessionId) REFERENCES stocktaking_sessions(id) ON DELETE CASCADE,
        FOREIGN KEY(productId) REFERENCES products(id) ON DELETE RESTRICT,
        FOREIGN KEY(adjustmentVoucherId) REFERENCES stock_vouchers(id) ON DELETE SET NULL
      )
    ''');

    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_price_list_items_product ON price_list_items(productId)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_stocktaking_items_session ON stocktaking_items(sessionId)',
    );
  }
}
