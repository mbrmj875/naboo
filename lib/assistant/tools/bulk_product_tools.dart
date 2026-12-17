import '../../providers/inventory_products_provider.dart';
import '../../screens/inventory/export/products_export.dart';
import '../../services/permission_service.dart';
import '../../services/product_repository.dart';
import '../assistant_tool.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// «احذف كل منتجات تصنيف كذا» من المساعد، بنفس تصفية قائمة المنتجات
/// (docs/specs/products_bulk_select_study_ar.md). الحذف إخفاء يُسترجع.
List<AssistantTool> buildBulkProductTools({
  BulkProductsBackend backend = const ServiceBulkProductsBackend(),
}) => [
  ProposeBulkHideProductsTool(backend),
  ProposeProductsExportTool(backend),
];

const bulkProductToolNames = {
  'propose_bulk_hide_products',
  'propose_products_export',
};

/// التصفية كما في شاشة «إدارة المنتجات».
typedef BulkProductFilter = ({
  String keyword,
  String category,
  String brand,

  /// «الكل» | «نفذ من المخزون» | «مخزون منخفض».
  String status,
});

abstract class BulkProductsBackend {
  const BulkProductsBackend();
  Future<List<int>> matching(BulkProductFilter f);
  Future<BulkDeleteImpact> impact(List<int> ids);
  Future<int> setActive(List<int> ids, {required bool active});

  /// طباعة أو ملف المنتجات (docs/specs/products_export_plan_ar.md).
  /// يرجع رسالة خطأ، أو `null` نجاحاً.
  Future<String?> export(
    List<int> ids,
    ProductsExportFormat format, {
    required bool showBuy,
  }) async {
    final doc = await ProductsExport.prepare(ids, showBuy: showBuy);
    if (doc.rows.isEmpty) return 'لا منتجات للتصدير';
    if (format == ProductsExportFormat.print) {
      return ProductsExport.printDoc(doc);
    }
    // null نجاح: على الحاسوب يُحفظ في التنزيلات (بطاقة التأكيد تقول ذلك).
    await ProductsExport.share(doc, format);
    return null;
  }
}

class ServiceBulkProductsBackend extends BulkProductsBackend {
  const ServiceBulkProductsBackend();

  @override
  Future<List<int>> matching(BulkProductFilter f) async {
    final p = InventoryProductsProvider();
    await p.setFilters(
      keyword: f.keyword,
      barcode: '',
      productCode: '',
      categoryName: f.category,
      brandName: f.brand,
      status: f.status,
      sortBy: 'الاسم',
      sortAscending: true,
    );
    return p.matchingIds();
  }

  @override
  Future<BulkDeleteImpact> impact(List<int> ids) =>
      ProductRepository().bulkDeleteImpact(ids);

  @override
  Future<int> setActive(List<int> ids, {required bool active}) =>
      ProductRepository().setProductsActiveBulk(ids, active: active);
}

class ProposeBulkHideProductsTool extends AssistantTool {
  const ProposeBulkHideProductsTool(this.b);
  final BulkProductsBackend b;

  static const _statuses = {
    'all': 'الكل',
    'out_of_stock': 'نفذ من المخزون',
    'low': 'مخزون منخفض',
  };

  @override
  String get name => 'propose_bulk_hide_products';

  @override
  List<String> get requiredPermissions => const [
    PermissionKeys.inventoryProductsManage,
  ];

  @override
  Map<String, AssistantArgSpec> get args => const {
    'category': AssistantArgSpec(AssistantArgType.string),
    'brand': AssistantArgSpec(AssistantArgType.string),
    'keyword': AssistantArgSpec(AssistantArgType.string),
    'status': AssistantArgSpec(AssistantArgType.string),
    'keep_stocked': AssistantArgSpec(AssistantArgType.boolean),
  };

  static String _t(Object? v) => v?.toString().trim() ?? '';

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    final category = _t(args['category']);
    final brand = _t(args['brand']);
    final keyword = _t(args['keyword']);
    final status = _statuses[_t(args['status'])] ?? 'الكل';
    // بلا أي تصفية = كل منتجات المحل: لا يُقترح من جملة غامضة.
    if (category.isEmpty &&
        brand.isEmpty &&
        keyword.isEmpty &&
        status == 'الكل') {
      return AssistantToolResult.failure(name, 'bad_args:need_filter');
    }
    final keepStocked = args['keep_stocked'] == true;
    try {
      final ids = await b.matching((
        keyword: keyword,
        category: category.isEmpty ? 'جميع التصنيفات' : category,
        brand: brand.isEmpty ? 'جميع الماركات' : brand,
        status: status,
      ));
      if (ids.isEmpty) {
        return AssistantToolResult.success(name, [
          {'matched': 0},
        ]);
      }
      final im = await b.impact(ids);
      final target = keepStocked
          ? [
              for (final id in ids)
                if (!im.withStockIds.contains(id)) id,
            ]
          : ids;
      if (target.isEmpty) {
        return AssistantToolResult.success(name, [
          {'matched': ids.length, 'all_have_stock': true},
        ]);
      }
      final actionId = AssistantActions.register(
        label: 'حذف ${target.length} منتجاً',
        undo: () async {
          await b.setActive(target, active: true);
          return null;
        },
        (_) async {
          await b.setActive(target, active: false);
          return null;
        },
      );
      final row = {
        'count': target.length,
        if (category.isNotEmpty) 'category': category,
        if (brand.isNotEmpty) 'brand': brand,
        if (keyword.isNotEmpty) 'keyword': keyword,
        if (status != 'الكل') 'status': status,
        'with_stock': keepStocked ? 0 : im.withStockIds.length,
        'kept_stocked': keepStocked ? im.withStockIds.length : 0,
        'stock_value': keepStocked ? 0 : im.stockValue.round(),
        if (im.familiesEmptied.isNotEmpty) 'families': im.familiesEmptied,
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(
        name,
        [row],
        extra: {'action_id': actionId, ...row},
      );
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

/// «اطبع/صدّر قائمة المنتجات (تصنيف X) PDF أو Excel»: بطاقة تأكيد ثم
/// طباعة على طابعة الجهاز أو مشاركة الملف. بلا تصفية = كل المنتجات.
/// سعر الشراء للمالك ومن يدير المنتجات فقط، كما في الشاشة.
class ProposeProductsExportTool extends AssistantTool {
  const ProposeProductsExportTool(this.b);
  final BulkProductsBackend b;

  static const _formats = {
    'print': ProductsExportFormat.print,
    'pdf': ProductsExportFormat.pdf,
    'xlsx': ProductsExportFormat.xlsx,
    'excel': ProductsExportFormat.xlsx,
  };

  static const _labels = {
    ProductsExportFormat.print: 'طباعة',
    ProductsExportFormat.pdf: 'ملف PDF',
    ProductsExportFormat.xlsx: 'ملف Excel',
  };

  @override
  String get name => 'propose_products_export';

  @override
  List<String> get requiredPermissions => const [PermissionKeys.inventoryView];

  @override
  Map<String, AssistantArgSpec> get args => const {
    'category': AssistantArgSpec(AssistantArgType.string),
    'brand': AssistantArgSpec(AssistantArgType.string),
    'keyword': AssistantArgSpec(AssistantArgType.string),
    'status': AssistantArgSpec(AssistantArgType.string),
    'format': AssistantArgSpec(AssistantArgType.string),
  };

  static String _t(Object? v) => v?.toString().trim() ?? '';

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    final category = _t(args['category']);
    final brand = _t(args['brand']);
    final keyword = _t(args['keyword']);
    final status =
        ProposeBulkHideProductsTool._statuses[_t(args['status'])] ?? 'الكل';
    final format =
        _formats[_t(args['format']).toLowerCase()] ?? ProductsExportFormat.pdf;
    final showBuy = ctx.has(PermissionKeys.inventoryProductsManage);
    try {
      final ids = await b.matching((
        keyword: keyword,
        category: category.isEmpty ? 'جميع التصنيفات' : category,
        brand: brand.isEmpty ? 'جميع الماركات' : brand,
        status: status,
      ));
      if (ids.isEmpty) {
        return AssistantToolResult.success(name, [
          {'matched': 0},
        ]);
      }
      final actionId = AssistantActions.register(
        (_) => b.export(ids, format, showBuy: showBuy),
        repeatable: true,
        label: '${_labels[format]} ${ids.length} منتجاً',
      );
      final row = {
        'count': ids.length,
        'format': _labels[format],
        if (category.isNotEmpty) 'category': category,
        if (brand.isNotEmpty) 'brand': brand,
        if (keyword.isNotEmpty) 'keyword': keyword,
        if (status != 'الكل') 'status': status,
        'buy_price_shown': showBuy,
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(
        name,
        [row],
        extra: {'action_id': actionId, ...row},
      );
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}
