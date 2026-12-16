import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:naboo/assistant/assistant_local_router.dart';
import 'package:naboo/assistant/exec/assistant_app_update.dart';
import 'package:naboo/services/app_remote_config_service.dart';
import 'package:naboo/services/windows_update/windows_updater_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// المساعد يتحكم بتحديث البرنامج: «حدّث البرنامج» / «شنو نسختي».
void main() {
  const router = AssistantLocalRouter();
  LocalRoute? r(String q) => router.route(q, canUseTool: (_) => true);

  test('أسئلة التحديث تُجاب على الجهاز', () {
    for (final q in ['حدّث البرنامج', 'اكو تحديث؟', 'شنو نسختي', 'تحديث التطبيق رجاءً']) {
      expect(r(q), isA<LocalAppUpdate>(), reason: q);
    }
  });

  test('«حدث سعر» أو «تحديث المخزون» ليست تحديث البرنامج', () {
    expect(r('حدث سعر الزيت 5w30'), isNot(isA<LocalAppUpdate>()));
    expect(r('افتح المخزون'), isA<LocalOpenScreen>());
  });

  group('الجواب', () {
    late Directory tmp;
    final payload = Uint8List.fromList(List<int>.generate(2048, (i) => i & 0xff));

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tmp = await Directory.systemTemp.createTemp('naboo-asst-upd');
    });
    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });

    WindowsUpdaterService svc() => WindowsUpdaterService(
          isWindows: true,
          tempRoot: () => tmp,
          retryDelay: Duration.zero,
          launcher: (_, _) async {},
          exitApp: () {},
          clientFactory: () => MockClient.streaming((_, _) async =>
              http.StreamedResponse(Stream.value(payload), 200,
                  contentLength: payload.length)),
        );

    AppRemoteConfigData cfg({bool inApp = true}) => AppRemoteConfigData.fromJson({
          'latest_version_windows': '2.2.60',
          'update_download_url_windows': 'https://example.invalid/s.exe',
          'update_sha256_windows': sha256.convert(payload).toString(),
          'update_size_windows': payload.length,
          'update_in_app_windows': inApp,
        });

    test('الهاتف: من Google Play', () async {
      final t = await assistantAppUpdateReply(
        isWindows: false,
        installedVersion: () async => '2.2.54',
      );
      expect(t, contains('Google Play'));
    });

    test('ويندوز بلا تحديث: الأحدث', () async {
      final t = await assistantAppUpdateReply(
        isWindows: true,
        installedVersion: () async => '2.2.60',
        refresh: () async => cfg(),
        service: svc(),
      );
      expect(t, contains('الأحدث'));
    });

    test('ويندوز والميزة مطفأة: من الموقع، لا «الأحدث»', () async {
      final t = await assistantAppUpdateReply(
        isWindows: true,
        installedVersion: () async => '2.2.54',
        refresh: () async => cfg(inApp: false),
        service: svc(),
      );
      expect(t, contains('موقع نابو'));
      expect(t, isNot(contains('الأحدث')));
    });

    test('ويندوز مع تحديث: يبدأ التحميل فوراً', () async {
      final s = svc();
      final t = await assistantAppUpdateReply(
        isWindows: true,
        installedVersion: () async => '2.2.54',
        refresh: () async => cfg(),
        service: s,
      );
      expect(t, contains('بديت أنزّل التحديث 2.2.60'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(s.phase, WindowsUpdatePhase.ready);
      final again = await assistantAppUpdateReply(
        isWindows: true,
        installedVersion: () async => '2.2.54',
        refresh: () async => cfg(),
        service: s,
      );
      expect(again, contains('أعد التشغيل الآن'));
    });
  });
}
