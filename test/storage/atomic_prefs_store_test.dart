import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:naboo/services/auth/safe_pkce_storage.dart';
import 'package:naboo/storage/atomic_prefs_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// مشكلة 14-12-2026: انطفاء مفاجئ أتلف ملف إعدادات ويندوز فضاع ربط الجهاز
/// وعلق الدخول. هذه الاختبارات تحاكي الانطفاء في كل لحظة من الكتابة.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  File main() => File('${dir.path}/shared_preferences.json');
  File tmp() => File('${dir.path}/shared_preferences.json.tmp');
  File bak() => File('${dir.path}/shared_preferences.json.bak');
  AtomicPrefsStore newStore() =>
      AtomicPrefsStore(directoryResolver: () async => dir.path);

  const bound = 'flutter.auth.device_owner_bound';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('naboo_prefs_');
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('يقرأ ملف المكتبة الأصلية كما هو (لا يضيع شيء عند التحديث)', () async {
    await main().writeAsString(json.encode({bound: true, 'flutter.x': 'y'}));
    final all = await newStore().getAll();
    expect(all[bound], true);
    expect(all['flutter.x'], 'y');
  });

  test('الكتابة تنتج نفس الصيغة وتبقي نسخة احتياطية', () async {
    final s = newStore();
    await s.setValue('Bool', bound, true);
    await s.setValue('String', 'flutter.a', 'b');
    await s.flushPending();
    final data = json.decode(await main().readAsString()) as Map;
    expect(data[bound], true);
    expect(data['flutter.a'], 'b');
    expect(await bak().exists(), isTrue);
    expect(await tmp().exists(), isFalse);
  });

  for (final entry in {
    'أصفار': '\u0000\u0000\u0000\u0000',
    'فارغ': '',
    'مقطوع': '{"flutter.auth.device_owner_bound":tr',
  }.entries) {
    test(
      'ملف أساسي ${entry.key} + نسخة احتياطية سليمة → يسترجع بصمت',
      () async {
        await bak().writeAsString(json.encode({bound: true}));
        await main().writeAsString(entry.value);
        final s = newStore();
        final all = await s.getAll();
        expect(all[bound], true);
        expect(s.lastLoadOutcome, PrefsLoadOutcome.recoveredFromBackup);
        // الأساسي أُصلح، والتالف عُزل ولم يُحذف.
        final fixed = json.decode(await main().readAsString()) as Map;
        expect(fixed[bound], true);
        final quarantined = dir
            .listSync()
            .where((f) => f.path.contains('.corrupt-'))
            .toList();
        expect(quarantined, hasLength(entry.value.isEmpty ? 1 : 1));
      },
    );
  }

  test('ملف تالف بلا أي نسخة → يبدأ فارغاً بلا خطأ ويُبلغ', () async {
    await main().writeAsString('\u0000' * 64);
    final s = newStore();
    final all = await s.getAll();
    expect(all, isEmpty);
    expect(s.lastLoadOutcome, PrefsLoadOutcome.startedEmptyAfterCorruption);
  });

  test('انطفاء بعد نقل الأساسي وقبل إعادة التسمية → يسترجع من tmp', () async {
    await bak().writeAsString(json.encode({bound: true, 'flutter.v': 1}));
    await tmp().writeAsString(json.encode({bound: true, 'flutter.v': 2}));
    final s = newStore();
    final all = await s.getAll();
    expect(all['flutter.v'], 2);
    expect(s.lastLoadOutcome, PrefsLoadOutcome.recoveredFromTmp);
    expect(await main().exists(), isTrue);
  });

  test('انطفاء أثناء كتابة tmp → يبقى الأساسي القديم', () async {
    await main().writeAsString(json.encode({bound: true}));
    await tmp().writeAsString('{"flutter.auth.dev');
    final all = await newStore().getAll();
    expect(all[bound], true);
  });

  test('محاكاة 3000 انطفاء عشوائي: الجهاز يبقى مربوطاً دائماً', () async {
    final rnd = Random(1412);
    var s = newStore();
    await s.setValue('Bool', bound, true);
    await s.flushPending();
    for (var i = 0; i < 3000; i++) {
      await s.setValue('Int', 'flutter.counter', i);
      await s.flushPending();
      // حالة القرص في لحظة انقطاع عشوائية أثناء الكتابة التالية.
      final next = json.encode({bound: true, 'flutter.counter': i + 1});
      final cut = next.substring(0, rnd.nextInt(next.length));
      final kind = rnd.nextInt(5);
      switch (kind) {
        case 0: // انقطع أثناء كتابة tmp
          await tmp().writeAsString(cut);
        case 1: // tmp كامل، والأساسي نُقل إلى bak، ولم تتم إعادة التسمية
          await tmp().writeAsString(next);
          await main().rename(bak().path);
        case 2: // tmp مقطوع والأساسي نُقل (أسوأ ترتيب ممكن للقرص)
          await tmp().writeAsString(cut);
          await main().rename(bak().path);
        case 3: // القرص أفرغ الأساسي نفسه (ما فعلته المكتبة القديمة)
          await main().writeAsString(rnd.nextBool() ? '' : '\u0000' * 40);
        default: // لا انقطاع
          break;
      }
      s = newStore(); // إعادة تشغيل التطبيق
      final all = await s.getAll();
      expect(all[bound], true, reason: 'round $i');
      final c = all['flutter.counter'] as int?;
      // آخر قيمة أو نسخة سابقة سليمة؛ لا ضياع كامل ولا قيمة من المستقبل.
      expect(c != null && c <= i + 1, isTrue, reason: 'round $i counter=$c');
    }
  });

  test('كتابات متزامنة كثيرة تُحفظ كلها', () async {
    final s = newStore();
    await Future.wait([
      for (var i = 0; i < 200; i++) s.setValue('Int', 'flutter.k$i', i),
    ]);
    await s.flushPending();
    final all = await newStore().getAll();
    for (var i = 0; i < 200; i++) {
      expect(all['flutter.k$i'], i);
    }
  });

  test('SharedPreferences.getInstance لا يرمي مع ملف تالف', () async {
    await main().writeAsString('\u0000' * 32);
    SharedPreferencesStorePlatform.instance = newStore();
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('auth.device_owner_bound'), isNull);
    await prefs.setBool('auth.device_owner_bound', true);
    SharedPreferencesStorePlatform.instance = newStore();
    SharedPreferences.resetStatic();
    final again = await SharedPreferences.getInstance();
    expect(again.getBool('auth.device_owner_bound'), true);
  });

  group('SafePkceAsyncStorage', () {
    test('لا يعلق إذا فشلت الإعدادات (سبب تعليق Google)', () async {
      final storage = SafePkceAsyncStorage(
        prefs: () =>
            Future<SharedPreferences>.error(const FormatException('corrupt')),
      );
      final sw = Stopwatch()..start();
      await storage.setItem(key: 'pkce', value: 'verifier');
      expect(await storage.getItem(key: 'pkce'), 'verifier');
      await storage.removeItem(key: 'pkce');
      expect(await storage.getItem(key: 'pkce'), isNull);
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('لا يعلق إذا لم تكتمل الإعدادات أبداً', () async {
      final storage = SafePkceAsyncStorage(
        prefs: () => Completer<SharedPreferences>().future,
        diskTimeout: const Duration(milliseconds: 100),
      );
      await storage.setItem(key: 'pkce', value: 'v');
      expect(await storage.getItem(key: 'pkce'), 'v');
    });
  });
}
