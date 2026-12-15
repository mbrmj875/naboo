import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/assistant_tool_registry.dart';
import 'package:naboo/assistant/assistant_tool_result.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/wa_message_text_tools.dart';
import 'package:naboo/assistant/ui/assistant_card_mapper.dart';
import 'package:naboo/assistant/ui/assistant_view_models.dart';
import 'package:naboo/verticals/oil_change/services/oil_card_whatsapp_settings.dart';
import 'package:naboo/verticals/oil_change/services/wa_custom_text_service.dart';
import 'package:naboo/verticals/oil_change/services/wa_message_wallet_service.dart';

WaCustomText _t(String id, WaCustomTextKind k, String status, {String? title}) =>
    WaCustomText(id: id, kind: k, body: 'مرحباً {الاسم} شكراً لكم', status: status, title: title);

class _Fake extends WaMessageTextBackend {
  OilCardWhatsappSettings s = const OilCardWhatsappSettings(mode: OilCardWhatsappMode.text);
  OilCardWhatsappSettings? saved;
  WaCustomTextState state = WaCustomTextState(
    texts: [
      _t('a', WaCustomTextKind.debt, 'approved', title: 'قالب رمضان'),
      _t('b', WaCustomTextKind.debt, 'pending'),
      _t('f', WaCustomTextKind.followup, 'approved', title: 'قالبي الحالي'),
    ],
    choices: const {WaCustomTextKind.followup: 'f'},
  );
  final submitted = <(WaCustomTextKind, String, String?)>[];
  final chosen = <(WaCustomTextKind, String?)>[];
  final deleted = <String>[];
  @override
  Future<OilCardWhatsappSettings> cardSettings() async => s;
  @override
  Future<void> saveCardSettings(OilCardWhatsappSettings x) async => saved = x;
  @override
  Future<WaCustomTextState> customTexts() async => state;
  @override
  Future<WaCustomTextResult> submitCustomText(WaCustomTextKind k, String body, String? title) async {
    submitted.add((k, body, title));
    return (ok: true, status: 'pending', messageAr: 'ok');
  }

  @override
  Future<WaCustomTextResult> chooseCustomText(WaCustomTextKind k, String? id) async {
    chosen.add((k, id));
    return (ok: true, status: null, messageAr: 'ok');
  }

  @override
  Future<WaCustomTextResult> deleteCustomText(String id) async {
    deleted.add(id);
    return (ok: true, status: null, messageAr: 'ok');
  }

  @override
  Future<WaWalletSnapshot> wallet() async => WaWalletSnapshot(
    balance: 1743,
    frozen: false,
    sendBlocked: false,
    walletExempt: false,
    activeSubscriptionQty: 1000,
    monthsCredited: 2,
    subscriptionNextCreditAt: DateTime(2026, 12, 28),
  );
}

void main() {
  late _Fake fake;
  late AssistantToolRegistry reg;
  final owner = const AssistantToolContext(isOwner: true, can: _none, level: AssistantLevel.full).forTurn('t');
  String actionOf(AssistantToolResult r) => r.extra['action_id'] as String;

  setUp(() {
    fake = _Fake();
    reg = AssistantToolRegistry(tools: buildWaMessageTextTools(canOpen: (_) => true, backend: fake));
  });

  test('الحالة: القوائم وما يُرسل الآن والشحنة القادمة', () async {
    expect(reg.names.toSet(), waMessageTextToolNames);
    final r = await reg.execute('whatsapp_texts_status', {}, owner);
    final row = r.rows.single;
    expect(row['wallet_balance_messages'], 1743);
    expect(row['next_auto_credit'], '2026-12-28');
    final debt = row['debt_templates'] as Map;
    expect(debt['sending_with'], 'الرسالة الجاهزة');
    expect((debt['own_templates'] as List).first['can_choose'], isTrue);
    expect(debt['free_slots'], 3);
    expect((row['followup_templates'] as Map)['sending_with'], 'قالبي الحالي');
  });

  test('ترتيب بالعربي واسم جديد ببطاقة، ولا حفظ قبل الضغط', () async {
    final r = await reg.execute('propose_card_layout', {
      'order': ['الزيت', 'الحساب'],
      'hide': ['الفني'],
      'label_field': 'الزيت',
      'label': 'زيت المحرك',
    }, owner);
    expect('${r.rows.single['order']}', startsWith('زيت المحرك ← الإجمالي'));
    expect(fake.saved, isNull);
    expect(AssistantCardMapper.fromResult(r), isA<AssistantConfirmCard>());
    await AssistantActions.run(actionOf(r));
    expect(fake.saved!.fieldOrder.take(2), ['oil', 'payment']);
    expect(fake.saved!.hiddenFields, {'employee'});
    expect(fake.saved!.fieldLabels, {'oil': 'زيت المحرك'});
  });

  test('قالب جديد: يُفحص، ثم بطاقة، ثم يُرفع عند الضغط مع اسمه', () async {
    final bad = await reg.execute('propose_custom_text', {
      'kind': 'oil_card',
      'body': 'أهلاً {الاسم}، عندنا خصم اليوم.',
    }, owner);
    expect('${bad.rows.single['problem']}', contains('الترويج'));
    final ask = await reg.execute('propose_custom_text', {'kind': 'followup'}, owner);
    expect(ask.rows.single['ask_body'], isTrue);
    const body = 'مرحباً {الاسم}، عليك {المبلغ} لدى {المحل} منذ {منذ}. شكراً لك.';
    final r = await reg.execute('propose_custom_text', {'kind': 'debt', 'body': body, 'title': 'لطيف'}, owner);
    expect('${r.rows.single['sample']}', contains('75,000 د.ع'));
    expect(AssistantCardMapper.fromResult(r), isA<AssistantConfirmCard>());
    expect(fake.submitted, isEmpty);
    await AssistantActions.run(actionOf(r));
    expect(fake.submitted.single, (WaCustomTextKind.debt, body, 'لطيف'));
  });

  test('بلا ربط رسمي أو عند الحد: لا قالب جديد', () async {
    fake.state = const WaCustomTextState(official: false);
    final r = await reg.execute('propose_custom_text', {'kind': 'debt', 'body': 'x'}, owner);
    expect(r.rows.single['needs_official_whatsapp'], isTrue);
    fake.state = WaCustomTextState(
      texts: [for (var i = 0; i < 5; i++) _t('$i', WaCustomTextKind.oilCard, 'pending')],
    );
    final full = await reg.execute('propose_custom_text', {'kind': 'oil_card', 'body': 'x'}, owner);
    expect(full.rows.single['limit_reached'], 5);
  });

  test('الاختيار: بالاسم بعد موافقة ميتا فقط، والجاهز، والحذف', () async {
    final wait = await reg.execute('propose_template_choice', {'kind': 'debt', 'template': '2'}, owner);
    expect(wait.rows.single['not_approved_yet'], contains('بانتظار'));
    final r = await reg.execute('propose_template_choice', {'kind': 'debt', 'template': 'رمضان'}, owner);
    expect(r.rows.single['to'], 'قالب رمضان');
    expect(fake.chosen, isEmpty);
    await AssistantActions.run(actionOf(r));
    expect(fake.chosen.single, (WaCustomTextKind.debt, 'a'));
    final ready = await reg.execute('propose_template_choice', {'kind': 'followup', 'template': 'ready'}, owner);
    expect(ready.rows.single['followup_has_no_ready'], isTrue);
    final inUse = await reg.execute(
      'propose_template_choice', {'kind': 'followup', 'template': '1', 'delete': true}, owner);
    expect(inUse.rows.single['in_use_choose_other_first'], isTrue);
    final del = await reg.execute(
      'propose_template_choice', {'kind': 'debt', 'template': '2', 'delete': true}, owner);
    expect(AssistantCardMapper.fromResult(del), isA<AssistantConfirmCard>());
    await AssistantActions.run(actionOf(del));
    expect(fake.deleted.single, 'b');
  });
}

bool _none(String _) => false;
