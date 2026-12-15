import 'package:supabase_flutter/supabase_flutter.dart';

import '../../navigation/content_navigation.dart';
import '../../services/permission_service.dart';
import '../../verticals/oil_change/services/oil_card_whatsapp_settings.dart';
import '../../verticals/oil_change/services/wa_custom_text_service.dart';
import '../../verticals/oil_change/services/wa_message_wallet_service.dart';
import '../../verticals/oil_change/utils/oil_card_lines.dart';
import '../assistant_tool.dart';
import '../assistant_tool_result.dart';
import '../exec/assistant_actions.dart';

/// نص رسائل واتساب التلقائية ومحفظتها من المساعد
/// (docs/specs/oil_card_text_custom_plan_ar.md §5 و§8).
///
/// القراءة: ترتيب حقول البطاقة وأسماؤها، وقوالب المحل لكل رسالة وما يُرسل الآن،
/// ورصيد المحفظة والشحنة القادمة. الكتابة ببطاقة تأكيد فقط.
List<AssistantTool> buildWaMessageTextTools({
  required bool Function(String routeId) canOpen,
  WaMessageTextBackend backend = const ServiceWaMessageTextBackend(),
}) => [
  WhatsappTextsStatusTool(backend),
  ProposeCardLayoutTool(backend, canOpen),
  ProposeCustomTextTool(backend, canOpen),
  ProposeTemplateChoiceTool(backend, canOpen),
];

const waMessageTextToolNames = {
  'whatsapp_texts_status',
  'propose_card_layout',
  'propose_custom_text',
  'propose_template_choice',
};

const _perm = [PermissionKeys.settingsApp];

/// ما تحتاجه الأدوات، ليُختبر بلا خادم.
abstract class WaMessageTextBackend {
  const WaMessageTextBackend();
  Future<OilCardWhatsappSettings> cardSettings();
  Future<void> saveCardSettings(OilCardWhatsappSettings s);
  Future<WaCustomTextState> customTexts();
  Future<WaCustomTextResult> submitCustomText(
    WaCustomTextKind kind,
    String body,
    String? title,
  );
  Future<WaCustomTextResult> chooseCustomText(WaCustomTextKind kind, String? id);
  Future<WaCustomTextResult> deleteCustomText(String id);
  Future<WaWalletSnapshot> wallet();
}

class ServiceWaMessageTextBackend extends WaMessageTextBackend {
  const ServiceWaMessageTextBackend();
  String get _uid => Supabase.instance.client.auth.currentUser?.id ?? '';
  @override
  Future<OilCardWhatsappSettings> cardSettings() =>
      OilCardWhatsappSettingsService.instance.load(_uid, fresh: true);
  @override
  Future<void> saveCardSettings(OilCardWhatsappSettings s) =>
      OilCardWhatsappSettingsService.instance.save(_uid, s);
  @override
  Future<WaCustomTextState> customTexts() => WaCustomTextService.instance.load();
  @override
  Future<WaCustomTextResult> submitCustomText(
    WaCustomTextKind kind,
    String body,
    String? title,
  ) => WaCustomTextService.instance.submit(kind, body, title: title);
  @override
  Future<WaCustomTextResult> chooseCustomText(WaCustomTextKind kind, String? id) =>
      WaCustomTextService.instance.choose(kind, id);
  @override
  Future<WaCustomTextResult> deleteCustomText(String id) =>
      WaCustomTextService.instance.delete(id);
  @override
  Future<WaWalletSnapshot> wallet() => WaMessageWalletService.instance.load();
}

String? _str(Object? v) {
  final t = v?.toString().trim();
  return t == null || t.isEmpty ? null : t;
}

List<String> _list(Object? v) => v is List
    ? [for (final e in v) if (_str(e) != null) _str(e)!]
    : (_str(v)?.split(RegExp(r'[،,]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList() ??
        const []);

String _norm(String s) => s
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ة', 'ه')
    .replaceAll('ى', 'ي')
    .replaceAll(RegExp(r'^ال'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// أسماء يقولها صاحب المحل لكل حقل.
const Map<String, List<String>> _fieldSynonyms = {
  'car': ['السيارة', 'سيارة', 'اللوحة', 'car'],
  'odometer': ['العداد', 'الكيلومتر', 'الغيار القادم', 'odometer'],
  'oil': ['الزيت', 'زيت', 'زيت المحرك', 'oil'],
  'hyd_gear': ['هيدروليك القير', 'زيت القير', 'القير', 'hyd_gear'],
  'hyd_power': ['هيدروليك الباور', 'الباور', 'hyd_power'],
  'filters': ['الفلاتر', 'الفلتر', 'فلتر', 'filters'],
  'products': ['المنتجات', 'المواد', 'products'],
  'services': ['الخدمات', 'خدمات', 'services'],
  'discount': ['الخصم', 'التخفيض', 'discount'],
  'payment': ['الحساب', 'الدفع', 'الإجمالي', 'المبلغ', 'payment'],
  'employee': ['الفني', 'العامل', 'الموظف', 'employee'],
  'notes': ['الملاحظات', 'ملاحظات', 'notes'],
};

String? fieldKeyFromAr(String raw) {
  final n = _norm(raw);
  for (final e in _fieldSynonyms.entries) {
    if (e.value.any((s) => _norm(s) == n)) return e.key;
  }
  for (final e in _fieldSynonyms.entries) {
    if (e.value.any((s) => _norm(s).contains(n) || n.contains(_norm(s)))) return e.key;
  }
  return null;
}

String _fieldAr(String key, Map<String, String> labels) =>
    labels[key] ?? oilCardFieldNamesAr[key] ?? key;

class WhatsappTextsStatusTool extends AssistantTool {
  const WhatsappTextsStatusTool(this.b);
  final WaMessageTextBackend b;

  @override
  String get name => 'whatsapp_texts_status';
  @override
  List<String> get requiredPermissions => _perm;
  @override
  Map<String, AssistantArgSpec> get args => const {};

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    try {
      final s = await b.cardSettings();
      final texts = await b.customTexts();
      final w = await b.wallet();
      final order = resolveOilCardFieldOrder(s.fieldOrder);
      Map<String, Object?> list(WaCustomTextKind k) {
        final mine = texts.of(k);
        final chosen = texts.chosen(k);
        return {
          'sending_with': chosen == null
              ? (k == WaCustomTextKind.followup ? 'قالب التذكير الحالي' : 'الرسالة الجاهزة')
              : _templateLabel(mine, chosen),
          'own_templates': [
            for (var i = 0; i < mine.length; i++)
              {
                'number': i + 1,
                'name': mine[i].title ?? 'قالبي ${i + 1}',
                'meta_status': mine[i].statusAr,
                'can_choose': mine[i].approved && chosen?.id != mine[i].id,
                'text': mine[i].body,
              },
          ],
          'free_slots': waCustomTextMaxPerKind - mine.length,
        };
      }

      return AssistantToolResult.success(name, [
        {
          'card_mode': s.isImage ? 'صورة' : 'نص',
          'card_fields_order': [
            for (final k in order)
              if (!s.hiddenFields.contains(k)) _fieldAr(k, s.fieldLabels),
          ],
          'card_hidden_fields': [for (final k in s.hiddenFields) _fieldAr(k, s.fieldLabels)],
          'rating_ask': s.ratingAsk,
          'official_whatsapp': texts.official,
          'card_templates': list(WaCustomTextKind.oilCard),
          'debt_templates': list(WaCustomTextKind.debt),
          'followup_templates': list(WaCustomTextKind.followup),
          'template_rule': 'كل قالب يمر بموافقة ميتا، ولا يتغير الإرسال حتى يختاره صاحب المحل (حد $waCustomTextMaxPerKind لكل رسالة)',
          'wallet_balance_messages': w.balance,
          'wallet_nearest_expiry': ?w.nearestExpiry?.toIso8601String().substring(0, 10),
          if (w.activeSubscriptionQty != null) ...{
            'annual_subscription_messages_per_month': w.activeSubscriptionQty,
            'annual_months_credited': '${w.monthsCredited ?? 0} من 12',
            'next_auto_credit': ?w.subscriptionNextCreditAt?.toIso8601String().substring(0, 10),
          },
          'package_rule': 'أقل باقة ${w.minQty} رسالة وتزيد ${w.stepQty}؛ السنوي يُشحن تلقائياً كل شهر، والشهري ينتهي بعد 30 يوماً',
        },
      ], source: 'من شكل بطاقة واتساب والمحفظة');
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

abstract class _Exec extends AssistantTool {
  const _Exec(this.b, this.canOpen);
  final WaMessageTextBackend b;
  final bool Function(String routeId) canOpen;

  @override
  List<String> get requiredPermissions => _perm;

  AssistantToolResult? denied() => canOpen(AppContentRoutes.oilWhatsappConnect)
      ? null
      : AssistantToolResult.failure(name, 'forbidden', needs: PermissionKeys.settingsApp);
}

/// «حط الزيت أول شي»، «سمّ الفني العامل»، «اخفِ الملاحظات».
class ProposeCardLayoutTool extends _Exec {
  const ProposeCardLayoutTool(super.b, super.canOpen);

  @override
  String get name => 'propose_card_layout';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'order': AssistantArgSpec(AssistantArgType.list),
    'hide': AssistantArgSpec(AssistantArgType.list),
    'show': AssistantArgSpec(AssistantArgType.list),
    'label_field': AssistantArgSpec(AssistantArgType.string),
    'label': AssistantArgSpec(AssistantArgType.string),
    'rating_ask': AssistantArgSpec(AssistantArgType.boolean),
    'reset': AssistantArgSpec(AssistantArgType.boolean),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    try {
      final cur = await b.cardSettings();
      var next = cur;
      final unknown = <String>[];
      List<String> keys(Object? v) {
        final out = <String>[];
        for (final f in _list(v)) {
          final k = fieldKeyFromAr(f);
          k == null ? unknown.add(f) : out.add(k);
        }
        return out;
      }

      if (args['reset'] == true) {
        next = next.copyWith(fieldOrder: const [], fieldLabels: const {});
      }
      final order = keys(args['order']);
      if (order.isNotEmpty) {
        next = next.copyWith(
          fieldOrder: resolveOilCardFieldOrder([...order, ...resolveOilCardFieldOrder(cur.fieldOrder)]),
        );
      }
      final hide = keys(args['hide']).where(oilCardHideableFields.containsKey);
      final show = keys(args['show']);
      if (hide.isNotEmpty || show.isNotEmpty) {
        next = next.copyWith(hiddenFields: {...next.hiddenFields, ...hide}..removeAll(show));
      }
      final lf = _str(args['label_field']);
      if (lf != null) {
        final k = fieldKeyFromAr(lf);
        if (k == null) {
          unknown.add(lf);
        } else {
          final l = cleanOilCardLabel(_str(args['label']) ?? '');
          final labels = {...next.fieldLabels};
          l.isEmpty ? labels.remove(k) : labels[k] = l;
          next = next.copyWith(fieldLabels: labels);
        }
      }
      if (args['rating_ask'] is bool) next = next.copyWith(ratingAsk: args['rating_ask'] as bool);

      if (unknown.isNotEmpty) {
        return AssistantToolResult.success(name, [
          {'unknown_fields': unknown, 'fields': oilCardFieldNamesAr.values.toList()},
        ]);
      }
      if (next == cur) {
        return AssistantToolResult.success(name, [{'no_change': true}]);
      }
      final chosen = next;
      final actionId = AssistantActions.register((_) async {
        await b.saveCardSettings(chosen);
        return null;
      }, label: 'شكل بطاقة واتساب');
      final row = {
        'order': [
          for (final k in resolveOilCardFieldOrder(chosen.fieldOrder))
            if (!chosen.hiddenFields.contains(k)) _fieldAr(k, chosen.fieldLabels),
        ].join(' ← '),
        'hidden': [for (final k in chosen.hiddenFields) _fieldAr(k, chosen.fieldLabels)].join('، '),
        'rating_ask': chosen.ratingAsk,
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

String _templateLabel(List<WaCustomText> mine, WaCustomText t) {
  final i = mine.indexWhere((e) => e.id == t.id);
  return t.title ?? 'قالبي ${i + 1}';
}

WaCustomTextKind? _kindArg(Object? v) => WaCustomTextKind.fromId(_str(v));

/// قالب جديد يبنيه صاحب المحل ← يُرفع لميتا. لا يغيّر الإرسال حتى يختاره.
class ProposeCustomTextTool extends _Exec {
  const ProposeCustomTextTool(super.b, super.canOpen);

  @override
  String get name => 'propose_custom_text';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'kind': AssistantArgSpec(
      AssistantArgType.string,
      required: true,
      allowed: {'oil_card', 'debt', 'followup'},
    ),
    'body': AssistantArgSpec(AssistantArgType.string),
    'title': AssistantArgSpec(AssistantArgType.string),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    final kind = _kindArg(args['kind']);
    if (kind == null) return AssistantToolResult.failure(name, 'bad_kind');
    try {
      final state = await b.customTexts();
      if (!state.official) {
        return AssistantToolResult.success(name, [{'needs_official_whatsapp': true}]);
      }
      if (state.full(kind)) {
        return AssistantToolResult.success(name, [
          {'limit_reached': waCustomTextMaxPerKind, 'hint': 'يحذف قالباً لا يستعمله أولاً'},
        ]);
      }
      final body = _str(args['body']);
      if (body == null) {
        return AssistantToolResult.success(name, [
          {
            'ask_body': true,
            'tokens': [for (final t in waCustomTextTokens[kind]!) '${t.token} = ${t.hintAr}'],
            'starter': waCustomTextStarter[kind],
          },
        ]);
      }
      final problem = waCustomTextProblemAr(kind, body);
      if (problem != null) {
        return AssistantToolResult.success(name, [{'problem': problem, 'body': body}]);
      }
      final title = _str(args['title']);
      final actionId = AssistantActions.register((_) async {
        final r = await b.submitCustomText(kind, body, title);
        return r.ok ? null : r.messageAr;
      }, label: 'قالب ${kind.titleAr}');
      final row = {
        'kind': kind.titleAr,
        'title': ?title,
        'body': body,
        'sample': renderWaCustomText(kind, body, const {}, useExamples: true),
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}

/// «خلّي قالب رمضان هو اللي ينرسل»، «رجّع الرسالة الجاهزة»، «احذف قالبي 2».
/// template: رقم القالب أو اسمه، أو ready للجاهز.
class ProposeTemplateChoiceTool extends _Exec {
  const ProposeTemplateChoiceTool(super.b, super.canOpen);

  @override
  String get name => 'propose_template_choice';
  @override
  Map<String, AssistantArgSpec> get args => const {
    'kind': AssistantArgSpec(
      AssistantArgType.string,
      required: true,
      allowed: {'oil_card', 'debt', 'followup'},
    ),
    'template': AssistantArgSpec(AssistantArgType.string, required: true),
    'delete': AssistantArgSpec(AssistantArgType.boolean),
  };

  @override
  Future<AssistantToolResult> run(Map<String, Object?> args, AssistantToolContext ctx) async {
    final no = denied();
    if (no != null) return no;
    final kind = _kindArg(args['kind']);
    if (kind == null) return AssistantToolResult.failure(name, 'bad_kind');
    final want = _str(args['template']) ?? '';
    final delete = args['delete'] == true;
    try {
      final state = await b.customTexts();
      final mine = state.of(kind);
      final chosen = state.chosen(kind);
      final ready = {'ready', 'الجاهزة', 'الرسالة الجاهزة', 'الجاهز'}.contains(want) ||
          _norm(want).contains('جاهز');
      WaCustomText? pick;
      if (!ready) {
        final n = int.tryParse(want.replaceAll(RegExp(r'[^0-9٠-٩]'), '')
            .replaceAllMapped(RegExp('[٠-٩]'), (m) => '${'٠١٢٣٤٥٦٧٨٩'.indexOf(m[0]!)}'));
        if (n != null && n >= 1 && n <= mine.length) pick = mine[n - 1];
        pick ??= mine.where((t) => t.title != null && _norm(t.title!) == _norm(want)).firstOrNull;
        pick ??= mine
            .where((t) => t.title != null && _norm(t.title!).contains(_norm(want)))
            .firstOrNull;
      }
      final options = [
        if (kind != WaCustomTextKind.followup) 'الرسالة الجاهزة',
        for (var i = 0; i < mine.length; i++) '${i + 1}: ${mine[i].title ?? 'قالبي ${i + 1}'} (${mine[i].statusAr})',
      ];
      if (!ready && pick == null) {
        return AssistantToolResult.success(name, [{'ask_template': true, 'options': options}]);
      }
      if (delete) {
        if (pick == null) return AssistantToolResult.success(name, [{'cannot_delete_ready': true}]);
        if (chosen?.id == pick.id) {
          return AssistantToolResult.success(name, [{'in_use_choose_other_first': true}]);
        }
        final t = pick;
        final actionId = AssistantActions.register((_) async {
          final r = await b.deleteCustomText(t.id);
          return r.ok ? null : r.messageAr;
        }, label: 'حذف قالب');
        final row = {
          'kind': kind.titleAr,
          'delete': _templateLabel(mine, t),
          'awaiting_confirm': true,
        };
        return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
      }
      if (ready && kind == WaCustomTextKind.followup) {
        return AssistantToolResult.success(name, [{'followup_has_no_ready': true, 'options': options}]);
      }
      if (pick != null && !pick.approved) {
        return AssistantToolResult.success(name, [
          {'not_approved_yet': pick.statusAr, 'template': _templateLabel(mine, pick)},
        ]);
      }
      if ((ready && chosen == null) || (pick != null && chosen?.id == pick.id)) {
        return AssistantToolResult.success(name, [{'already_in_use': true}]);
      }
      final id = pick?.id;
      final actionId = AssistantActions.register((_) async {
        final r = await b.chooseCustomText(kind, id);
        return r.ok ? null : r.messageAr;
      }, label: 'قالب ${kind.titleAr}');
      final row = {
        'kind': kind.titleAr,
        'from': chosen == null ? 'الرسالة الجاهزة' : _templateLabel(mine, chosen),
        'to': pick == null ? 'الرسالة الجاهزة' : _templateLabel(mine, pick),
        if (pick != null) 'sample': renderWaCustomText(kind, pick.body, const {}, useExamples: true),
        'awaiting_confirm': true,
      };
      return AssistantToolResult.success(name, [row], extra: {'action_id': actionId, ...row});
    } catch (_) {
      return AssistantToolResult.failure(name, 'offline');
    }
  }
}
