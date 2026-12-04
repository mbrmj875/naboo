import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/assistant_tool_registry.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/wa_campaign_tools.dart';
import 'package:naboo/assistant/ui/assistant_card_mapper.dart';
import 'package:naboo/assistant/ui/assistant_view_models.dart';
import 'package:naboo/services/permission_service.dart';
import 'package:naboo/verticals/oil_change/services/wa_campaign_service.dart';

class _Fake extends WaCampaignBackend {
  List<WaCampaignTemplate> tpls = const [
    WaCampaignTemplate(
      id: 't1',
      titleAr: 'عرض الشهر',
      bodyAr: 'مرحباً {الاسم}، عندنا {العرض} لسيارتك {السيارة}. ننتظرك.',
      status: 'approved',
    ),
  ];
  List<WaCampaign> camps = const [];
  int balance = 500;
  final created = <Map<String, Object?>>[];
  final cancelled = <String>[];
  WaAudienceFilter? lastFilter;

  @override
  Future<List<WaCampaignTemplate>> templates() async => tpls;
  @override
  Future<List<WaReadyTemplate>> readyCatalog() async => const [
        WaReadyTemplate(key: 'eid', titleAr: 'تهنئة العيد', bodyAr: 'كل عام وأنتم بخير يا {الاسم} من {المحل}.'),
      ];
  @override
  Future<List<WaCampaign>> campaigns() async => camps;
  @override
  Future<WaAudiencePreview> preview(WaAudienceFilter f, {int limit = 3}) async {
    lastFilter = f;
    final n = f.cars.isNotEmpty ? 7 : (f.absentDays != null ? 40 : 120);
    return WaAudiencePreview(
      allowed: true,
      count: n,
      unitsNeeded: n * 2,
      balance: balance,
      rows: const [WaAudienceRow(phone: '9647700000000', name: 'علي', car: 'كامري')],
    );
  }

  @override
  Future<List<({String car, int count})>> carList() async => const [
        (car: 'كامري', count: 7),
        (car: 'النترا', count: 4),
      ];
  @override
  Future<Map<String, dynamic>> create({
    required String templateId,
    required WaAudienceFilter filter,
    String? offer,
    String? title,
  }) async {
    created.add({'t': templateId, 'f': filter.toJson(), 'offer': offer});
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> cancel(String id) async {
    cancelled.add(id);
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> resume(String id) async => {'ok': true};
  @override
  Future<({bool ok, String? templateId, String? messageAr})> useReady(String key) async =>
      (ok: true, templateId: 'n1', messageAr: null);
  @override
  Future<({bool ok, String? templateId, String? messageAr})> saveAndSubmit({
    required String title,
    required String body,
  }) async => (ok: true, templateId: 'n2', messageAr: null);
}

void main() {
  late _Fake fake;
  late AssistantToolRegistry reg;
  final owner = const AssistantToolContext(isOwner: true, can: _none, level: AssistantLevel.full).forTurn('t');

  setUp(() {
    fake = _Fake();
    reg = AssistantToolRegistry(tools: buildWaCampaignTools(canOpen: (_) => true, backend: fake));
  });

  String actionOf(dynamic r) => r.extra['action_id'] as String;

  test('الأدوات للمالك ولمن يملك إعدادات التطبيق فقط', () {
    expect(reg.names.toSet(), waCampaignToolNames);
    final worker = AssistantToolContext(isOwner: false, can: (_) => false, level: AssistantLevel.full);
    expect(reg.allowedNames(worker), isEmpty);
    final admin = AssistantToolContext(
      isOwner: false,
      can: (k) => k == PermissionKeys.settingsApp,
      level: AssistantLevel.full,
    );
    expect(reg.allowedNames(admin).toSet(), waCampaignToolNames);
  });

  test('العرض مطلوب، ثم بطاقة بالعدد والكلفة، ولا إرسال قبل الضغط', () async {
    var r = await reg.execute('propose_campaign', {}, owner);
    expect(r.rows.single['ask_offer'], isTrue);

    r = await reg.execute('propose_campaign', {'offer': 'خصم 10%', 'cars': ['كامري']}, owner);
    expect(r.rows.single['customers'], 7);
    expect(r.rows.single['messages_needed'], 14);
    expect(fake.lastFilter!.cars, ['كامري']);
    expect('${r.rows.single['sample']}', contains('عندنا خصم 10% لسيارتك كامري'));
    expect(fake.created, isEmpty);

    final card = AssistantCardMapper.fromResult(r) as AssistantConfirmCard;
    expect(card.confirmLabel, 'أرسل لـ 7 زبون');

    await AssistantActions.run(actionOf(r));
    expect(fake.created.single['offer'], 'خصم 10%');
    expect(fake.created.single['f'], {'cars': ['كامري']});
  });

  test('الرصيد لا يكفي، وحملة جارية، وبلا قالب معتمد', () async {
    fake.balance = 10;
    var r = await reg.execute('propose_campaign', {'offer': 'x'}, owner);
    expect(r.rows.single['insufficient_balance'], isTrue);

    fake.camps = [
      WaCampaign(id: 'c1', titleAr: 'عرض', status: 'sending', total: 50, sent: 20, failed: 0, skipped: 0, createdAt: DateTime(2026)),
    ];
    r = await reg.execute('propose_campaign', {'offer': 'x'}, owner);
    expect(r.rows.single['campaign_running'], isTrue);

    fake.camps = const [];
    fake.tpls = const [];
    r = await reg.execute('propose_campaign', {}, owner);
    expect(r.rows.single['no_approved_template'], isTrue);
    expect(r.rows.single['ready_templates'], ['تهنئة العيد']);
  });

  test('إلغاء الباقي ببطاقة، والقالب الخاص يُفحص قبل البطاقة', () async {
    fake.camps = [
      WaCampaign(id: 'c1', titleAr: 'عرض', status: 'sending', total: 50, sent: 20, failed: 0, skipped: 0, createdAt: DateTime(2026)),
    ];
    final r = await reg.execute('propose_campaign_control', {'action': 'cancel'}, owner);
    expect(r.rows.single['remaining'], 30);
    expect(fake.cancelled, isEmpty);
    await AssistantActions.run(actionOf(r));
    expect(fake.cancelled, ['c1']);

    final bad = await reg.execute('propose_campaign_template', {'body': '{الاسم} عرض اليوم عندنا'}, owner);
    expect('${bad.rows.single['problem']}', contains('يبدأ بمتغير'));
    final ready = await reg.execute('propose_campaign_template', {'ready': 'العيد'}, owner);
    expect(ready.rows.single['awaiting_confirm'], isTrue);

    final st = await reg.execute('campaign_status', {}, owner);
    expect(st.rows.single['open_campaign'], isA<Map>());
    expect(st.rows.single['customers_with_whatsapp'], 120);
  });
}

bool _none(String _) => false;
