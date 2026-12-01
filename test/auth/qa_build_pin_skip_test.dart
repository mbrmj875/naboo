import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/utils/qa_build.dart';

void main() {
  tearDown(() => QaBuild.debugOverride = null);

  test('outside the QA package the PIN is never skipped', () async {
    QaBuild.debugOverride = null;
    // الاختبارات لا تعمل كحزمة com.basra.storemanager.qa على أندرويد.
    expect(await QaBuild.skipPin(), isFalse);
  });

  test('Android builds other than the QA package keep the PIN', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    QaBuild.debugOverride = null;
    // لا PackageInfo حقيقي هنا → يُعامل كنسخة عادية.
    expect(await QaBuild.skipPin(), isFalse);
  });

  test('QA package skips the PIN', () async {
    QaBuild.debugOverride = true;
    expect(await QaBuild.skipPin(), isTrue);
  });
}
