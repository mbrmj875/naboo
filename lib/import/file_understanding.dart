// خطة «افتح أي ملف»، المرحلة ب: ماذا في كل ورقة، وأين تذهب في نابو؟
//
// محلياً بلا إنترنت: نجرّب ربط الأعمدة نفسه الذي تستعمله المعالجات (مواد،
// زبائن، موردون، سيارات) ونعدّ الحقول التي عُرفت بثقة. الورقة تذهب حيث
// عُرف أكثر، والتي لا تشبه شيئاً تُعرض «لا تفيد نابو» مع السبب. لا يُكتب
// شيء هنا: كل ورقة تفتح معالجها، وفيه المعاينة والتراجع.

import 'column_mapper.dart';
import 'entity_schema.dart';
import 'parties/party_mapper.dart';
import 'parties/party_schema.dart';
import 'raw_table.dart';
import 'sources/import_file_reader.dart';
import '../utils/arabic_search_match.dart';

enum SheetDestination { products, customers, suppliers, vehicles, none }

extension SheetDestinationInfo on SheetDestination {
  String get labelAr => switch (this) {
    SheetDestination.products => 'المواد والمخزون',
    SheetDestination.customers => PartyKind.customer.labelAr,
    SheetDestination.suppliers => PartyKind.supplier.labelAr,
    SheetDestination.vehicles => PartyKind.vehicle.labelAr,
    SheetDestination.none => 'لا تفيد نابو',
  };

  PartyKind? get partyKind => switch (this) {
    SheetDestination.customers => PartyKind.customer,
    SheetDestination.suppliers => PartyKind.supplier,
    SheetDestination.vehicles => PartyKind.vehicle,
    _ => null,
  };
}

/// ورقة واحدة وما فهمناه منها.
class SheetPlan {
  const SheetPlan({
    required this.index,
    required this.table,
    required this.destination,
    required this.reasonAr,
    this.fieldsAr = const [],
  });

  final int index;
  final RawTable table;
  final SheetDestination destination;
  final String reasonAr;

  /// الأعمدة التي عرفناها بأسمائها في نابو.
  final List<String> fieldsAr;

  int get rowCount => table.rows.length;
}

/// عدد الأسطر بقواعد العدد: سطر واحد، سطران، 3 أسطر، 11 سطراً، 100 سطر.
String rowsAr(int n) {
  final d = _digits(n);
  if (n == 1) return 'سطر واحد';
  if (n == 2) return 'سطران';
  final r = n % 100;
  if (r >= 3 && r <= 10) return '$d أسطر';
  if (r >= 11) return '$d سطراً';
  return '$d سطر';
}

String _digits(int n) {
  final s = n.toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

abstract final class FileUnderstanding {
  static const _strong = 0.7;

  static List<SheetPlan> of(ImportFileContent file) => [
    for (var i = 0; i < file.tables.length; i++)
      sheet(
        file.tables[i],
        index: i,
        fileName: file.fileName,
        contacts: file.kind == ImportFileKind.vcard,
      ),
  ];

  static SheetPlan sheet(
    RawTable t, {
    int index = 0,
    String fileName = '',
    bool contacts = false,
  }) {
    SheetPlan none(String why) => SheetPlan(
      index: index,
      table: t,
      destination: SheetDestination.none,
      reasonAr: why,
    );
    if (t.rows.isEmpty) return none('ورقة فارغة.');
    if (t.headers.length == 1 && t.headers.first == 'النص') {
      return none(
        'نص حر بلا أعمدة (${rowsAr(t.rows.length)}). إن كان فيه ديون أو أسعار '
        'فاحفظه PDF أو صوّره، ونابو يقرؤه من «صفحات الدفتر».',
      );
    }
    if (contacts) {
      final m = PartyMapper.suggest(PartyKind.customer, t);
      return SheetPlan(
        index: index,
        table: t,
        destination: SheetDestination.customers,
        reasonAr: 'جهات اتصال من الهاتف: تُضاف زبائن بأسمائهم وأرقامهم.',
        fieldsAr: [
          for (final f in m.fields.keys) PartyKind.customer.labelOf(f),
        ],
      );
    }

    final headersNorm = t.headers.map(normalizeArabicSearchText).join(' ');
    final context = normalizeArabicSearchText('${t.name} $fileName');

    // المواد
    final pm = ColumnMapper.suggest(t);
    const productOnly = [
      ProductField.barcode,
      ProductField.buyPrice,
      ProductField.sellPrice,
      ProductField.qty,
      ProductField.category,
      ProductField.pack,
      ProductField.packSize,
      ProductField.packPrice,
      ProductField.minQty,
      ProductField.unit,
    ];
    var productScore = 0.0;
    for (final f in productOnly) {
      final m = pm.fields[f];
      if (m != null && m.confidence >= _strong) productScore += 1;
    }
    final hasProductName = pm.fields[ProductField.name] != null;
    if (RegExp(
      r'ماده|منتج|صنف|سلعه|بضاعه|item|product',
    ).hasMatch(headersNorm)) {
      productScore += 1;
    }

    // الزبائن والموردون
    final cm = PartyMapper.suggest(PartyKind.customer, t);
    var partyScore = 0.0;
    for (final f in const [
      PartyField.phone,
      PartyField.phone2,
      PartyField.address,
      PartyField.balance,
    ]) {
      final m = cm.fields[f];
      // الهاتف المعروف من شكل الأرقام (0.5) يكفي: القيم نفسها هواتف.
      final need = f == PartyField.phone ? 0.5 : _strong;
      if (m != null && m.confidence >= need) partyScore += 1;
    }
    final hasPartyName = cm.fields[PartyField.name] != null;
    if (RegExp(
      r'زبون|زباين|زبائن|عميل|عملاء|مورد|مجهز|customer|client|supplier|vendor',
    ).hasMatch(headersNorm)) {
      partyScore += 1;
    }

    // السيارات
    final vm = PartyMapper.suggest(PartyKind.vehicle, t);
    final plate = vm.fields[PartyField.plate];
    var vehicleScore = 0.0;
    if (plate != null && plate.confidence >= _strong) {
      vehicleScore = 2;
      for (final f in const [
        PartyField.carName,
        PartyField.carModel,
        PartyField.engineSize,
        PartyField.odometer,
      ]) {
        final m = vm.fields[f];
        if (m != null && m.confidence >= _strong) vehicleScore += 1;
      }
    }

    if (vehicleScore >= 2 && vehicleScore >= productScore) {
      return SheetPlan(
        index: index,
        table: t,
        destination: SheetDestination.vehicles,
        reasonAr: 'فيها أرقام لوحات السيارات.',
        fieldsAr: [
          for (final f in vm.fields.keys) PartyKind.vehicle.labelOf(f),
        ],
      );
    }
    if (hasProductName && productScore >= 1 && productScore >= partyScore) {
      return SheetPlan(
        index: index,
        table: t,
        destination: SheetDestination.products,
        reasonAr: 'فيها أسماء مواد مع أسعار أو باركود أو كميات.',
        fieldsAr: [for (final f in pm.fields.keys) f.labelAr],
      );
    }
    if (hasPartyName && partyScore >= 1) {
      // «له علينا» و«المستحق» رصيد مورد؛ «الشركة» اسم مورد عادة.
      final supplierWords = RegExp(
        r'مورد|مجهز|شركه|شركات|له علينا|مستحق|supplier|vendor',
      );
      final customerWords = RegExp(
        r'زبون|زباين|زبائن|عميل|عملاء|customer|client',
      );
      final supplier =
          (supplierWords.hasMatch(headersNorm) ||
              supplierWords.hasMatch(context)) &&
          !customerWords.hasMatch(headersNorm);
      final kind = supplier ? PartyKind.supplier : PartyKind.customer;
      final m = supplier ? PartyMapper.suggest(kind, t) : cm;
      final withBalance = m.fields.containsKey(PartyField.balance);
      return SheetPlan(
        index: index,
        table: t,
        destination: supplier
            ? SheetDestination.suppliers
            : SheetDestination.customers,
        reasonAr: supplier
            ? (withBalance
                  ? 'أسماء موردين مع ما لهم علينا.'
                  : 'أسماء موردين مع هواتفهم.')
            : (withBalance
                  ? 'أسماء زبائن مع ديونهم.'
                  : 'أسماء زبائن مع هواتفهم.'),
        fieldsAr: [for (final f in m.fields.keys) kind.labelOf(f)],
      );
    }
    return none(
      hasProductName || hasPartyName
          ? 'فيها أسماء فقط بلا أسعار ولا هواتف ولا ديون. افتحها يدوياً إن كانت مهمة.'
          : 'أعمدتها لا تشبه المواد ولا الزبائن ولا الموردين (قد تكون تقريراً أو ملاحظات).',
    );
  }
}
