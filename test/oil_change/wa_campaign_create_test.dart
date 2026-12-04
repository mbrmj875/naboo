import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/screens/oil_change_whatsapp_campaign_create_screen.dart';
import 'package:naboo/verticals/oil_change/services/wa_campaign_service.dart';

const _tpl = WaCampaignTemplate(
  id: 't1',
  titleAr: 'عرض الشهر',
  bodyAr: 'مرحباً {الاسم}، عندنا عرض لسيارتك {السيارة}: {العرض}. ننتظر زيارتك.',
  status: 'approved',
);

Map<String, dynamic> _preview({int count = 12, int balance = 100}) => {
      'allowed': true,
      'count': count,
      'units_needed': count * 2,
      'balance': balance,
      'rows': [
        {'phone': '9647701234567', 'customer_name': 'علي', 'car': 'كامري'},
      ],
    };

Widget _app(Widget child) => MaterialApp(
      home: Directionality(textDirection: TextDirection.rtl, child: child),
    );

void main() {
  final svc = WaCampaignService.instance;
  tearDown(() => svc.rpcOverride = null);

  test('قواعد نص القالب كما في البوابة', () {
    expect(waCampaignTemplateProblemAr('{الاسم} أهلاً بك عندنا'), contains('يبدأ بمتغير'));
    expect(waCampaignTemplateProblemAr('مرحباً {الاسم}'), contains('ينتهي بمتغير'));
    expect(waCampaignTemplateProblemAr('مرحباً {فلان} اليوم'), contains('غير معروف'));
    expect(
      waCampaignTemplateProblemAr('مرحباً {الاسم}، عندنا عرض {العرض} لك اليوم.'),
      isNull,
    );
  });

  testWidgets('العدد والكلفة، العرض مطلوب، ثم تأكيد وإنشاء', (tester) async {
    final calls = <String, Map<String, dynamic>>{};
    svc.rpcOverride = (fn, params) async {
      calls[fn] = params;
      if (fn == 'wa_campaign_audience_preview') return _preview();
      if (fn == 'wa_campaign_create') return {'ok': true, 'campaign_id': 'c1', 'count': 12};
      return null;
    };
    bool? result;
    await tester.pumpWidget(_app(Builder(
      builder: (ctx) => Scaffold(
        body: TextButton(
          onPressed: () async {
            result = await Navigator.of(ctx).push<bool>(MaterialPageRoute(
              builder: (_) => OilChangeWhatsappCampaignCreateScreen(
                templates: const [_tpl],
                service: svc,
              ),
            ));
          },
          child: const Text('افتح'),
        ),
      ),
    )));
    await tester.tap(find.text('افتح'));
    await tester.pumpAndSettle();

    expect(find.text('12 زبون · يحتاج 24 رسالة · رصيدك 100'), findsOneWidget);
    expect(find.textContaining('اكتب العرض'), findsOneWidget);
    FilledButton send() => tester.widget(find.byKey(const Key('campaign-send')));
    expect(send().onPressed, isNull);

    await tester.enterText(find.byKey(const Key('campaign-offer')), 'خصم 10%');
    await tester.pumpAndSettle();
    expect(find.textContaining('عندنا عرض لسيارتك كامري: خصم 10%'), findsOneWidget);
    expect(send().onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('campaign-send')));
    await tester.pumpAndSettle();
    expect(find.text('إرسال لـ 12 زبون؟'), findsOneWidget);
    await tester.tap(find.byKey(const Key('campaign-confirm')));
    await tester.pumpAndSettle();

    expect(calls['wa_campaign_create']?['p_template_id'], 't1');
    expect(calls['wa_campaign_create']?['p_params'], {'offer': 'خصم 10%'});
    expect(result, isTrue);
  });

  testWidgets('الرصيد لا يكفي يمنع الإرسال برسالة واضحة', (tester) async {
    svc.rpcOverride = (fn, params) async => _preview(count: 80, balance: 50);
    const plain = WaCampaignTemplate(
      id: 't2',
      titleAr: 'تهنئة',
      bodyAr: 'مرحباً {الاسم}، كل عام وأنتم بخير من {المحل}.',
      status: 'approved',
    );
    await tester.pumpWidget(_app(OilChangeWhatsappCampaignCreateScreen(
      templates: const [plain],
      service: svc,
    )));
    await tester.pumpAndSettle();
    expect(find.textContaining('الرصيد لا يكفي: تحتاج 160 رسالة ورصيدك 50'), findsOneWidget);
    final FilledButton b = tester.widget(find.byKey(const Key('campaign-send')));
    expect(b.onPressed, isNull);
  });
}
