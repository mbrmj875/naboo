import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/assistant_tool_registry.dart';
import 'package:naboo/assistant/assistant_tool_result.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/exec/assistant_settings_catalog.dart';
import 'package:naboo/assistant/tools/car_record_tools.dart';
import 'package:naboo/printing/car_sticker.dart';
import 'package:naboo/printing/printer_connection.dart';
import 'package:naboo/printing/public_car.dart';
import 'package:naboo/printing/receipt_model.dart';

bool _none(String _) => false;

class _Fake extends CarRecordBackend {
  String? token;
  bool printer = true;
  bool feature = false;
  final printed = <String>[];

  @override
  Future<CarRef?> findCar(String plate) async => plate.contains('12345')
      ? (gid: 'veh-1-12345', plate: 'بصرة 12345')
      : null;
  @override
  Future<String?> tokenFor(String gid) async => token;
  @override
  Future<bool> featureOn() async => feature;
  @override
  Future<bool> printerReady() async => printer;
  @override
  Future<String?> printSticker(CarRef car) async {
    printed.add(car.gid);
    return null;
  }

  LabelPrinterConnection setup = const LabelPrinterConnection();
  int calibrations = 0;
  @override
  Future<LabelPrinterConnection> labelSetup() async => setup;
  @override
  Future<void> saveLabelSetup(LabelPrinterConnection c) async => setup = c;
  @override
  Future<String?> printCalibration() async {
    calibrations++;
    return null;
  }
}

void main() {
  group('CarRecordSettings', () {
    test('مطفأة افتراضياً، والتلقائي في أول زيارة مفعّل', () {
      final s = ReceiptTemplates(const {}).carRecord;
      expect(s.enabled, isFalse);
      expect(s.autoFirstVisit, isTrue);
    });

    test('تُحفظ بجانب تصميم الملصق ولا تمسّه', () {
      final t = ReceiptTemplates(const {
        '_sticker': {'caption': 'x'},
      });
      final raw = t.withCarRecord(
        const CarRecordSettings(enabled: true, autoFirstVisit: false),
      );
      expect(raw['_sticker'], {'caption': 'x'});
      final back = ReceiptTemplates(raw).carRecord;
      expect(back.enabled, isTrue);
      expect(back.autoFirstVisit, isFalse);
    });
  });

  group('CarStickerRule', () {
    CarStickerAction d({
      bool enabled = true,
      bool auto = true,
      bool printer = true,
      bool newSale = true,
      bool fromSticker = false,
      CarStickerState state = CarStickerState.none,
      int earlier = 0,
    }) => CarStickerRule.decide(
      settings: (enabled: enabled, autoFirstVisit: auto),
      printerReady: printer,
      newSale: newSale,
      openedFromSticker: fromSticker,
      state: state,
      earlierVisits: earlier,
    );

    test('الميزة مطفأة أو لا طابعة أو تعديل: لا شيء', () {
      expect(d(enabled: false), CarStickerAction.none);
      expect(d(printer: false), CarStickerAction.none);
      expect(d(newSale: false), CarStickerAction.none);
    });

    test('أول زيارة: تُطبع تلقائياً، أو يُسأل إن أُطفئ التلقائي', () {
      expect(d(), CarStickerAction.print);
      expect(d(auto: false), CarStickerAction.ask);
    });

    test('لها ملصق: لا شيء إن فُتحت منه، وإلا يُسأل (ربما ضاع)', () {
      expect(
        d(state: CarStickerState.has, fromSticker: true),
        CarStickerAction.none,
      );
      expect(d(state: CarStickerState.has), CarStickerAction.ask);
    });

    test('بلا إنترنت: أول زيارة كالعادة، وسيارة قديمة يُسأل عنها', () {
      expect(d(state: CarStickerState.unknown), CarStickerAction.print);
      expect(
        d(state: CarStickerState.unknown, earlier: 2),
        CarStickerAction.ask,
      );
    });
  });

  group('أدوات المساعد', () {
    late _Fake fake;
    late AssistantToolRegistry reg;
    final owner = const AssistantToolContext(
      isOwner: true,
      can: _none,
      level: AssistantLevel.full,
    ).forTurn('t');

    setUp(() {
      fake = _Fake();
      reg = AssistantToolRegistry(tools: buildCarRecordTools(backend: fake));
    });

    test('الأسماء كما في الخادم', () {
      expect(reg.names.toSet(), carRecordToolNames);
    });

    test('الرابط: موجود، أو لا ملصق بعد، أو لا سيارة', () async {
      var r = await reg.execute('car_record_link', {'plate': '12345'}, owner);
      expect(r.rows.single['no_sticker_yet'], isTrue);
      fake.token = 'Abcdefghijklmnopqrstuv';
      r = await reg.execute('car_record_link', {'plate': '12345'}, owner);
      expect(
        r.rows.single['link'],
        PublicCarLink.url('Abcdefghijklmnopqrstuv'),
      );
      r = await reg.execute('car_record_link', {'plate': '999'}, owner);
      expect(r.rows.single['car_not_found'], isTrue);
    });

    test('الطباعة ببطاقة فقط، وتُنفّذ عند الضغط', () async {
      fake.printer = false;
      final r = await reg.execute('propose_car_sticker', {
        'plate': '12345',
      }, owner);
      final row = r.rows.single;
      expect(row['output'], 'ملف PDF للمشاركة');
      expect(row['feature_off_note'], isNotNull);
      expect(fake.printed, isEmpty);
      await AssistantActions.run(r.extra['action_id'] as String);
      expect(fake.printed, ['veh-1-12345']);
    });

    test('ملصق القياس: بطاقة طباعة، ثم الجواب يضبط الاتجاه مع تراجع', () async {
      fake.setup = const LabelPrinterConnection(
        type: PrinterType.lan,
        lanHost: '192.168.1.9',
      );
      final p = await reg.execute('propose_sticker_calibration', {}, owner);
      await AssistantActions.run(p.extra['action_id'] as String);
      expect(fake.calibrations, 1);
      final r = await reg.execute('propose_sticker_calibration', {
        'result': 'points_right',
      }, owner);
      expect(fake.setup.turns, 0);
      await AssistantActions.run(r.extra['action_id'] as String);
      expect(fake.setup.turns, 3);
      await AssistantActions.undo(r.extra['action_id'] as String);
      expect(fake.setup.turns, 0);
      final spans = await reg.execute('propose_sticker_calibration', {
        'result': 'spans',
      }, owner);
      await AssistantActions.run(spans.extra['action_id'] as String);
      expect(fake.setup.media, LabelMedia.gap);
    });

    test('ملصق القياس بلا طابعة ملصقات: يقول ذلك', () async {
      fake.setup = const LabelPrinterConnection();
      final r = await reg.execute('propose_sticker_calibration', {}, owner);
      expect(r.rows.single['no_label_printer'], isTrue);
    });

    test('بلا لوحة: خطأ', () async {
      final r = await reg.execute('propose_car_sticker', {}, owner);
      expect(r, isA<AssistantToolResult>());
      expect(r.rows, isEmpty);
    });
  });

  test('مفاتيح الإعداد في الكتالوج للمالك', () {
    for (final k in [
      AssistantSettingsCatalog.carRecordQr,
      AssistantSettingsCatalog.carRecordAutoFirst,
    ]) {
      final s = AssistantSettingsCatalog.byKey(k)!;
      expect(s.ownerOnly, isTrue);
      expect(s.parse('شغّل'), isTrue);
    }
  });
}
