import 'package:sqflite/sqflite.dart';

import '../services/product_repository.dart';
import '../utils/arabic_search_match.dart';
import 'column_mapper.dart';
import 'entity_schema.dart';
import '../models/product_variant_kind.dart';
import 'fluid_import.dart';
import 'normalizers/numbers.dart';
import 'normalizers/packs.dart';
import 'product_similarity.dart';
import 'staging_store.dart';
import 'raw_table.dart';

/// ماذا سيحدث لسطر عند الحفظ.
enum PreviewAction {
  insert,
  update,

  /// مادة موجودة وكل قيمها مثل الملف: لا كتابة.
  unchanged,

  /// لا يُحفظ، وله سبب.
  reject,

  /// استبعده صاحب المحل من المعاينة.
  skip,
}

enum RejectReason {
  noName,
  noPrice,
  badPrice,
  duplicateBarcodeInFile,
  duplicateNameInFile,
  barcodeTaken,
  ambiguousName,
  totalRow,
  mergedFluid,
}

String rejectReasonAr(RejectReason r) => switch (r) {
  RejectReason.noName => 'بلا اسم',
  RejectReason.noPrice => 'بلا سعر بيع',
  RejectReason.badPrice => 'سعر البيع غير صالح',
  RejectReason.duplicateBarcodeInFile => 'باركود مكرر في الملف',
  RejectReason.duplicateNameInFile => 'اسم مكرر في الملف (بلا باركود)',
  RejectReason.barcodeTaken => 'الباركود مستعمل لمادة أو وحدة أخرى',
  RejectReason.ambiguousName => 'الاسم يطابق أكثر من مادة في المحل',
  RejectReason.totalRow => 'سطر مجموع — ليس مادة',
  RejectReason.mergedFluid =>
    'عبوة أخرى لزيت في سطر سابق — دُمجت معه (لتراتها وباركودها هناك)',
};

enum PreviewWarning {
  ambiguousNumber,
  zeroPrice,
  sellBelowBuy,
  outlierPrice,
  negativeQtyZeroed,
  unreadableBuyPrice,
  unreadableQty,
  sameNameOtherBarcode,
  barcodeAddedToExisting,
  unreadablePack,
  similarName,
  mergedBefore,
  categorySuggested,
  packFromName,
  fluidConverted,
  fluidNeedsReview,
  // «الاستيراد ينجح دائماً» (قرار المالك 2026-12-02): ما كان يُرفض يدخل
  // مُصلَحاً مع سبب.
  noPriceZero,
  barcodeDroppedTaken,
  barcodeDroppedDuplicate,
  ambiguousNewItem,
  fluidGradeAddQty,
  filterForCard,
  editedByOwner,
  fluidAssumedLiter,
}

String previewWarningAr(PreviewWarning w) => switch (w) {
  PreviewWarning.ambiguousNumber => 'رقم مثل «1.500» قُرئ ألفاً وخمسمئة — تأكد',
  PreviewWarning.zeroPrice => 'سعر البيع صفر',
  PreviewWarning.sellBelowBuy => 'سعر البيع أقل من سعر الشراء',
  PreviewWarning.outlierPrice => 'السعر بعيد جداً عن باقي الأسعار',
  PreviewWarning.negativeQtyZeroed => 'كمية سالبة — تدخل صفراً',
  PreviewWarning.unreadableBuyPrice => 'سعر الشراء غير مقروء — يُترك',
  PreviewWarning.unreadableQty => 'الكمية غير مقروءة — تدخل صفراً',
  PreviewWarning.sameNameOtherBarcode =>
    'في المحل مادة بنفس الاسم وباركود مختلف — ستدخل مادة جديدة',
  PreviewWarning.barcodeAddedToExisting =>
    'مادة موجودة بنفس الاسم بلا باركود — يُضاف لها هذا الباركود (بدل الرمز الداخلي)',
  PreviewWarning.unreadablePack => 'العبوة غير مفهومة — تُترك',
  PreviewWarning.similarName =>
    'في المحل مادة مشابهة — ستدخل مادة جديدة، ويمكن اختيار الدمج',
  PreviewWarning.mergedBefore =>
    'دُمج مع هذه المادة في استيراد سابق — يمكن اختيار مادة جديدة',
  PreviewWarning.categorySuggested =>
    'التصنيف مقترح من مواد مشابهة في المحل — تأكد',
  PreviewWarning.packFromName => 'العبوة قُرئت من اسم المادة — تأكد',
  PreviewWarning.fluidConverted =>
    'زيت: يدخل باللتر مع لزوجته وعبواته — تأكد من اللزوجة واللترات',
  PreviewWarning.fluidNeedsReview =>
    'زيت لم يُفهم كاملاً من اسمه — يدخل مادة عادية بالقطعة، راجعه',
  PreviewWarning.noPriceZero => 'بلا سعر بيع مقروء — تدخل بسعر صفر، اكتبه',
  PreviewWarning.barcodeDroppedTaken =>
    'الباركود مستعمل لمادة أو وحدة أخرى — تدخل بلا باركود',
  PreviewWarning.barcodeDroppedDuplicate =>
    'الباركود مكرر في الملف — تدخل بلا باركود',
  PreviewWarning.ambiguousNewItem =>
    'الاسم يطابق أكثر من مادة في المحل — تدخل مادة جديدة',
  PreviewWarning.fluidGradeAddQty =>
    'هذه اللزوجة موجودة في المحل — تُضاف الكمية عليها',
  PreviewWarning.filterForCard =>
    'فلتر: يدخل في تصنيف نوعه ويُضاف لقائمة فلاتر بطاقة تبديل الزيت',
  PreviewWarning.editedByOwner => 'عدّلتَها قبل الحفظ',
  PreviewWarning.fluidAssumedLiter =>
    'لا حجم في الاسم — عُدّ السعر سعر لتر والكمية لترات، تأكد (وعدّلها إن كانت عبوة)',
};

/// سياسة تحديث المواد الموجودة.
enum QtyPolicy {
  /// لا تُمس كمية المادة الموجودة (الافتراضي).
  keep,

  /// كمية الملف تصير كمية المادة (جرد): الفرق حركة «استيراد».
  replace,

  /// تُضاف كمية الملف إلى الموجود.
  add,
}

class ImportPolicy {
  const ImportPolicy({
    this.qtyOnUpdate = QtyPolicy.keep,
    this.updatePrices = true,
    this.updateNames = false,
  });

  final QtyPolicy qtyOnUpdate;
  final bool updatePrices;

  /// الافتراضي: يبقى اسم المادة كما سمّاها المحل.
  final bool updateNames;

  Map<String, Object?> toJson() => {
    'qty': qtyOnUpdate.name,
    'prices': updatePrices,
    'names': updateNames,
  };
}

/// مادة كما فُهمت من سطر.
class ProductDraft {
  ProductDraft({
    required this.name,
    required this.barcode,
    required this.category,
    required this.sellPrice,
    this.buyPrice,
    this.qty,
    this.unit,
    this.pack,
    this.packPrice,
    this.supplier,
    this.minQty,
    this.packBarcode,
    this.pack2,
    this.pack2Price,
    this.pack2Barcode,
    this.wholesalePrice,
    this.privatePrice,
    this.packWholesale,
    this.packPrivate,
    this.brand = '',
  });

  String name;
  String barcode;

  /// قد يُملأ بتصنيف مقترح للمادة الجديدة ([categorySuggested]).
  String category;
  bool categorySuggested = false;
  double sellPrice;
  double? buyPrice;
  double? qty;
  String? unit;
  ParsedPack? pack;
  double? packPrice;
  String? supplier;
  double? minQty;

  /// باركود العبوة الكبرى، والعبوة الوسطى (كارتون ← دبة ← لتر).
  String? packBarcode;
  ParsedPack? pack2;
  double? pack2Price;
  String? pack2Barcode;

  /// قائمتا «الجملة» و«الخاص»: للوحدة الأساسية وللعبوة الكبرى.
  double? wholesalePrice;
  double? privatePrice;
  double? packWholesale;
  double? packPrivate;

  /// الماركة (في المربع: الشركة). للزيت: ماركة العائلة كما في «إضافة منتج».
  String brand;

  /// محل تبديل الزيت: فلتر بنوعه في البطاقة (engine/air/gear)، null لغيره.
  String? filterKind;
  bool isFilter = false;

  /// محل تبديل الزيت: الزيت باللتر ولزوجته وعبواته (null = مادة عادية).
  FluidPlan? fluid;

  /// لماذا بقي زيتٌ مادةً عادية.
  String? fluidReviewAr;

  String get nameKey => normalizeArabicSearchText(name);

  /// نص «كارتون: 24» الذي يظهر في شاشة المادة.
  String? get packLabel =>
      pack == null ? null : '${pack!.unitName}: ${_trimNum(pack!.factor)}';
}

String _trimNum(double v) =>
    v == v.truncateToDouble() ? v.toInt().toString() : v.toString();

/// مادة موجودة في المحل (لقطة للمقارنة).
class ShopProduct {
  ShopProduct(this.row);

  final Map<String, Object?> row;

  int get id => (row['id'] as num).toInt();
  String get name => (row['name'] ?? '').toString();
  String get barcode => (row['barcode'] ?? '').toString().trim();

  /// الباركود الحقيقي: الرمز الداخلي الذي يولّده نابو (P + الحساب + الرقم)
  /// لمادة بلا باركود لا يُحسب باركوداً للمطابقة بالاسم.
  String get realBarcode {
    final b = barcode;
    final t = (row['tenantId'] as num?)?.toInt() ?? 1;
    final legacy = ProductRepository.internalBarcodeValue(
      tenantId: t,
      productId: id,
    );
    final fresh = ProductRepository.internalCodeFor(
      tenantId: t,
      productId: id,
      globalId: row['global_id'] as String?,
    );
    return b == legacy || b == fresh ? '' : b;
  }

  bool get active => ((row['isActive'] as num?)?.toInt() ?? 1) == 1;
  double get qty => (row['qty'] as num?)?.toDouble() ?? 0;
  Object? operator [](String k) => row[k];
}

class PreviewRow {
  PreviewRow({
    required this.sourceRow,
    required this.raw,
    required this.action,
    this.draft,
    this.reject,
    List<PreviewWarning>? warnings,
    this.existing,
    Map<String, Object?>? changes,
    this.altExisting,
  }) : warnings = warnings ?? [],
       changes = changes ?? {};

  final int sourceRow;

  /// العنوان ← القيمة كما في الملف (للتقرير والسجل).
  final Map<String, String?> raw;
  PreviewAction action;
  final ProductDraft? draft;
  final RejectReason? reject;
  final List<PreviewWarning> warnings;

  /// المادة التي سيُحدَّث (لـ update/unchanged).
  ShopProduct? existing;

  /// الأعمدة التي ستتغير في المادة الموجودة (بلا الكمية).
  Map<String, Object?> changes;

  /// مادة بنفس الاسم يمكن الدمج معها بدل مادة جديدة (اختيار صاحب المحل).
  final ShopProduct? altExisting;

  /// تغيّر الكمية عند التحديث حسب السياسة (يُحسب في المعاينة للعرض).
  double qtyDelta = 0;
}

class ImportPreview {
  ImportPreview({
    required this.table,
    required this.mapping,
    required this.policy,
    required this.rows,
    required this.categoryNames,
  });

  /// تصنيفات المحل (للمقارنة عند تغيير اختيار الدمج).
  final Map<int, String> categoryNames;
  final RawTable table;
  final ColumnMapping mapping;
  final ImportPolicy policy;
  final List<PreviewRow> rows;

  int count(PreviewAction a) => rows.where((r) => r.action == a).length;

  int get warningRows => rows
      .where((r) => r.action != PreviewAction.reject && r.warnings.isNotEmpty)
      .length;
}

/// أسطر المجموع في آخر الجداول (بعد التوحيد).
final _totalWords = {
  for (final w in const [
    'المجموع',
    'مجموع',
    'المجموع الكلي',
    'الاجمالي',
    'اجمالي',
    'الإجمالي',
    'الاجمالي الكلي',
    'الكلي',
    'المجموع النهائي',
    'total',
    'grand total',
    'sum',
    'subtotal',
  ])
    normalizeArabicSearchText(w),
};

/// يبني المعاينة: يقرأ كل سطر، يتحقق منه، ويطابقه مع مواد المحل. لا يكتب
/// شيئاً في القاعدة.
class ProductPreviewBuilder {
  ProductPreviewBuilder._();

  static Future<ImportPreview> build({
    required DatabaseExecutor db,
    required RawTable table,
    required ColumnMapping mapping,
    required int tenantId,
    ImportPolicy policy = const ImportPolicy(),

    /// محل تبديل زيت: الزيوت تُحوَّل إلى لتر ولزوجات.
    bool fluidShop = false,
  }) async {
    final shop = await _ShopIndex.load(db, tenantId);
    final rows = <PreviewRow>[];
    final seenBarcodes = <String>{};
    final seenNames = <String>{};
    final matchedIds = <int>{};
    final mergeAgainRows = <PreviewRow>[];

    String? cell(RawRow r, ProductField f) {
      final c = mapping.columnOf(f);
      if (c == null) return null;
      final v = r.cell(c)?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    for (final r in table.rows) {
      final raw = <String, String?>{
        for (var c = 0; c < table.columnCount; c++) table.headers[c]: r.cell(c),
      };
      final warnings = <PreviewWarning>[];
      PreviewRow rejected(RejectReason why) => PreviewRow(
        sourceRow: r.sourceRow,
        raw: raw,
        action: PreviewAction.reject,
        reject: why,
      );

      final name = (cell(r, ProductField.name) ?? '').replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      if (name.isEmpty) {
        rows.add(rejected(RejectReason.noName));
        continue;
      }
      if (_totalWords.contains(normalizeArabicSearchText(name))) {
        rows.add(rejected(RejectReason.totalRow));
        continue;
      }
      // بلا سعر مقروء: تدخل بسعر صفر مع سبب (ينجح الاستيراد دائماً).
      final priceRaw = cell(r, ProductField.sellPrice);
      var price = priceRaw == null
          ? const ParsedNumber(null)
          : parseImportNumber(priceRaw);
      if (price.value == null || price.value! < 0) {
        price = const ParsedNumber(0);
        warnings.add(PreviewWarning.noPriceZero);
      } else {
        if (price.ambiguous) warnings.add(PreviewWarning.ambiguousNumber);
        if (price.value == 0) warnings.add(PreviewWarning.zeroPrice);
      }

      double? buy;
      final buyRaw = cell(r, ProductField.buyPrice);
      if (buyRaw != null) {
        final b = parseImportNumber(buyRaw);
        if (b.value == null || b.value! < 0) {
          warnings.add(PreviewWarning.unreadableBuyPrice);
        } else {
          buy = b.value;
          if (b.ambiguous &&
              !warnings.contains(PreviewWarning.ambiguousNumber)) {
            warnings.add(PreviewWarning.ambiguousNumber);
          }
          if (buy! > 0 && price.value! < buy) {
            warnings.add(PreviewWarning.sellBelowBuy);
          }
        }
      }

      double? qty;
      final qtyRaw = cell(r, ProductField.qty);
      if (qtyRaw != null) {
        final q = parseImportNumber(qtyRaw, kind: NumberKind.quantity);
        if (q.value == null) {
          warnings.add(PreviewWarning.unreadableQty);
          qty = 0;
        } else if (q.value! < 0) {
          warnings.add(PreviewWarning.negativeQtyZeroed);
          qty = 0;
        } else {
          qty = q.value;
        }
      }

      ParsedPack? pack;
      final packRaw = cell(r, ProductField.pack);
      final packSizeRaw = cell(r, ProductField.packSize);
      if (packRaw != null) {
        pack = parsePack(packRaw);
        if (pack == null && packSizeRaw != null) {
          final n = parseImportNumber(
            packSizeRaw,
            kind: NumberKind.quantity,
          ).value;
          if (n != null && n > 1) pack = ParsedPack(packRaw.trim(), n);
        }
      } else if (packSizeRaw != null) {
        final n = parseImportNumber(
          packSizeRaw,
          kind: NumberKind.quantity,
        ).value;
        if (n != null && n > 1) pack = ParsedPack('كارتون', n);
      }
      if ((packRaw != null || packSizeRaw != null) && pack == null) {
        warnings.add(PreviewWarning.unreadablePack);
      }
      if (packRaw == null && packSizeRaw == null) {
        final fromName = packFromName(name);
        if (fromName != null) {
          pack = fromName.pack;
          warnings.add(PreviewWarning.packFromName);
        }
      }
      double? packPrice;
      final packPriceRaw = cell(r, ProductField.packPrice);
      if (packPriceRaw != null) {
        final pp = parseImportNumber(packPriceRaw).value;
        if (pp != null && pp > 0) packPrice = pp;
        if (pack == null && packPrice != null) {
          warnings.add(PreviewWarning.unreadablePack);
          packPrice = null;
        }
      }

      double? money(ProductField f) {
        final raw = cell(r, f);
        if (raw == null) return null;
        final v = parseImportNumber(raw).value;
        return v != null && v > 0 ? v : null;
      }

      // العبوة الثانية (الوسطى): لها معنى فقط مع وحدة أساسية وعدد صحيح.
      ParsedPack? pack2;
      final pack2Raw = cell(r, ProductField.pack2);
      final pack2SizeRaw = cell(r, ProductField.pack2Size);
      if (pack2Raw != null || pack2SizeRaw != null) {
        pack2 = pack2Raw == null ? null : parsePack(pack2Raw);
        if (pack2 == null && pack2SizeRaw != null) {
          final n = parseImportNumber(
            pack2SizeRaw,
            kind: NumberKind.quantity,
          ).value;
          if (n != null && n > 1) {
            pack2 = ParsedPack((pack2Raw ?? 'عبوة').trim(), n);
          }
        }
        if (pack2 == null || (pack != null && pack2.factor == pack.factor)) {
          warnings.add(PreviewWarning.unreadablePack);
          pack2 = null;
        }
      }
      final packBarcode = pack == null
          ? ''
          : normalizeBarcode(cell(r, ProductField.packBarcode));
      final pack2Barcode = pack2 == null
          ? ''
          : normalizeBarcode(cell(r, ProductField.pack2Barcode));

      double? minQty;
      final minRaw = cell(r, ProductField.minQty);
      if (minRaw != null) {
        final m = parseImportNumber(minRaw, kind: NumberKind.quantity).value;
        if (m != null && m >= 0) minQty = m;
      }

      var barcode = normalizeBarcode(cell(r, ProductField.barcode));
      if (barcode.isNotEmpty && !seenBarcodes.add(barcode)) {
        barcode = '';
        warnings.add(PreviewWarning.barcodeDroppedDuplicate);
      }
      if (barcode.isNotEmpty &&
          shop.byBarcode[barcode] == null &&
          shop.takenElsewhere.contains(barcode)) {
        barcode = '';
        warnings.add(PreviewWarning.barcodeDroppedTaken);
      }
      final draft = ProductDraft(
        name: name,
        barcode: barcode,
        category: (cell(r, ProductField.category) ?? '').trim(),
        sellPrice: price.value!,
        buyPrice: buy,
        qty: qty,
        unit: cell(r, ProductField.unit),
        pack: pack,
        packPrice: packPrice,
        supplier: cell(r, ProductField.supplier),
        minQty: minQty,
        packBarcode: packBarcode.isEmpty ? null : packBarcode,
        pack2: pack2,
        pack2Price: pack2 == null ? null : money(ProductField.pack2Price),
        pack2Barcode: pack2Barcode.isEmpty ? null : pack2Barcode,
        wholesalePrice: money(ProductField.wholesalePrice),
        privatePrice: money(ProductField.privatePrice),
        packWholesale: pack == null ? null : money(ProductField.packWholesale),
        packPrivate: pack == null ? null : money(ProductField.packPrivate),
        brand: (cell(r, ProductField.brand) ?? '').trim(),
      );

      if (barcode.isEmpty && !seenNames.add(draft.nameKey)) {
        rows.add(rejected(RejectReason.duplicateNameInFile));
        continue;
      }

      // المطابقة مع المحل.
      ShopProduct? existing;
      ShopProduct? alt;
      var setBarcode = false;
      if (barcode.isNotEmpty) existing = shop.byBarcode[barcode];
      if (existing == null) {
        final same = shop.byName[draft.nameKey] ?? const <ShopProduct>[];
        if (barcode.isEmpty) {
          if (same.length > 1) {
            warnings.add(PreviewWarning.ambiguousNewItem);
          } else if (same.length == 1) {
            existing = same.single;
          }
        } else if (same.length == 1 && same.single.realBarcode.isEmpty) {
          existing = same.single;
          setBarcode = true;
          warnings.add(PreviewWarning.barcodeAddedToExisting);
        } else if (same.isNotEmpty) {
          warnings.add(PreviewWarning.sameNameOtherBarcode);
          if (same.length == 1) alt = same.single;
        }
      }

      // اسم اختار صاحب المحل دمجه في استيراد سابق: يُدمج مباشرة، ويبقى الخيار.
      var mergeAgain = false;
      if (existing == null && alt == null) {
        final linkedId = shop.mergeLinks[draft.nameKey];
        final linked = linkedId == null ? null : shop.activeById[linkedId];
        if (linked != null &&
            !matchedIds.contains(linked.id) &&
            !(barcode.isNotEmpty &&
                linked.realBarcode.isNotEmpty &&
                linked.realBarcode != barcode)) {
          alt = linked;
          mergeAgain = true;
          warnings.add(PreviewWarning.mergedBefore);
        }
      }
      if (existing == null && alt == null && !shop.similar.isEmpty) {
        // مادة مشابهة بالاسم (كتابة أخرى للصنف نفسه): خيار دمج، والافتراضي جديدة.
        // مادة بباركود حقيقي مختلف ليست هي.
        alt = shop.similar.mergeCandidate(
          name,
          exclude: (p) =>
              matchedIds.contains(p.id) ||
              (barcode.isNotEmpty && p.realBarcode.isNotEmpty),
        );
        if (alt != null) warnings.add(PreviewWarning.similarName);
      }
      if (existing == null && draft.category.isEmpty) {
        final cat = shop.similar.suggestCategory(name);
        final catName = cat == null ? null : shop.categoryNames[cat];
        if (catName != null && catName.trim().isNotEmpty) {
          draft
            ..category = catName
            ..categorySuggested = true;
          warnings.add(PreviewWarning.categorySuggested);
        }
      }
      if (existing != null) matchedIds.add(existing.id);

      final row = PreviewRow(
        sourceRow: r.sourceRow,
        raw: raw,
        action: existing == null ? PreviewAction.insert : PreviewAction.update,
        draft: draft,
        warnings: warnings,
        existing: existing,
        altExisting: alt,
      );
      if (existing != null) {
        _fillChanges(row, existing, shop, policy, setBarcode: setBarcode);
      }
      rows.add(row);
      if (mergeAgain) mergeAgainRows.add(row);
    }

    if (fluidShop) {
      applyFluids(rows);
      await _markExistingGrades(db, tenantId, rows);
    }
    _flagOutliers(rows);
    final preview = ImportPreview(
      table: table,
      mapping: mapping,
      policy: policy,
      rows: rows,
      categoryNames: shop.categoryNames,
    );
    for (final r in mergeAgainRows) {
      chooseMerge(preview, r, merge: true);
    }
    return preview;
  }

  /// الزيوت الجديدة باللتر: كل سطر يُفهم، وعبوات الزيت الواحد (علبة 1 لتر
  /// وجالون 4 لتر بنفس الاسم واللزوجة) تُدمج في أول سطر لها.
  static void applyFluids(List<PreviewRow> rows) {
    final firstOf = <String, int>{};
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final d = r.draft;
      if (r.action != PreviewAction.insert || d == null) continue;
      final p = planFluid(
        name: d.name,
        category: d.category,
        unit: d.unit,
        sellPrice: d.sellPrice,
        buyPrice: d.buyPrice,
        qty: d.qty,
        barcode: d.barcode,
        pack: d.pack,
        packPrice: d.packPrice,
        packBarcode: d.packBarcode,
        pack2: d.pack2,
        pack2Price: d.pack2Price,
        pack2Barcode: d.pack2Barcode,
        sourceRow: r.sourceRow,
      );
      if (p.read.kind == FluidKind.filter) {
        // بطاقة تبديل الزيت تعرف الفلتر من تصنيفه («فلتر المحرك»…).
        d
          ..isFilter = true
          ..filterKind = filterKindCode(d.name)
          ..category = filterCategoryFor(d.filterKind)
          ..categorySuggested = false;
        r.warnings
          ..remove(PreviewWarning.categorySuggested)
          ..add(PreviewWarning.filterForCard);
        continue;
      }
      if (p.needsReviewAr != null) {
        d.fluidReviewAr = p.needsReviewAr;
        r.warnings.add(PreviewWarning.fluidNeedsReview);
        continue;
      }
      final plan = p.plan;
      if (plan == null) continue;
      final key = normalizeArabicSearchText(
        '${plan.kind.name} ${plan.family} ${plan.viscosity ?? ''}',
      );
      final at = firstOf[key];
      if (at == null) {
        firstOf[key] = i;
        d.fluid = plan;
        r.warnings.add(PreviewWarning.fluidConverted);
        if (plan.assumedLiter) r.warnings.add(PreviewWarning.fluidAssumedLiter);
        continue;
      }
      mergeFluid(rows[at].draft!.fluid!, plan);
      rows[i] = PreviewRow(
        sourceRow: r.sourceRow,
        raw: r.raw,
        action: PreviewAction.reject,
        reject: RejectReason.mergedFluid,
        draft: d,
      );
    }
  }

  /// مفتاح اللزوجة للمقارنة: «5W-30» و«5w30» واحد، و«68» و«ISO VG 68» واحد.
  static String viscosityKey(String v) => v
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-_]'), '')
      .replaceFirst(RegExp(r'^ISOVG'), '');

  /// لزوجة موجودة في عائلة بالاسم نفسه في المحل: تُضاف الكمية عليها.
  static Future<void> _markExistingGrades(
    DatabaseExecutor db,
    int tenantId,
    List<PreviewRow> rows,
  ) async {
    if (!rows.any((r) => r.draft?.fluid?.kind.isFamily ?? false)) return;
    final have = await db.rawQuery(
      'SELECT p.name, p.variantKind, g.viscosity FROM product_oil_grades g '
      'JOIN products p ON p.id = g.parentProductId '
      'JOIN products c ON c.id = g.linkedProductId '
      'WHERE p.tenantId = ? AND p.isActive = 1 AND c.isActive = 1 '
      'AND g.deleted_at IS NULL',
      [tenantId],
    );
    final keys = {
      for (final h in have)
        '${h['variantKind']}|${normalizeArabicSearchText('${h['name']}')}|'
            '${viscosityKey('${h['viscosity']}')}',
    };
    for (final r in rows) {
      final f = r.draft?.fluid;
      if (r.action != PreviewAction.insert || f == null || !f.kind.isFamily) {
        continue;
      }
      final kind = f.kind == FluidKind.hydraulic
          ? ProductVariantKind.hydraulicFamily
          : ProductVariantKind.oilFamily;
      final k =
          '$kind|${normalizeArabicSearchText(f.family)}|'
          '${viscosityKey(f.viscosity ?? '')}';
      if (keys.contains(k)) r.warnings.add(PreviewWarning.fluidGradeAddQty);
    }
  }

  /// يحوّل سطراً «مادة جديدة» إلى «تحديث» للمادة المشابهة، أو العكس.
  static void chooseMerge(
    ImportPreview preview,
    PreviewRow row, {
    required bool merge,
  }) {
    final policy = preview.policy;
    final categoryNames = preview.categoryNames;
    final alt = row.altExisting;
    if (alt == null || row.draft == null) return;
    if (merge) {
      if (row.draft!.categorySuggested) {
        // التصنيف المقترح للمادة الجديدة فقط؛ المادة الموجودة تبقى بتصنيفها.
        row.draft!
          ..category = ''
          ..categorySuggested = false;
        row.warnings.remove(PreviewWarning.categorySuggested);
      }
      row.existing = alt;
      row.action = PreviewAction.update;
      _fillChanges(
        row,
        alt,
        _ShopIndex.categoriesOnly(categoryNames),
        policy,
        setBarcode: false,
      );
    } else {
      row.existing = null;
      row.changes = {};
      row.qtyDelta = 0;
      row.action = PreviewAction.insert;
    }
  }

  static void _fillChanges(
    PreviewRow row,
    ShopProduct p,
    _ShopIndex shop,
    ImportPolicy policy, {
    required bool setBarcode,
  }) {
    final d = row.draft!;
    final ch = <String, Object?>{};
    if (!p.active) ch['isActive'] = 1;
    if (policy.updateNames && p.name.trim() != d.name) ch['name'] = d.name;
    if (setBarcode) ch['barcode'] = d.barcode;
    if (policy.updatePrices) {
      if (_differs(p['sellPrice'], d.sellPrice)) ch['sellPrice'] = d.sellPrice;
      if (_differs(p['minSellPrice'], d.sellPrice))
        ch['minSellPrice'] = d.sellPrice;
      if (d.buyPrice != null && _differs(p['buyPrice'], d.buyPrice!)) {
        ch['buyPrice'] = d.buyPrice;
      }
    }
    if (d.category.isNotEmpty) {
      final current = shop.categoryNames[(p['categoryId'] as num?)?.toInt()];
      if (current == null ||
          normalizeArabicSearchText(current) !=
              normalizeArabicSearchText(d.category)) {
        ch['category'] = d.category; // يُحوَّل إلى رقم عند الحفظ
      }
    }
    final label = d.packLabel;
    if (label != null && (p['buyConversionLabel'] ?? '') != label) {
      ch['buyConversionLabel'] = label;
    }
    if (d.minQty != null && _differs(p['lowStockThreshold'], d.minQty!)) {
      ch['lowStockThreshold'] = d.minQty;
    }
    if (d.supplier != null && (p['supplierName'] ?? '') != d.supplier) {
      ch['supplierName'] = d.supplier;
    }
    row.changes = ch;
    // المادة العائدة من الأرشيف لا كمية حقيقية لها في المحل، فتأخذ كمية
    // الملف أياً كانت السياسة (قرار المالك 2026-11-30).
    row.qtyDelta = !p.active
        ? (d.qty == null ? 0 : d.qty! - p.qty)
        : switch (policy.qtyOnUpdate) {
            QtyPolicy.keep => 0,
            QtyPolicy.replace => d.qty == null ? 0 : d.qty! - p.qty,
            QtyPolicy.add => d.qty ?? 0,
          };
    row.action = ch.isEmpty && row.qtyDelta.abs() < 1e-9
        ? PreviewAction.unchanged
        : PreviewAction.update;
  }

  static bool _differs(Object? current, double next) {
    final c = (current as num?)?.toDouble();
    return c == null || (c - next).abs() > 1e-6;
  }

  /// سعر أكبر من 100 ضعف الوسيط أو أصغر من جزء من مئة منه.
  static void _flagOutliers(List<PreviewRow> rows) {
    final prices = [
      for (final r in rows)
        if (r.draft != null && r.draft!.sellPrice > 0) r.draft!.sellPrice,
    ]..sort();
    if (prices.length < 10) return;
    final median = prices[prices.length ~/ 2];
    for (final r in rows) {
      final p = r.draft?.sellPrice;
      if (p == null || p <= 0) continue;
      if (p > median * 100 || p < median / 100) {
        r.warnings.add(PreviewWarning.outlierPrice);
      }
    }
  }
}

/// مواد المحل مفهرسة للمطابقة، تُقرأ مرة واحدة.
class _ShopIndex {
  _ShopIndex(
    this.byBarcode,
    this.byName,
    this.takenElsewhere,
    this.categoryNames,
    this.similar, {
    this.activeById = const {},
    this.mergeLinks = const {},
  });

  factory _ShopIndex.categoriesOnly(Map<int, String> names) => _ShopIndex(
    const {},
    const {},
    const {},
    names,
    ProductSimilarityIndex(const []),
  );

  /// مواد المحل النشطة للمطابقة بالتشابه والتصنيف المقترح.
  final ProductSimilarityIndex<ShopProduct> similar;

  /// مواد المحل النشطة برقمها، لاختيارات الدمج المحفوظة.
  final Map<int, ShopProduct> activeById;

  /// اسم موحَّد في ملف ← مادة دُمج معها سابقاً.
  final Map<String, int> mergeLinks;

  final Map<String, ShopProduct> byBarcode;
  final Map<String, List<ShopProduct>> byName;

  /// باركودات مستعملة لوحدة بيع، أو لمادة حساب آخر على هذا الجهاز.
  final Set<String> takenElsewhere;
  final Map<int, String> categoryNames;

  static Future<_ShopIndex> load(DatabaseExecutor db, int tenantId) async {
    final products = await db.query(
      'products',
      columns: [
        'id',
        'name',
        'barcode',
        'isActive',
        'qty',
        'sellPrice',
        'minSellPrice',
        'buyPrice',
        'categoryId',
        'buyConversionLabel',
        'lowStockThreshold',
        'supplierName',
        'global_id',
        'tenantId',
      ],
    );
    final byBarcode = <String, ShopProduct>{};
    final byName = <String, List<ShopProduct>>{};
    final taken = <String>{};
    final similar = <SimilarCandidate<ShopProduct>>[];
    final activeById = <int, ShopProduct>{};
    for (final r in products) {
      final p = ShopProduct(r);
      final mine = ((r['tenantId'] as num?)?.toInt() ?? 1) == tenantId;
      if (!mine) {
        if (p.barcode.isNotEmpty) taken.add(p.barcode);
        continue;
      }
      if (p.barcode.isNotEmpty) byBarcode[p.barcode] = p;
      if (p.active) {
        activeById[p.id] = p;
        byName.putIfAbsent(normalizeArabicSearchText(p.name), () => []).add(p);
        similar.add(
          SimilarCandidate(p, p.name, (r['categoryId'] as num?)?.toInt()),
        );
      }
    }
    final variants = await db.rawQuery(
      "SELECT barcode FROM product_unit_variants WHERE barcode IS NOT NULL "
      "AND TRIM(barcode) <> ''",
    );
    for (final v in variants) {
      final bc = (v['barcode'] as String).trim();
      // باركود وحدة بيع (كارتون…) لمادة أخرى؛ الوحدة الافتراضية بلا باركود.
      if (!byBarcode.containsKey(bc)) taken.add(bc);
    }
    final cats = await db.query(
      'categories',
      columns: ['id', 'name'],
      where: 'tenantId = ?',
      whereArgs: [tenantId],
    );
    return _ShopIndex(
      byBarcode,
      byName,
      taken,
      {
        for (final c in cats)
          (c['id'] as num).toInt(): (c['name'] ?? '').toString(),
      },
      ProductSimilarityIndex(similar),
      activeById: activeById,
      mergeLinks: await ImportStagingStore.mergeLinks(db, tenantId),
    );
  }
}
