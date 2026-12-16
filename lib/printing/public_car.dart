/// سجل السيارة للزبون: `https://naboo.fun/c/{token}` (خطة سجل السيارة،
/// المرحلة 1: docs/specs/car_qr_record_plan_ar.md).
///
/// - الرمز عشوائي (22 حرفاً ≈ 131 بت) يولّده الجهاز، فيُطبع حتى بلا إنترنت.
/// - الرابط لا يحمل معرّف السيارة أبداً: المعرّف فيه رقم اللوحة.
/// - النسخة المرفوعة بلا اسم الزبون ولا رقمه ولا أسعار ولا اسم موظف، واللوحة
///   مخفي وسطها. الخادم يرفض أي مفتاح علوي غير المسموح به.
/// - لا يُرفع شيء لسيارة ليس لها ملصق.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/print_settings_data.dart';
import '../services/database_helper.dart';
import '../services/print_settings_repository.dart';
import '../services/service_order_kinds.dart';
import '../services/tenant_context_service.dart';
import '../utils/app_logger.dart';
import '../utils/iraqi_phone.dart';
import '../verticals/oil_change/services/vehicle_registry.dart';
import '../verticals/oil_change/utils/oil_change_filter_format.dart';
import '../verticals/oil_change/utils/oil_odometer_unit.dart';
import 'public_receipt.dart';
import 'receipt_design.dart';
import 'receipt_model.dart';

abstract final class PublicCarLink {
  static const host = 'naboo.fun';
  static final _token = RegExp(r'^[A-Za-z0-9]{22,64}$');

  static String newToken() => PublicReceiptLink.newToken();

  static String url(String token) => 'https://$host/c/$token';

  static bool isToken(String? s) => s != null && _token.hasMatch(s);

  /// الرمز من `https://naboo.fun/c/{token}`، وإلا null.
  static String? parse(Uri uri) {
    if (uri.scheme != 'https' && uri.scheme != 'http') return null;
    final h = uri.host.toLowerCase();
    if (h != host && h != 'www.$host') return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length != 2 || segs[0] != 'c' || !isToken(segs[1])) return null;
    return segs[1];
  }
}

/// النسخة التي تعرضها الصفحة.
abstract final class CarPublicSnapshot {
  static const maxVisits = 20;
  static const _maxText = 80;

  static String _s(Object? v) {
    final t = (v ?? '').toString().trim();
    return t.length > _maxText ? '${t.substring(0, _maxText - 1)}…' : t;
  }

  static int? _int(Object? v) {
    if (v is num) return v.toInt();
    final digits = _s(v).replaceAllMapped(
      RegExp('[٠-٩]'),
      (m) => '${m[0]!.codeUnitAt(0) - 0x0660}',
    );
    return int.tryParse(digits.replaceAll(RegExp(r'[^0-9]'), ''));
  }

  static String _hex(int argb) =>
      '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// يخفي وسط كل رقم طويل في اللوحة: «بصرة 123456 أ» → «بصرة 12•••6 أ».
  static String maskPlate(String plate) {
    final western = plate.replaceAllMapped(
      RegExp('[٠-٩]'),
      (m) => '${m[0]!.codeUnitAt(0) - 0x0660}',
    );
    return western.trim().replaceAllMapped(RegExp(r'\d{3,}'), (m) {
      final d = m[0]!;
      return d.length == 3
          ? '${d[0]}••'
          : '${d.substring(0, 2)}•••${d[d.length - 1]}';
    });
  }

  static String _join(Iterable<Object?> parts) =>
      parts.map(_s).where((p) => p.isNotEmpty).join(' ');

  static bool _flag(Object? v) => v == 1 || v == true || v == '1';

  static String? _hydraulic(Map<String, dynamic> o, String prefix) {
    if (_flag(o['${prefix}CustomerProvided'])) return 'من العميل';
    final t = _join([
      o['${prefix}Type'],
      o['${prefix}Grade'],
      o['${prefix}Size'],
    ]);
    return t.isEmpty ? null : t;
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static Map<String, dynamic> _visit(Map<String, dynamic> o) {
    final wash = ServiceOrderKinds.isCarWash(o);
    final at = DateTime.tryParse(_s(o['createdAt']));
    final oil = _join([o['oilType'], o['oilViscosity'], o['oilSize']]);
    final filters = [
      for (final f in oilFilterLinesFromRow(o))
        if (_s(f).isNotEmpty) _s(f),
    ];
    final km = _int(o['odometerCurrent']);
    return {
      'kind': wash ? 'wash' : 'oil',
      if (at != null) 'date': _day(at.toLocal()),
      if (km != null && km > 0) 'km': km,
      if (km != null && km > 0) 'unit': OilOdometerUnit.labelOf(o),
      if (oil.isNotEmpty)
        'oil': oil
      else if (_flag(o['oilCustomerProvided']))
        'oil': 'من العميل',
      'gear': ?_hydraulic(o, 'hydraulic'),
      'power': ?_hydraulic(o, 'powerHydraulic'),
      if (filters.isNotEmpty) 'filters': filters,
    };
  }

  /// [visitsNewestFirst] من `VehicleRegistry.visits` (بلا الملغاة والمعلّقة).
  static Map<String, dynamic> build({
    required Map<String, dynamic> vehicle,
    required List<Map<String, dynamic>> visitsNewestFirst,
    required PrintSettingsData settings,
    ReceiptDesign? design,
  }) {
    final pal = (design ?? const ReceiptDesign()).palette;
    final phones = [
      for (final p in settings.storePhones)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    Map<String, dynamic>? next;
    for (final o in visitsNewestFirst) {
      if (ServiceOrderKinds.isCarWash(o)) continue;
      final n = _int(o['odometerNext']);
      if (n != null && n > 0) {
        next = {'km': n, 'unit': OilOdometerUnit.labelOf(o)};
      }
      // آخر غيار فقط: إن لم يُكتب فيه الغيار القادم فلا نأخذه من غيار أقدم.
      break;
    }
    final car = {
      'name': ?_nonEmpty(vehicle['name']),
      'model': ?_nonEmpty(vehicle['model']),
      'engine': ?_nonEmpty(vehicle['engine_size']),
    };
    final plate = maskPlate(_s(vehicle['plate_display']));
    return {
      'v': 1,
      'car': car,
      if (plate.isNotEmpty) 'plate': plate,
      'next': ?next,
      'visits': [for (final o in visitsNewestFirst.take(maxVisits)) _visit(o)],
      'store': {
        'name': _s(settings.storeTitleLine),
        if (_s(settings.storeAddress).isNotEmpty)
          'address': _s(settings.storeAddress),
        if (phones.isNotEmpty) 'phone': IraqiPhone.pretty(phones.first),
        'whatsapp': ?PublicReceiptSnapshot.whatsappNumber(phones),
        'logo': ?logoDataUri(settings),
      },
      'colors': {
        'accent': _hex(pal.accent),
        'onAccent': _hex(pal.of(ReceiptColorSlot.onAccent)),
      },
    };
  }

  static String? _nonEmpty(Object? v) {
    final s = _s(v);
    return s.isEmpty ? null : s;
  }

  /// أكبر حجم للشعار داخل النسخة (الخادم يقبل 32 ك.ب للنسخة كلها).
  static const maxLogoBytes = 12 * 1024;
  static String? _logoKey;
  static String? _logoUri;

  /// شعار المحل مصغّراً كـ `data:image/png;base64,…`، أو null إن لم يوجد
  /// أو تعذّر تصغيره تحت [maxLogoBytes].
  static String? logoDataUri(PrintSettingsData settings) {
    final raw = settings.storeLogoBase64.trim();
    if (raw.isEmpty) return null;
    if (raw == _logoKey) return _logoUri;
    String? uri;
    try {
      final bytes = settings.storeLogoBytes;
      final src = bytes == null ? null : img.decodeImage(bytes);
      if (src != null && src.width > 0 && src.height > 0) {
        for (final side in const [192, 144, 112, 96]) {
          final big = src.width > src.height ? src.width : src.height;
          final im = big > side
              ? img.copyResize(
                  src,
                  width: src.width >= src.height ? side : null,
                  height: src.height > src.width ? side : null,
                  interpolation: img.Interpolation.average,
                )
              : src;
          final png = img.encodePng(im, level: 9);
          if (png.length <= maxLogoBytes) {
            uri = 'data:image/png;base64,${base64Encode(png)}';
            break;
          }
        }
        // شعار مصوَّر لا يصغر بـ PNG: JPEG على خلفية بيضاء (لوحة الصفحة بيضاء).
        if (uri == null) {
          final im = img.copyResize(
            src,
            width: src.width >= src.height ? 160 : null,
            height: src.height > src.width ? 160 : null,
            interpolation: img.Interpolation.average,
          );
          final flat = img.Image(width: im.width, height: im.height)
            ..clear(img.ColorRgb8(255, 255, 255));
          img.compositeImage(flat, im);
          final jpg = img.encodeJpg(flat, quality: 82);
          if (jpg.length <= maxLogoBytes) {
            uri = 'data:image/jpeg;base64,${base64Encode(jpg)}';
          }
        }
      }
    } catch (e) {
      AppLogger.warn('CarPublicSnapshot', 'logo: $e');
    }
    _logoKey = raw;
    _logoUri = uri;
    return uri;
  }
}

enum CarStickerState { has, none, unknown }

/// ماذا يحدث بعد حفظ بطاقة غيار (خطة سجل السيارة 3.5).
enum CarStickerAction { none, print, ask }

abstract final class CarStickerRule {
  /// - الميزة مطفأة، أو لا طابعة ملصقات، أو ليست بيعاً جديداً: لا شيء.
  /// - للسيارة ملصق: فُتحت بمسحه = لا شيء؛ كُتبت لوحتها باليد = سؤال.
  /// - بلا ملصق مؤكد: طباعة تلقائية (أو سؤال إن أُطفئت التلقائية).
  /// - لا يُعرف (بلا إنترنت): أول زيارة = كالسابق؛ لها زيارات = سؤال.
  static CarStickerAction decide({
    required CarRecordSettingsView settings,
    required bool printerReady,
    required bool newSale,
    required bool openedFromSticker,
    required CarStickerState state,
    required int earlierVisits,
  }) {
    if (!settings.enabled || !printerReady || !newSale) {
      return CarStickerAction.none;
    }
    final first = settings.autoFirstVisit
        ? CarStickerAction.print
        : CarStickerAction.ask;
    return switch (state) {
      CarStickerState.has =>
        openedFromSticker ? CarStickerAction.none : CarStickerAction.ask,
      CarStickerState.none => first,
      CarStickerState.unknown =>
        earlierVisits > 0 ? CarStickerAction.ask : first,
    };
  }
}

/// ما يحتاجه [CarStickerRule] من إعداد المحل.
typedef CarRecordSettingsView = ({bool enabled, bool autoFirstVisit});

/// رموز السيارات على هذا الجهاز ورفع سجلها للخادم.
abstract final class CarPublicLinks {
  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS car_public_links (
        token TEXT PRIMARY KEY,
        vehicle_gid TEXT NOT NULL,
        tenant_id INTEGER NOT NULL DEFAULT 1,
        snapshot TEXT NOT NULL DEFAULT '',
        uploaded INTEGER NOT NULL DEFAULT 0,
        revoked INTEGER NOT NULL DEFAULT 0,
        printed_at TEXT,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_car_public_links_gid '
      'ON car_public_links(vehicle_gid)',
    );
  }

  // ------------------------------------------------------------ للاختبارات
  @visibleForTesting
  static Future<Database> Function() database = () => DatabaseHelper().database;
  @visibleForTesting
  static Future<dynamic> Function(String fn, Map<String, dynamic> params) rpc =
      (fn, params) => Supabase.instance.client
          .rpc(fn, params: params)
          .timeout(const Duration(seconds: 10));
  @visibleForTesting
  static int Function() tenant = () {
    try {
      return TenantContextService.instance.activeTenantId;
    } catch (_) {
      return 1;
    }
  };

  /// يبني النسخة الحالية للسيارة، أو null إن لم تُعرف.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(String gid) snapshotOf =
      _snapshotOf;

  static Future<Map<String, dynamic>?> _snapshotOf(String gid) async {
    final db = await database();
    final tid = tenant();
    final v = await VehicleRegistry.getByGlobalId(db, tid, gid);
    if (v == null) return null;
    final visits = await VehicleRegistry.visits(db, tid, gid);
    // بيانات المحل نفسه (لا فرع الموظف): السجل للمحل كله.
    final settings = await PrintSettingsRepository.instance.load();
    return CarPublicSnapshot.build(
      vehicle: v,
      visitsNewestFirst: visits,
      settings: settings,
      design: ReceiptTemplates(
        settings.receiptTemplates,
      ).designFor(ReceiptKind.oilChange),
    );
  }

  static Future<Database> _db() async {
    final db = await database();
    await ensureSchema(db);
    return db;
  }

  /// الرمز الساري للسيارة على هذا الجهاز (أقدم رمز غير مُبطل)، أو null.
  static Future<String?> tokenFor(String gid) async {
    final db = await _db();
    final rows = await db.query(
      'car_public_links',
      columns: ['token'],
      where: 'vehicle_gid = ? AND revoked = 0',
      whereArgs: [gid],
      orderBy: 'created_at, token',
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['token'] as String;
  }

  /// رمز ملصق سيارة فاتورة غيار (لزر «سجل سيارتك» في صفحة الفاتورة).
  /// لا يصنع رمزاً: سيارة بلا ملصق = null.
  static Future<String?> tokenForInvoice(int invoiceId) async {
    if (invoiceId <= 0) return null;
    final db = await _db();
    final rows = await db.rawQuery(
      'SELECT vehicle_global_id FROM service_orders '
      'WHERE invoiceId = ? AND vehicle_global_id IS NOT NULL '
      "AND vehicle_global_id != '' ORDER BY id DESC LIMIT 1",
      [invoiceId],
    );
    if (rows.isEmpty) return null;
    return tokenFor(rows.first['vehicle_global_id'] as String);
  }

  static Future<void> _remember(
    DatabaseExecutor db,
    String token,
    String gid,
  ) async {
    await db.insert('car_public_links', {
      'token': token,
      'vehicle_gid': gid,
      'tenant_id': tenant(),
      'snapshot': '',
      'uploaded': 0,
      'revoked': 0,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// رمز السيارة للطباعة: من الجهاز، أو من الخادم (ملصق طُبع على جهاز آخر)،
  /// أو رمز جديد. بلا إنترنت يُصنع رمز جديد؛ الخادم يوحّد الرموز لاحقاً.
  static Future<String> ensureToken(String gid) async {
    final local = await tokenFor(gid);
    if (local != null) return local;
    final db = await _db();
    try {
      final r = await rpc('car_token_for_vehicle', {'p_vehicle_gid': gid});
      if (r is String && PublicCarLink.isToken(r)) {
        await _remember(db, r, gid);
        return r;
      }
    } catch (e) {
      AppLogger.warn('CarPublicLinks', 'ensureToken server: $e');
    }
    final token = PublicCarLink.newToken();
    await _remember(db, token, gid);
    return token;
  }

  /// يعيد بناء سجل السيارة ويرفعه، فقط إن كان لها ملصق. لا يرمي أبداً.
  static Future<void> refresh(String gid) async {
    try {
      final token = await tokenFor(gid);
      if (token == null) return;
      final snap = await snapshotOf(gid);
      if (snap == null) return;
      final json = jsonEncode(snap);
      final db = await _db();
      await db.update(
        'car_public_links',
        {'snapshot': json, 'uploaded': 0},
        where: 'token = ? AND snapshot != ?',
        whereArgs: [token, json],
      );
      await flush();
    } catch (e, st) {
      AppLogger.error('CarPublicLinks', 'refresh', e, st);
    }
  }

  /// بعد حفظ بطاقة أو تعديلها أو إلغائها.
  static Future<void> refreshForOrder(int orderId) async {
    try {
      final gid = await vehicleOfOrder(orderId);
      if (gid != null) await refresh(gid);
    } catch (e) {
      AppLogger.warn('CarPublicLinks', 'refreshForOrder: $e');
    }
  }

  static Future<void>? _flushing;

  /// يرفع النسخ غير المرفوعة. بلا إنترنت = تُعاد في الحفظ التالي.
  static Future<void> flush() =>
      _flushing ??= _flush().whenComplete(() => _flushing = null);

  static Future<void> _flush() async {
    try {
      final db = await _db();
      final pending = await db.query(
        'car_public_links',
        where: "uploaded = 0 AND snapshot != ''",
        limit: 50,
      );
      for (final r in pending) {
        final token = r['token'] as String;
        final gid = r['vehicle_gid'] as String;
        final snapshot = r['snapshot'] as String;
        final active = await rpc('car_publish', {
          'p_token': token,
          'p_local_tenant_id': r['tenant_id'],
          'p_vehicle_gid': gid,
          'p_snapshot': jsonDecode(snapshot),
        });
        await db.update(
          'car_public_links',
          {'uploaded': 1},
          where: 'token = ? AND snapshot = ?',
          whereArgs: [token, snapshot],
        );
        if (active == null) {
          // أُبطل من جهاز آخر («رمز جديد»): لا يُطبع هذا الرمز بعد الآن.
          await db.update(
            'car_public_links',
            {'revoked': 1},
            where: 'vehicle_gid = ?',
            whereArgs: [gid],
          );
        } else if (active is String && active != token) {
          // جهاز آخر طبع رمزاً أقدم: نطبع رمزه من الآن.
          await _remember(db, active, gid);
          await db.update(
            'car_public_links',
            {'created_at': '0000'},
            where: 'token = ?',
            whereArgs: [active],
          );
        }
      }
    } catch (e) {
      AppLogger.warn('CarPublicLinks', 'flush: $e');
    }
  }

  /// يرفع السجل الآن وينتظر (قبل طباعة أول ملصق). false = لم يُرفع بعد.
  static Future<bool> publishNow(String gid) async {
    await refresh(gid);
    final token = await tokenFor(gid);
    if (token == null) return false;
    final db = await _db();
    final rows = await db.query(
      'car_public_links',
      columns: ['uploaded'],
      where: 'token = ?',
      whereArgs: [token],
      limit: 1,
    );
    return rows.isNotEmpty && rows.first['uploaded'] == 1;
  }

  static Future<void> markPrinted(String token) async {
    final db = await _db();
    await db.update(
      'car_public_links',
      {'printed_at': DateTime.now().toUtc().toIso8601String()},
      where: 'token = ?',
      whereArgs: [token],
    );
  }

  /// «رمز جديد» (بيعت السيارة أو ضاع ملصقها): الرموز القديمة لا تُظهر السجل.
  /// يحتاج إنترنت؛ يرمي إن فشل حتى لا يظن المحل أنه أُبطل.
  static Future<void> revoke(String gid) async {
    await rpc('car_revoke', {'p_vehicle_gid': gid});
    final db = await _db();
    await db.update(
      'car_public_links',
      {'revoked': 1},
      where: 'vehicle_gid = ?',
      whereArgs: [gid],
    );
  }

  /// هل للسيارة ملصق؟ من الجهاز، ثم من الخادم (ملصق طُبع على جهاز آخر).
  /// بلا إنترنت = [CarStickerState.unknown].
  static Future<CarStickerState> stickerState(String gid) async {
    if (await tokenFor(gid) != null) return CarStickerState.has;
    try {
      final r = await rpc('car_token_for_vehicle', {'p_vehicle_gid': gid});
      if (r is String && PublicCarLink.isToken(r)) {
        await _remember(await _db(), r, gid);
        return CarStickerState.has;
      }
      return CarStickerState.none;
    } catch (e) {
      AppLogger.warn('CarPublicLinks', 'stickerState: $e');
      return CarStickerState.unknown;
    }
  }

  /// معرّف السيارة لبطاقة محفوظة، أو null.
  static Future<String?> vehicleOfOrder(int orderId) async {
    if (orderId <= 0) return null;
    final db = await _db();
    final rows = await db.query(
      'service_orders',
      columns: ['vehicle_global_id'],
      where: 'id = ?',
      whereArgs: [orderId],
      limit: 1,
    );
    final gid = rows.isEmpty
        ? ''
        : (rows.first['vehicle_global_id'] ?? '').toString();
    return gid.isEmpty ? null : gid;
  }

  /// عدد زيارات السيارة قبل هذه البطاقة.
  static Future<int> earlierVisits(String gid, int orderId) async {
    final db = await _db();
    final visits = await VehicleRegistry.visits(db, tenant(), gid);
    return visits.where((o) => (o['id'] as num?)?.toInt() != orderId).length;
  }

  /// مسح ملصق داخل التطبيق: آخر بطاقة غيار للسيارة، لتُفتح بطاقة جديدة منها.
  static Future<Map<String, dynamic>?> latestOrderForToken(String token) async {
    final gid = await lookup(token);
    if (gid == null) return null;
    final db = await _db();
    return VehicleRegistry.latestOrderForVehicle(
      db,
      tenant(),
      vehicleGlobalId: gid,
      orderKind: ServiceOrderKinds.oilChange,
    );
  }

  /// آخر [lookup]: الخادم ردّ بأن الرمز ليس لهذا المحل (لا خطأ شبكة).
  static bool lastLookupForeign = false;

  /// مسح ملصق داخل التطبيق: معرّف السيارة من الجهاز أو من الخادم (لحساب
  /// المحل فقط). null = ليس من هذا المحل أو بلا إنترنت.
  static Future<String?> lookup(String token) async {
    lastLookupForeign = false;
    if (!PublicCarLink.isToken(token)) return null;
    try {
      final db = await _db();
      final rows = await db.query(
        'car_public_links',
        columns: ['vehicle_gid'],
        where: 'token = ?',
        whereArgs: [token],
        limit: 1,
      );
      if (rows.isNotEmpty) return rows.first['vehicle_gid'] as String;
      final g = await rpc('car_owner_lookup', {'p_token': token});
      lastLookupForeign = !(g is String && g.isNotEmpty);
      if (g is String && g.isNotEmpty) {
        await _remember(db, token, g);
        return g;
      }
    } catch (e) {
      AppLogger.warn('CarPublicLinks', 'lookup: $e');
    }
    return null;
  }
}
