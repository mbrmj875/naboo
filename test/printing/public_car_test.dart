import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:naboo/models/print_settings_data.dart';
import 'package:naboo/printing/public_car.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// سجل السيارة على naboo.fun/c (خطة سجل السيارة، المرحلة 1).
const _gid = 'veh-1-12345بصرة';

final _settings = PrintSettingsData.defaults().copyWith(
  storeTitleLine: 'مركز البصرة لتبديل الزيوت',
  storeAddress: 'البصرة — الجزائر',
  storePhones: ['0780 123 4567'],
);

final _vehicle = <String, dynamic>{
  'global_id': _gid,
  'plate_display': 'بصرة 123456 أ',
  'name': 'تويوتا كامري',
  'model': '2018',
  'engine_size': '2.5',
  'customer_name': 'أحمد علي',
  'customer_phone': '07801112233',
};

Map<String, dynamic> _oil({
  required String at,
  int? km,
  int? next,
  Map<String, dynamic> extra = const {},
}) => {
  'orderKind': 'oil_change',
  'createdAt': at,
  'odometerCurrent': ?km?.toString(),
  'odometerNext': ?next?.toString(),
  'odometerUnit': 'km',
  'oilType': 'Total Quartz',
  'oilViscosity': '5W-30',
  'oilSize': '4 لتر',
  'customerNameSnapshot': 'أحمد علي',
  'customerPhone': '07801112233',
  'agreedPriceFils': 45000000,
  'technicianName': 'حسن',
  ...extra,
};

void main() {
  setUpAll(sqfliteFfiInit);

  group('الرابط', () {
    test('صياغة وقراءة، ورفض غير naboo.fun/c', () {
      final t = PublicCarLink.newToken();
      expect(t, matches(RegExp(r'^[A-Za-z0-9]{22}$')));
      final u = PublicCarLink.url(t);
      expect(u, 'https://naboo.fun/c/$t');
      expect(PublicCarLink.parse(Uri.parse(u)), t);
      expect(PublicCarLink.parse(Uri.parse('https://www.naboo.fun/c/$t')), t);
      expect(PublicCarLink.parse(Uri.parse('https://naboo.fun/r/$t')), isNull);
      expect(PublicCarLink.parse(Uri.parse('https://evil.com/c/$t')), isNull);
      expect(
        PublicCarLink.parse(Uri.parse('https://naboo.fun/c/short')),
        isNull,
      );
      expect(u.contains('veh-'), isFalse, reason: 'المعرّف فيه اللوحة');
    });
  });

  group('النسخة', () {
    test('إخفاء وسط اللوحة', () {
      expect(CarPublicSnapshot.maskPlate('بصرة 123456 أ'), 'بصرة 12•••6 أ');
      expect(CarPublicSnapshot.maskPlate('بغداد ١٢٣٤٥'), 'بغداد 12•••5');
      expect(CarPublicSnapshot.maskPlate('12 أ'), '12 أ');
      expect(CarPublicSnapshot.maskPlate('123'), '1••');
    });

    Map<String, dynamic> build(List<Map<String, dynamic>> visits) =>
        CarPublicSnapshot.build(
          vehicle: _vehicle,
          visitsNewestFirst: visits,
          settings: _settings,
        );

    test('مفاتيح الخادم المسموحة فقط، وبلا بيانات زبون ولا أسعار', () {
      final s = build([
        _oil(at: '2026-12-01T10:00:00Z', km: 95000, next: 100000),
        {'orderKind': 'car_wash', 'createdAt': '2026-11-20T10:00:00Z'},
        _oil(at: '2026-09-01T10:00:00Z', km: 90000, next: 95000),
      ]);
      const allowed = {
        'v',
        'car',
        'plate',
        'next',
        'visits',
        'store',
        'colors',
      };
      expect(allowed.containsAll(s.keys), isTrue, reason: '${s.keys}');
      final text = jsonEncode(s);
      for (final secret in [
        'أحمد',
        '0780111',
        '45000000',
        'حسن',
        'بصرة 123456',
        'veh-',
      ]) {
        expect(text.contains(secret), isFalse, reason: secret);
      }
      expect(s['plate'], 'بصرة 12•••6 أ');
      expect(s['car'], {
        'name': 'تويوتا كامري',
        'model': '2018',
        'engine': '2.5',
      });
      expect(s['next'], {'km': 100000, 'unit': 'كم'});
      final visits = s['visits'] as List;
      expect(visits, hasLength(3));
      expect(visits[0]['kind'], 'oil');
      expect(visits[0]['km'], 95000);
      expect(visits[0]['oil'], 'Total Quartz 5W-30 4 لتر');
      expect(visits[1]['kind'], 'wash');
      expect((s['store'] as Map)['whatsapp'], '9647801234567');
      expect(utf8.encode(text).length, lessThan(32768));
    });

    test('الغيار القادم من آخر غيار فقط', () {
      final s = build([
        _oil(at: '2026-12-01T10:00:00Z', km: 95000),
        _oil(at: '2026-09-01T10:00:00Z', km: 90000, next: 95000),
      ]);
      expect(s.containsKey('next'), isFalse);
    });

    test('20 زيارة على الأكثر، والحجم تحت حد الخادم', () {
      final visits = [
        for (var i = 0; i < 60; i++)
          _oil(
            at: DateTime.utc(
              2026,
              1,
              1,
            ).add(Duration(days: i)).toIso8601String(),
            km: 50000 + i * 1000,
            extra: {'oilType': 'زيت' * 60},
          ),
      ];
      final s = build(visits);
      expect(s['visits'] as List, hasLength(CarPublicSnapshot.maxVisits));
      expect(utf8.encode(jsonEncode(s)).length, lessThan(32768));
    });

    test('شعار المحل مصغّراً، والنسخة كاملة تبقى تحت حد الخادم', () {
      // شعار مصوَّر كبير (تدرّج ودوائر) كما يرفعه المحل من الهاتف.
      final big = img.Image(width: 1200, height: 900);
      for (var y = 0; y < big.height; y++) {
        for (var x = 0; x < big.width; x++) {
          big.setPixelRgb(
            x,
            y,
            x * 255 ~/ big.width,
            y * 255 ~/ big.height,
            ((x ^ y) & 0xff),
          );
        }
      }
      img.fillCircle(
        big,
        x: 600,
        y: 450,
        radius: 300,
        color: img.ColorRgb8(240, 200, 20),
      );
      final withLogo = _settings.copyWith(
        storeLogoBase64: base64Encode(img.encodePng(big)),
      );
      final visits = [
        for (var i = 0; i < 60; i++)
          _oil(
            at: DateTime.utc(
              2026,
              1,
              1,
            ).add(Duration(days: i)).toIso8601String(),
            km: 50000 + i * 1000,
            extra: {'oilType': 'زيت' * 60},
          ),
      ];
      final s = CarPublicSnapshot.build(
        vehicle: _vehicle,
        visitsNewestFirst: visits,
        settings: withLogo,
      );
      final logo = (s['store'] as Map)['logo'] as String;
      expect(
        logo,
        matches(RegExp(r'^data:image/(png|jpeg);base64,[A-Za-z0-9+/=]+$')),
      );
      final bytes = base64Decode(logo.split(',').last);
      expect(bytes.length, lessThanOrEqualTo(CarPublicSnapshot.maxLogoBytes));
      final back = img.decodeImage(bytes)!;
      expect(back.width <= 192 && back.height <= 192, isTrue);
      expect(utf8.encode(jsonEncode(s)).length, lessThan(32768));

      // بلا شعار: لا مفتاح.
      expect((build([])['store'] as Map).containsKey('logo'), isFalse);
      // شعار تالف: لا مفتاح ولا خطأ.
      final bad = CarPublicSnapshot.build(
        vehicle: _vehicle,
        visitsNewestFirst: const [],
        settings: _settings.copyWith(storeLogoBase64: 'AAAA'),
      );
      expect((bad['store'] as Map).containsKey('logo'), isFalse);
    });
  });

  group('الرموز على الجهاز', () {
    late Database db;
    late List<(String, Map<String, dynamic>)> calls;
    late Object? Function(String fn, Map<String, dynamic> p) server;

    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      calls = [];
      server = (fn, p) => fn == 'car_publish' ? p['p_token'] : null;
      CarPublicLinks.database = () async => db;
      CarPublicLinks.tenant = () => 1;
      CarPublicLinks.rpc = (fn, p) async {
        calls.add((fn, p));
        final r = server(fn, p);
        if (r is Exception) throw r;
        return r;
      };
      CarPublicLinks.snapshotOf = (gid) async => {
        'v': 1,
        'car': {'name': 'كامري'},
        'visits': <Object>[],
      };
    });
    tearDown(() => db.close());

    test('سيارة بلا ملصق لا يُرفع لها شيء', () async {
      await CarPublicLinks.refresh(_gid);
      expect(calls, isEmpty);
    });

    test('رمز جديد ثم رفع، ثم الحفظ التالي يحدّث السجل نفسه', () async {
      final t = await CarPublicLinks.ensureToken(_gid);
      expect(calls.single.$1, 'car_token_for_vehicle');
      expect(await CarPublicLinks.publishNow(_gid), isTrue);
      final pub = calls.where((c) => c.$1 == 'car_publish').toList();
      expect(pub.single.$2['p_token'], t);
      expect(pub.single.$2['p_vehicle_gid'], _gid);

      // بلا تغيير: لا رفع جديد.
      await CarPublicLinks.refresh(_gid);
      expect(calls.where((c) => c.$1 == 'car_publish'), hasLength(1));

      CarPublicLinks.snapshotOf = (gid) async => {
        'v': 1,
        'visits': [1],
      };
      await CarPublicLinks.refresh(_gid);
      expect(calls.where((c) => c.$1 == 'car_publish'), hasLength(2));
      expect(await CarPublicLinks.ensureToken(_gid), t);
    });

    test('ملصق طُبع على جهاز آخر: يؤخذ رمزه من الخادم', () async {
      const other = 'OtherDeviceToken000001';
      server = (fn, p) => switch (fn) {
        'car_token_for_vehicle' => other,
        'car_publish' => other,
        _ => null,
      };
      expect(await CarPublicLinks.ensureToken(_gid), other);
    });

    test('بلا إنترنت: رمز جديد، والرفع يُعاد لاحقاً', () async {
      server = (fn, p) => Exception('offline');
      final t = await CarPublicLinks.ensureToken(_gid);
      expect(await CarPublicLinks.publishNow(_gid), isFalse);
      server = (fn, p) => fn == 'car_publish' ? p['p_token'] : null;
      await CarPublicLinks.flush();
      expect(calls.last.$1, 'car_publish');
      expect(calls.last.$2['p_token'], t);
      expect(await CarPublicLinks.publishNow(_gid), isTrue);
    });

    test('جهازان طبعا رمزين: الخادم يُرجع الأقدم فيُطبع من الآن', () async {
      const older = 'OlderTokenFromDeviceA1';
      server = (fn, p) => fn == 'car_publish' ? older : null;
      final mine = await CarPublicLinks.ensureToken(_gid);
      expect(mine, isNot(older));
      await CarPublicLinks.publishNow(_gid);
      expect(await CarPublicLinks.tokenFor(_gid), older);
    });

    test('أُبطل من جهاز آخر: لا يُطبع الرمز القديم، ويُصنع رمز جديد', () async {
      final old = await CarPublicLinks.ensureToken(_gid);
      server = (fn, p) => null; // car_publish يُرجع null بعد الإبطال
      await CarPublicLinks.publishNow(_gid);
      expect(await CarPublicLinks.tokenFor(_gid), isNull);
      final fresh = await CarPublicLinks.ensureToken(_gid);
      expect(fresh, isNot(old));
    });

    test('رمز جديد من هذا الجهاز', () async {
      await CarPublicLinks.ensureToken(_gid);
      await CarPublicLinks.revoke(_gid);
      expect(calls.last.$1, 'car_revoke');
      expect(await CarPublicLinks.tokenFor(_gid), isNull);
    });

    test('مسح ملصق: من الجهاز، ثم من الخادم لحساب المحل', () async {
      final t = await CarPublicLinks.ensureToken(_gid);
      expect(await CarPublicLinks.lookup(t), _gid);
      const scanned = 'PrintedElsewhere000001';
      server = (fn, p) => fn == 'car_owner_lookup' ? _gid : null;
      expect(await CarPublicLinks.lookup(scanned), _gid);
      server = (fn, p) => null;
      expect(await CarPublicLinks.lookup('ForeignShopToken000001'), isNull);
      expect(await CarPublicLinks.lookup('bad'), isNull);
    });
  });
}
