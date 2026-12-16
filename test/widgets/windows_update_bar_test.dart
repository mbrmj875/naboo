import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:naboo/services/app_remote_config_service.dart';
import 'package:naboo/services/windows_update/windows_updater_service.dart';
import 'package:naboo/widgets/windows_update/windows_update_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// خطة تحديث ويندوز، م3: الشريط يتبع مراحل التحديث، ولا يظهر بلا تحديث.
void main() {
  late Directory tmp;
  final payload = Uint8List.fromList(List<int>.generate(4096, (i) => i & 0xff));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('naboo-bar-test');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  AppRemoteConfigData cfg({String? sha}) => AppRemoteConfigData.fromJson({
        'latest_version_windows': '2.2.60',
        'update_download_url_windows': 'https://example.invalid/setup.exe',
        'update_sha256_windows': sha ?? sha256.convert(payload).toString(),
        'update_size_windows': payload.length,
        'update_in_app_windows': true,
      });

  WindowsUpdaterService svc() => WindowsUpdaterService(
        isWindows: true,
        tempRoot: () => tmp,
        retryDelay: Duration.zero,
        launcher: (_, _) async {},
        exitApp: () {},
        clientFactory: () => MockClient.streaming((req, _) async =>
            http.StreamedResponse(
              Stream.value(payload),
              200,
              contentLength: payload.length,
            )),
      );

  Widget host(WindowsUpdaterService s) => MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Column(
              children: [WindowsUpdateBar(service: s), const Spacer()],
            ),
          ),
        ),
      );

  testWidgets('بلا تحديث: لا شيء يظهر', (tester) async {
    final s = svc();
    await tester.pumpWidget(host(s));
    expect(find.byType(FilledButton), findsNothing);
    expect(find.textContaining('تحديث'), findsNothing);
  });

  testWidgets('متوفر ← جاهز: الأزرار المطلوبة في كل مرحلة', (tester) async {
    final s = svc();
    await tester.runAsync(
      () => s.evaluate(cfg: cfg(), installedVersion: '2.2.54'),
    );
    await tester.pumpWidget(host(s));
    expect(find.text('تحديث جديد 2.2.60 متوفر'), findsOneWidget);
    expect(find.text('تحديث الآن'), findsOneWidget);
    expect(find.text('لاحقاً'), findsOneWidget);

    await tester.runAsync(s.download);
    await tester.pump();
    expect(find.textContaining('جاهز'), findsOneWidget);
    expect(find.text('أعد التشغيل الآن'), findsOneWidget);
    expect(find.text('عند إغلاق البرنامج'), findsOneWidget);

    await tester.tap(find.text('عند إغلاق البرنامج'));
    await tester.pump();
    expect(s.installOnExit, isTrue);
    expect(find.textContaining('عند إغلاق البرنامج'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'عند إغلاق البرنامج'), findsNothing);
  });

  testWidgets('لاحقاً تُخفي الشريط', (tester) async {
    final s = svc();
    await tester.runAsync(
      () => s.evaluate(cfg: cfg(), installedVersion: '2.2.54'),
    );
    await tester.pumpWidget(host(s));
    await tester.tap(find.text('لاحقاً'));
    await tester.pump();
    expect(find.text('تحديث جديد 2.2.60 متوفر'), findsNothing);
  });

  testWidgets('ملف غير سليم: رسالة واضحة وزر المحاولة', (tester) async {
    final s = svc();
    await tester.runAsync(
      () => s.evaluate(cfg: cfg(sha: 'a' * 64), installedVersion: '2.2.54'),
    );
    await tester.runAsync(s.download);
    await tester.pumpWidget(host(s));
    expect(find.textContaining('غير سليم'), findsOneWidget);
    expect(find.text('حاول مجدداً'), findsOneWidget);
    expect(find.text('من الموقع'), findsOneWidget);
  });
}
