import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/sale_pos_settings_data.dart';
import 'package:naboo/services/seasonal/seasonal_icon_rules.dart';
import 'package:naboo/theme/app_theme_resolver.dart';
import 'package:naboo/widgets/seasonal/seasonal_greeting_dialog.dart';

/// صور للمراجعة: SEASONAL_SHOTS=<مجلد> flutter test test/seasonal/seasonal_greeting_dialog_test.dart
final String? shotsDir = Platform.environment['SEASONAL_SHOTS'];

Future<void> _loadFonts() async {
  final loader = FontLoader('Tajawal');
  for (final f in ['Tajawal-Regular.ttf', 'Tajawal-Bold.ttf']) {
    final bytes = File('assets/fonts/$f').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

Widget _host(SalePosSettingsData data, bool dark, SeasonalOccasion o) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppThemeResolver.light(data),
    darkTheme: AppThemeResolver.dark(data),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Builder(
        builder: (context) => Scaffold(
          body: RepaintBoundary(
            key: const ValueKey('shot'),
            child: ColoredBox(
              color: Theme.of(context).scaffoldBackgroundColor,
              child: Center(
                child: SeasonalGreetingDialog(
                  occasion: o,
                  greeting: SeasonalConfig.fallback.greetingFor(o),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(_loadFonts);

  final occasions = [
    SeasonalOccasion.newYear,
    SeasonalOccasion.ramadan,
    SeasonalOccasion.eidFitr,
  ];
  final corners = {
    'sharp': SalePosSettingsData.defaults(),
    'rounded': SalePosSettingsData.defaults()
        .copyWith(panelCornerStyle: SalePanelCornerStyle.rounded),
  };

  testWidgets('greeting dialog: every occasion, light/dark, both corners, small phone',
      (tester) async {
    for (final size in [const Size(360, 640), const Size(320, 568)]) {
      tester.view.physicalSize = size * 2;
      tester.view.devicePixelRatio = 2;
      for (final o in occasions) {
        for (final dark in [false, true]) {
          for (final c in corners.entries) {
            await tester.pumpWidget(_host(c.value, dark, o));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull,
                reason: '${o.key} dark=$dark ${c.key} $size');
            expect(find.text('شكراً'), findsOneWidget);
            expect(find.text(SeasonalConfig.fallback.greetingFor(o).title),
                findsOneWidget);
            if (shotsDir == null || size.width != 360) continue;
            await tester.runAsync(() async {
              // الصور تُحمَّل من الأصول فعلاً قبل الالتقاط.
              await precacheImage(
                AssetImage(SeasonalGreetingDialog.assetFor(o)),
                tester.element(find.byType(SeasonalGreetingDialog)),
              );
            });
            await tester.pumpAndSettle();
            await tester.runAsync(() async {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(const ValueKey('shot')),
              );
              final image = await boundary.toImage(pixelRatio: 2);
              final bytes =
                  await image.toByteData(format: ui.ImageByteFormat.png);
              File('$shotsDir/${o.key}_${dark ? 'dark' : 'light'}_${c.key}.png')
                ..createSync(recursive: true)
                ..writeAsBytesSync(bytes!.buffer.asUint8List());
            });
          }
        }
      }
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
