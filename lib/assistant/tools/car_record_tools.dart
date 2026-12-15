import '../../printing/car_sticker.dart';
import '../../printing/car_sticker_auto.dart';
import '../../printing/car_sticker_printer.dart';
import '../../printing/public_car.dart';
import '../../printing/receipt_model.dart';
import '../../services/database_helper.dart';
import '../../services/permission_service.dart';
import '../../services/print_settings_repository.dart';
import '../../services/tenant_context_service.dart';
import '../../verticals/oil_change/services/vehicle_registry.dart';
import '../assistant_tool.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// سجل السيارة برمز QR من المساعد (docs/specs/car_qr_record_plan_ar.md):
/// «شنو رابط سجل سيارة …» يقرأ الرابط، و«اطبع ملصق سيارة …» ببطاقة تأكيد.
List<AssistantTool> buildCarRecordTools({
  CarRecordBackend backend = const ServiceCarRecordBackend(),
}) => [CarRecordLinkTool(backend), ProposeCarStickerTool(backend)];

const carRecordToolNames = {'car_record_link', 'propose_car_sticker'};

const _perm = [PermissionKeys.printingAccess];

/// السيارة كما يحتاجها السجل.
typedef CarRef = ({String gid, String plate});

/// ما تحتاجه الأدوات، ليُختبر بلا جهاز.
abstract class CarRecordBackend {
  const CarRecordBackend();
  Future<CarRef?> findCar(String plate);
  Future<String?> tokenFor(String gid);
  Future<bool> featureOn();
  Future<bool> printerReady();

  /// يطبع على طابعة الملصقات، أو يفتح ملف PDF للمشاركة إن لم تُربط طابعة.
  /// يعيد رسالة الخطأ أو null.
  Future<String?> printSticker(CarRef car);
}

class ServiceCarRecordBackend extends CarRecordBackend {
  const ServiceCarRecordBackend();

  @override
  Future<CarRef?> findCar(String plate) async {
    final db = await DatabaseHelper().database;
    final tenant = TenantContextService.instance.activeTenantId;
    final v = await VehicleRegistry.findByPlate(db, tenant, plate);
    if (v == null) return null;
    final gid = (v['global_id'] ?? '').toString();
    if (gid.isEmpty) return null;
    return (gid: gid, plate: (v['plate_display'] ?? plate).toString());
  }

  @override
  Future<String?> tokenFor(String gid) async {
    final local = await CarPublicLinks.tokenFor(gid);
    if (local != null) return local;
    return switch (await CarPublicLinks.stickerState(gid)) {
      CarStickerState.has => CarPublicLinks.tokenFor(gid),
      _ => null,
    };
  }

  @override
  Future<bool> featureOn() async {
    final s = await PrintSettingsRepository.instance.load();
    return ReceiptTemplates(s.receiptTemplates).carRecord.enabled;
  }

  @override
  Future<bool> printerReady() async =>
      (await LabelPrinterConnection.load()).isConfigured;

  @override
  Future<String?> printSticker(CarRef car) async {
    final settings = await PrintSettingsRepository.instance.load();
    final conn = await LabelPrinterConnection.load();
    if (conn.isConfigured) {
      final r = await CarStickerJob.print(
        vehicleGid: car.gid,
        plate: car.plate,
        settings: settings,
        conn: conn,
      );
      return r.ok ? null : (r.message ?? 'تعذّرت طباعة الملصق.');
    }
    final token = await CarPublicLinks.ensureToken(car.gid);
    await CarPublicLinks.publishNow(car.gid);
    await CarStickerPrinter.sharePdf(
      CarStickerData(
        url: PublicCarLink.url(token),
        storeName: settings.storeTitleLine.trim(),
        plate: car.plate,
        logoBytes: settings.storeLogoBytes,
      ),
      ReceiptTemplates(settings.receiptTemplates).stickerDesign,
    );
    return null;
  }
}

String? _plate(Map<String, Object?> args) {
  final t = args['plate']?.toString().trim();
  return t == null || t.isEmpty ? null : t;
}

/// «شنو رابط سجل سيارة 12345؟»: الرابط إن كان للسيارة ملصق.
class CarRecordLinkTool extends AssistantTool {
  const CarRecordLinkTool(this.b);
  final CarRecordBackend b;

  @override
  String get name => 'car_record_link';
  @override
  bool get guideLevel => true;
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {
    'plate': AssistantArgSpec(AssistantArgType.string, required: true),
  };

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    final plate = _plate(args);
    if (plate == null) {
      return AssistantToolResult.failure(name, 'bad_args:missing_plate');
    }
    try {
      final car = await b.findCar(plate);
      if (car == null) {
        return AssistantToolResult.success(name, [
          {'plate': plate, 'car_not_found': true},
        ]);
      }
      final token = await b.tokenFor(car.gid);
      if (token == null) {
        return AssistantToolResult.success(name, [
          {
            'plate': car.plate,
            'no_sticker_yet': true,
            'hint': 'السجل يُنشأ أول ما يُطبع ملصقها (propose_car_sticker)',
          },
        ]);
      }
      return AssistantToolResult.success(name, [
        {'plate': car.plate, 'link': PublicCarLink.url(token)},
      ], source: 'من ملصق السيارة');
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

/// «اطبع ملصق سيارة 12345»: بطاقة تأكيد ثم طباعة (أو PDF إن لا طابعة).
class ProposeCarStickerTool extends AssistantTool {
  const ProposeCarStickerTool(this.b);
  final CarRecordBackend b;

  @override
  String get name => 'propose_car_sticker';
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {
    'plate': AssistantArgSpec(AssistantArgType.string, required: true),
  };

  @override
  Future<AssistantToolResult> run(
    Map<String, Object?> args,
    AssistantToolContext ctx,
  ) async {
    final plate = _plate(args);
    if (plate == null) {
      return AssistantToolResult.failure(name, 'bad_args:missing_plate');
    }
    try {
      final car = await b.findCar(plate);
      if (car == null) {
        return AssistantToolResult.success(name, [
          {'plate': plate, 'car_not_found': true},
        ]);
      }
      final printer = await b.printerReady();
      final hasSticker = await b.tokenFor(car.gid) != null;
      final actionId = AssistantActions.register(
        (_) => b.printSticker(car),
        repeatable: true,
        label: 'ملصق سيارة ${car.plate}',
      );
      final row = {
        'plate': car.plate,
        'output': printer ? 'طابعة الملصقات' : 'ملف PDF للمشاركة',
        'same_code_as_before': hasSticker,
        if (!await b.featureOn())
          'feature_off_note':
              'الطباعة التلقائية بعد البيع مطفأة؛ هذا الملصق وحده',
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
