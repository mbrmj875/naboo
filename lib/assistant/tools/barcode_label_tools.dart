import '../../models/print_settings_data.dart';
import '../../printing/barcode_label.dart';
import '../../printing/barcode_label_printer.dart';
import '../../printing/car_sticker.dart' show LabelPrinterConnection;
import '../../printing/receipt_model.dart' show ReceiptTemplates;
import '../../providers/print_settings_provider.dart';
import '../../services/barcode_label_repository.dart';
import '../../services/effective_store_branding.dart';
import '../../services/permission_service.dart';
import '../../services/print_settings_repository.dart';
import '../../services/tenant_context_service.dart';
import '../assistant_tool.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// ملصقات الباركود من المساعد (docs/specs/barcode_labels_plan_ar.md ب5):
/// «اطبع باركود للمواد اللي ما عدها»، «اطبع 10 ملصقات لكاسترول»، «اطبع
/// اللي تغيّر سعرها»، و«خلّي الملصق 40×30 اثنين بالصف بتصميم بسيط».
/// كلها ببطاقة تأكيد؛ لا طباعة ولا تغيير قبل الضغط.
List<AssistantTool> buildBarcodeLabelTools({
  BarcodeLabelBackend backend = const ServiceBarcodeLabelBackend(),
}) => [
  ProposeBarcodeLabelsTool(backend),
  ProposeBarcodeLabelSetupTool(backend),
];

const barcodeLabelToolNames = {
  'propose_barcode_labels',
  'propose_barcode_label_setup',
};

const _perm = [PermissionKeys.printingAccess];

/// منتج مختار وعدد ملصقاته.
typedef LabelPick = ({LabelProduct product, int copies});

/// ما تحتاجه الأداتان، ليُختبر بلا جهاز.
abstract class BarcodeLabelBackend {
  const BarcodeLabelBackend();

  Future<List<LabelProduct>> list(LabelTab tab, {String query = ''});
  Future<bool> printerReady();

  /// يطبع ثم (عند النجاح فقط) يثبّت الرموز ويسجّل الأسعار. يعيد الخطأ أو null.
  Future<String?> printLabels(List<LabelPick> picks, AssistantToolContext ctx);

  Future<BarcodeLabelPaper> paper();
  Future<void> savePaper(BarcodeLabelPaper p);
  Future<BarcodeLabelDesign> design();
  Future<void> saveDesign(BarcodeLabelDesign d);
}

class ServiceBarcodeLabelBackend extends BarcodeLabelBackend {
  const ServiceBarcodeLabelBackend();

  BarcodeLabelRepository get _repo => BarcodeLabelRepository(
    tenantId: TenantContextService.instance.activeTenantId,
  );

  @override
  Future<List<LabelProduct>> list(LabelTab tab, {String query = ''}) =>
      _repo.list(tab, query: query);

  @override
  Future<bool> printerReady() async =>
      (await LabelPrinterConnection.load()).isConfigured;

  Future<PrintSettingsData> _settings() async =>
      PrintSettingsProvider.current?.data ??
      await PrintSettingsRepository.instance.load();

  @override
  Future<String?> printLabels(
    List<LabelPick> picks,
    AssistantToolContext ctx,
  ) async {
    final conn = await LabelPrinterConnection.load();
    if (!conn.isConfigured) return 'لا توجد طابعة ملصقات مربوطة.';
    final repo = _repo;
    final coded = await repo.withCodes([for (final p in picks) p.product]);
    final settings = await _settings();
    PrintSettingsData branded = settings;
    try {
      branded = await EffectiveStoreBranding.resolve(
        isOwner: ctx.isOwner,
        userId: int.tryParse(ctx.userId ?? ''),
        base: settings,
      );
    } catch (_) {}
    final jobs = [
      for (var i = 0; i < coded.length; i++)
        BarcodeLabelJob(
          BarcodeLabelData(
            name: coded[i].name,
            barcode: coded[i].barcode,
            spec: coded[i].spec,
            price: coded[i].price,
            byWeight: coded[i].byWeight,
            storeName: branded.storeTitleLine.trim(),
            logoBytes: branded.storeLogoBytes,
          ),
          picks[i].copies,
        ),
    ];
    final r = await BarcodeLabelPrinter.print(
      jobs,
      ReceiptTemplates(settings.receiptTemplates).barcodeLabelDesign,
      await BarcodeLabelPaper.load(),
      conn,
    );
    if (!r.ok) return r.message ?? 'تعذرت الطباعة.';
    await repo.markPrinted(coded);
    return null;
  }

  @override
  Future<BarcodeLabelPaper> paper() => BarcodeLabelPaper.load();

  @override
  Future<void> savePaper(BarcodeLabelPaper p) => p.save();

  @override
  Future<BarcodeLabelDesign> design() async =>
      ReceiptTemplates((await _settings()).receiptTemplates).barcodeLabelDesign;

  @override
  Future<void> saveDesign(BarcodeLabelDesign d) async {
    final prov = PrintSettingsProvider.current;
    final s = prov?.data ?? await PrintSettingsRepository.instance.load();
    final next = s.copyWith(
      receiptTemplates: ReceiptTemplates(
        s.receiptTemplates,
      ).withBarcodeLabelDesign(d),
    );
    if (prov != null) {
      await prov.save(next);
    } else {
      await PrintSettingsRepository.instance.save(next);
    }
  }
}

const _noPrinter = {
  'no_label_printer': true,
  'hint': 'اربط طابعة الملصقات من الطباعة ← ملصق الباركود',
};

/// أكثر من هذا في بطاقة واحدة يُطبع من الشاشة.
const _maxProducts = 300;

class ProposeBarcodeLabelsTool extends AssistantTool {
  const ProposeBarcodeLabelsTool(this.b);
  final BarcodeLabelBackend b;

  @override
  String get name => 'propose_barcode_labels';
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {
    'mode': AssistantArgSpec(
      AssistantArgType.string,
      required: true,
      allowed: {'missing', 'price_changed', 'product'},
    ),
    'product': AssistantArgSpec(AssistantArgType.string),
    'copies': AssistantArgSpec(AssistantArgType.integer),
  };

  static String _money(double v) {
    final s = v.round().abs().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    try {
      final mode = '${args['mode'] ?? ''}';
      final copiesArg = (args['copies'] as num?)?.toInt();
      if (copiesArg != null && (copiesArg < 1 || copiesArg > 999)) {
        return AssistantToolResult.failure(name, 'bad_args:copies');
      }
      List<LabelProduct> items;
      switch (mode) {
        case 'missing':
          items = await b.list(LabelTab.missing);
        case 'price_changed':
          items = await b.list(LabelTab.priceChanged);
        case 'product':
          final q = '${args['product'] ?? ''}'.trim();
          if (q.isEmpty)
            return AssistantToolResult.failure(name, 'bad_args:product');
          final hits = await b.list(LabelTab.all, query: q);
          final exact = hits.where((p) => p.name.trim() == q).toList();
          if (exact.length == 1) {
            items = exact;
          } else if (hits.length == 1) {
            items = hits;
          } else if (hits.isEmpty) {
            return AssistantToolResult.success(name, [
              {'not_found': true, 'product': q},
            ]);
          } else {
            return AssistantToolResult.success(name, [
              {
                'ask_product': true,
                'candidates': [for (final h in hits.take(6)) h.name],
                'candidates_total': hits.length,
              },
            ]);
          }
        default:
          return AssistantToolResult.failure(name, 'bad_args:mode');
      }
      if (items.isEmpty) {
        return AssistantToolResult.success(name, [
          {'none': true, 'mode': mode},
        ]);
      }
      if (!await b.printerReady()) {
        return AssistantToolResult.success(name, [
          {..._noPrinter, 'products': items.length},
        ]);
      }
      final tooMany = items.length > _maxProducts;
      if (tooMany) items = items.take(_maxProducts).toList();
      final picks = <LabelPick>[
        for (final p in items)
          (product: p, copies: copiesArg ?? p.suggestedCopies),
      ];
      final labels = picks.fold(0, (a, p) => a + p.copies);
      final actionId = AssistantActions.register(
        (_) => b.printLabels(picks, ctx),
        label: 'ملصقات باركود',
      );
      final row = <String, Object?>{
        'mode': mode,
        'products': picks.length,
        'labels': labels,
        'items': [
          for (final p in picks.take(8))
            {
              'name': p.product.name,
              'copies': p.copies,
              'price': p.product.price,
              if (p.product.priceChanged) 'old_price': p.product.printedPrice,
            },
        ],
        'more_items': picks.length > 8 ? picks.length - 8 : 0,
        if (tooMany) 'limited_to': _maxProducts,
        'copies_from': copiesArg == null ? 'stock' : 'asked',
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(
        name,
        [row],
        extra: {
          'action_id': actionId,
          ...row,
          'lines': [
            for (final p in picks.take(8))
              '${p.product.name} × ${p.copies}'
                  '${p.product.priceChanged ? ' (${_money(p.product.printedPrice!)} ← ${_money(p.product.price)})' : ''}',
          ],
        },
      );
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

class ProposeBarcodeLabelSetupTool extends AssistantTool {
  const ProposeBarcodeLabelSetupTool(this.b);
  final BarcodeLabelBackend b;

  @override
  String get name => 'propose_barcode_label_setup';
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {
    'width_mm': AssistantArgSpec(AssistantArgType.number),
    'height_mm': AssistantArgSpec(AssistantArgType.number),
    'per_row': AssistantArgSpec(AssistantArgType.integer),
    'style': AssistantArgSpec(
      AssistantArgType.string,
      allowed: {'classic', 'priceTag', 'band', 'minimal'},
    ),
    'show_logo': AssistantArgSpec(AssistantArgType.boolean),
    'show_store': AssistantArgSpec(AssistantArgType.boolean),
    'show_name': AssistantArgSpec(AssistantArgType.boolean),
    'show_spec': AssistantArgSpec(AssistantArgType.boolean),
    'show_price': AssistantArgSpec(AssistantArgType.boolean),
  };

  static Map<String, Object?> describe(
    BarcodeLabelPaper p,
    BarcodeLabelDesign d,
  ) => {
    'size': p.label,
    'per_row': p.perRow,
    'style': d.style.label,
    'shows': [
      if (d.showLogo) 'الشعار',
      if (d.showStore) 'اسم المحل',
      if (d.showName) 'اسم المنتج',
      if (d.showSpec) 'اللزوجة/الحجم',
      if (d.showPrice) 'السعر',
    ].join('، '),
  };

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    try {
      final paper = await b.paper();
      final design = await b.design();
      final w = (args['width_mm'] as num?)?.toDouble();
      final h = (args['height_mm'] as num?)?.toDouble();
      for (final v in [w, h]) {
        if (v != null &&
            (v < BarcodeLabelPaper.minMm || v > BarcodeLabelPaper.maxMm)) {
          return AssistantToolResult.failure(name, 'bad_args:size');
        }
      }
      final perRow = (args['per_row'] as num?)?.toInt();
      if (perRow != null && (perRow < 1 || perRow > 3)) {
        return AssistantToolResult.failure(name, 'bad_args:per_row');
      }
      final styleName = args['style']?.toString();
      final style = styleName == null
          ? null
          : BarcodeLabelStyle.values
                .where((s) => s.name == styleName)
                .firstOrNull;
      bool? flag(String k) => args[k] is bool ? args[k] as bool : null;

      final nextPaper = paper.copyWith(widthMm: w, heightMm: h, perRow: perRow);
      final nextDesign = design.copyWith(
        style: style,
        showLogo: flag('show_logo'),
        showStore: flag('show_store'),
        showName: flag('show_name'),
        showSpec: flag('show_spec'),
        showPrice: flag('show_price'),
      );
      final before = describe(paper, design);
      final after = describe(nextPaper, nextDesign);
      final paperSame =
          nextPaper.toJson().toString() == paper.toJson().toString();
      final designSame = nextDesign == design;
      if (paperSame && designSame) {
        return AssistantToolResult.success(name, [
          {
            'unchanged': true,
            'current': before,
            'sizes': [
              for (final s in BarcodeLabelPaper.presets)
                '${s.$1.toInt()}×${s.$2.toInt()}',
            ],
            'styles': {
              for (final s in BarcodeLabelStyle.values) s.name: s.label,
            },
          },
        ]);
      }
      final actionId = AssistantActions.register(
        (_) async {
          if (!paperSame) await b.savePaper(nextPaper);
          if (!designSame) await b.saveDesign(nextDesign);
          return null;
        },
        undo: () async {
          if (!paperSame) await b.savePaper(paper);
          if (!designSame) await b.saveDesign(design);
          return null;
        },
        label: 'ضبط ملصق الباركود',
      );
      final row = {
        'before': before,
        'after': after,
        'paper_is_this_device_only': !paperSame,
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
