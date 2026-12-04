import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/auth/cloud_session_link_state.dart';
import 'package:naboo/widgets/shell/shell_top_bar.dart';

/// طلب صاحب المشروع 2026-12-02: لا شريط عند انقطاع الإنترنت، بل أيقونة
/// السيرفر في الشريط العلوي تصبح حمراء، وتعود عادية مع عودة الاتصال.
void main() {
  final link = CloudSessionLinkController.instance;

  setUp(link.resetForTest);
  tearDown(link.resetForTest);

  Widget host() => const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: Center(child: ShellSyncButton())),
        ),
      );

  Color? iconColor(WidgetTester tester) {
    final button = tester.widget<IconButton>(find.byType(IconButton));
    return button.style?.foregroundColor?.resolve(<WidgetState>{});
  }

  testWidgets('بلا إنترنت: الأيقونة حمراء ثم تعود مع عودة الاتصال',
      (tester) async {
    link.markConnected();
    await tester.pumpWidget(host());
    expect(find.byIcon(Icons.cloud_sync_outlined), findsOneWidget);
    expect(iconColor(tester), isNot(kServerDownIconColor));

    link.setOffline(true);
    await tester.pump();
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(iconColor(tester), kServerDownIconColor);

    link.setOffline(false);
    await tester.pump();
    expect(find.byIcon(Icons.cloud_sync_outlined), findsOneWidget);
    expect(iconColor(tester), isNot(kServerDownIconColor));
  });

  testWidgets('تعثّر السيرفر مع وجود الإنترنت يجعلها حمراء أيضاً',
      (tester) async {
    link.markDegraded();
    await tester.pumpWidget(host());
    expect(iconColor(tester), kServerDownIconColor);
  });

  test('cloudServerUnreachable', () {
    expect(
      cloudServerUnreachable(
        phase: CloudSessionLinkPhase.connected,
        offline: false,
      ),
      isFalse,
    );
    expect(
      cloudServerUnreachable(
        phase: CloudSessionLinkPhase.connected,
        offline: true,
      ),
      isTrue,
    );
    expect(
      cloudServerUnreachable(
        phase: CloudSessionLinkPhase.degraded,
        offline: false,
      ),
      isTrue,
    );
  });
}
