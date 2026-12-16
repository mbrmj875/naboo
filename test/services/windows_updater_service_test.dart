import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/app_remote_config_service.dart';
import 'package:naboo/services/windows_update/windows_updater_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// خطة تحديث ويندوز من داخل التطبيق، م2: التحميل والاستئناف والبصمة.
void main() {
  late HttpServer server;
  late Directory tmp;
  late Uint8List payload;
  var dropFirstRequest = false;
  var requests = 0;
  final ranges = <String?>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('naboo-upd-test');
    payload = Uint8List.fromList(
      List<int>.generate(300000, (i) => (i * 31 + 7) & 0xff),
    );
    dropFirstRequest = false;
    requests = 0;
    ranges.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests++;
      final range = req.headers.value('range');
      ranges.add(range);
      var start = 0;
      if (range != null) {
        start = int.parse(range.replaceAll(RegExp(r'[^0-9]'), ''));
        req.response.statusCode = 206;
      }
      final body = payload.sublist(start);
      if (dropFirstRequest && requests == 1) {
        // انقطاع في المنتصف: نصف الملف ثم قطع الاتصال.
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.add(
          'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n\r\n'.codeUnits,
        );
        socket.add(body.sublist(0, body.length ~/ 2));
        await socket.flush();
        socket.destroy();
        return;
      }
      req.response.contentLength = body.length;
      req.response.add(body);
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  AppRemoteConfigData cfg({
    String? sha,
    bool inApp = true,
    String latest = '2.2.60',
    int? size,
  }) =>
      AppRemoteConfigData.fromJson({
        'latest_version': '2.2.43',
        'latest_version_windows': latest,
        'update_download_url_windows':
            'http://${server.address.address}:${server.port}/setup.exe',
        'update_sha256_windows': sha ?? sha256.convert(payload).toString(),
        'update_size_windows': size ?? payload.length,
        'update_in_app_windows': inApp,
      });

  WindowsUpdaterService svc({
    List<List<String>>? launched,
    List<int>? exits,
  }) =>
      WindowsUpdaterService(
        isWindows: true,
        tempRoot: () => tmp,
        retryDelay: Duration.zero,
        launcher: (path, args) async => launched?.add([path, ...args]),
        exitApp: () => exits?.add(1),
      );

  test('ويندوز يأخذ latest_version_windows وأندرويد يبقى على المشتركة', () {
    final c = cfg();
    expect(c.latestVersionForPlatform(isWindows: true), '2.2.60');
    expect(c.latestVersionForPlatform(isWindows: false), '2.2.43');
    final none = AppRemoteConfigData.fromJson({'latest_version': '2.2.43'});
    expect(none.latestVersionForPlatform(isWindows: true), '2.2.43');
  });

  test('المفتاح مطفأ أو البصمة غير صالحة: لا شيء يحدث', () async {
    final s = svc();
    await s.evaluate(cfg: cfg(inApp: false), installedVersion: '2.2.54');
    expect(s.phase, WindowsUpdatePhase.idle);
    await s.evaluate(cfg: cfg(sha: 'abc'), installedVersion: '2.2.54');
    expect(s.phase, WindowsUpdatePhase.idle);
  });

  test('النسخة نفسها أو أحدث: لا تحديث', () async {
    final s = svc();
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.60+290');
    expect(s.phase, WindowsUpdatePhase.idle);
  });

  test('يحمّل ويطابق البصمة ثم يصبح جاهزاً', () async {
    final s = svc();
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    expect(s.phase, WindowsUpdatePhase.available);
    await s.download();
    expect(s.phase, WindowsUpdatePhase.ready);
    expect(s.received, payload.length);
    expect(s.progress, 1.0);
    final exe = File('${tmp.path}/naboo-update/naboo-setup-2.2.60.exe');
    expect(await exe.readAsBytes(), payload);
  });

  test('انقطاع في المنتصف: يكمل من حيث توقف بترويسة Range', () async {
    dropFirstRequest = true;
    final s = svc();
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    await s.download();
    expect(s.phase, WindowsUpdatePhase.ready);
    expect(requests, 2);
    expect(ranges.first, isNull);
    expect(ranges.last, startsWith('bytes='));
  });

  test('بصمة لا تطابق: يُحذف الملف ولا يُشغَّل أبداً', () async {
    final launched = <List<String>>[];
    final s = svc(launched: launched);
    await s.evaluate(
      cfg: cfg(sha: 'f' * 64),
      installedVersion: '2.2.54',
    );
    await s.download();
    expect(s.phase, WindowsUpdatePhase.failed);
    expect(s.error, contains('غير سليم'));
    expect(await s.install(), isFalse);
    expect(launched, isEmpty);
    expect(
      await File('${tmp.path}/naboo-update/naboo-setup-2.2.60.exe.part')
          .exists(),
      isFalse,
    );
  });

  test('التثبيت: يحفظ ما لم يُرسَل ثم يشغّل المثبّت صامتاً ويغلق', () async {
    final launched = <List<String>>[];
    final exits = <int>[];
    var synced = false;
    final s = svc(launched: launched, exits: exits);
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    await s.download();
    final ok = await s.install(beforeInstall: () async => synced = true);
    expect(ok, isTrue);
    expect(synced, isTrue);
    expect(launched.single.skip(1), WindowsUpdaterService.silentArgs);
    expect(launched.single, contains('/NABOOAUTOUPDATE'));
    expect(exits, [1]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(WindowsUpdaterService.pendingVersionKey), '2.2.60');
  });

  test('عند إغلاق البرنامج: يثبّت فقط إن اختار المستخدم ذلك', () async {
    final launched = <List<String>>[];
    final s = svc(launched: launched);
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    await s.download();
    await s.installIfRequestedOnExit();
    expect(launched, isEmpty);
    s.setInstallOnExit(true);
    await s.installIfRequestedOnExit();
    expect(launched, hasLength(1));
    // أغلقه المستخدم بنفسه: صامت، بلا إعادة فتح تلقائية.
    expect(launched.single, contains('/VERYSILENT'));
    expect(launched.single, isNot(contains(WindowsUpdaterService.relaunchArg)));
  });

  test('بعد الإقلاع: رسالة تم التحديث مرة واحدة', () async {
    SharedPreferences.setMockInitialValues({
      WindowsUpdaterService.pendingVersionKey: '2.2.60',
    });
    final s = svc();
    expect(await s.takeResultAfterLaunch('2.2.60'), 'تم التحديث إلى 2.2.60');
    expect(await s.takeResultAfterLaunch('2.2.60'), isNull);
  });

  test('بعد الإقلاع بنسخة قديمة: تعذّر التحديث', () async {
    SharedPreferences.setMockInitialValues({
      WindowsUpdaterService.pendingVersionKey: '2.2.60',
    });
    final s = svc();
    expect(await s.takeResultAfterLaunch('2.2.54'), contains('تعذّر'));
  });

  test('ملف سابق كامل لهذه النسخة يُستعمل دون تحميل', () async {
    final s = svc();
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    await s.download();
    final again = svc();
    await again.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    expect(again.phase, WindowsUpdatePhase.ready);
    expect(requests, 1);
  });

  test('لاحقاً تُخفي النافذة حتى اليوم التالي', () async {
    final s = svc();
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    final today = DateTime(2026, 12, 16, 10);
    await s.dismissForToday(now: today);
    expect(await s.dismissedToday(now: today), isTrue);
    expect(await s.dismissedToday(now: DateTime(2026, 12, 17, 9)), isFalse);
  });

  test('ليس ويندوز: لا يعمل أبداً', () async {
    final s = WindowsUpdaterService(isWindows: false, tempRoot: () => tmp);
    await s.evaluate(cfg: cfg(), installedVersion: '2.2.54');
    expect(s.phase, WindowsUpdatePhase.idle);
  });
}
