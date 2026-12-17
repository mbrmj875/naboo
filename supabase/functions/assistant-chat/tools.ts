/**
 * تعريفات أدوات المساعد التي يُعلنها الخادم للنموذج (4.2–4.5، 4.13ب، 4.13ج).
 *
 * الهاتف يرسل أسماء الأدوات المسموحة للمستخدم الحالي، والخادم يعلن تعريفاتها فقط.
 * اسم لا يعرفه الخادم يُتجاهل. التنفيذ والفحص كلاهما على الجهاز، فالتعريف هنا
 * لا يمنح صلاحية: هو وصف للنموذج فقط.
 *
 * المعطيات مقصودة بسيطة: التواريخ كلمات (today، this_week…) يحوّلها الهاتف،
 * والمبالغ لا تُطلب من النموذج إلا بالدينار الصحيح حين يكتبها المستخدم نفسه.
 */

type Schema = Record<string, unknown>;

const str = (description: string, extra: Schema = {}): Schema => ({ type: 'string', description, ...extra });
const int = (description: string): Schema => ({ type: 'integer', description });
const num = (description: string): Schema => ({ type: 'number', description });
const bool = (description: string): Schema => ({ type: 'boolean', description });
const obj = (properties: Record<string, Schema>, required: string[] = []): Schema => ({
  type: 'object',
  properties,
  required,
  additionalProperties: false,
});

const PERIOD = str('الفترة', {
  enum: ['today', 'yesterday', 'this_week', 'last_week', 'this_month', 'last_month', 'custom'],
});
const FROM = str('بداية الفترة YYYY-MM-DD عند custom فقط');
const TO = str('نهاية الفترة YYYY-MM-DD عند custom فقط');
const KIND = str('نوع الصنف', { enum: ['oil', 'hydraulic', 'filter', 'general'] });

type ToolDef = { description: string; parameters: Schema };

export const TOOL_DEFS: Record<string, ToolDef> = {
  // ------------------------------------------------ الإرشاد (4.4)
  ui_describe: {
    description: 'وصف شاشات التطبيق وأزرارها الحقيقية من خريطة الشاشات. استعملها قبل شرح خطوات داخل شاشة.',
    parameters: obj({ route_ids: { type: 'array', items: { type: 'string' }, maxItems: 3 } }, ['route_ids']),
  },
  ui_navigate: {
    description: 'افتح شاشة في التطبيق. استعملها لكل سؤال «وين» أو «شلون أسوي» عن مكان أو عملية.',
    parameters: obj({ route_id: str('معرّف الشاشة من خريطة الشاشات') }, ['route_id']),
  },
  ui_highlight: {
    description: 'أشّر على عنصر واحد في الشاشة الحالية مع شرح قصير.',
    parameters: obj({
      anchor_id: str('معرّف العنصر'),
      title: str('عنوان قصير'),
      body: str('شرح سطر واحد'),
      await_tap: bool('انتظر ضغط المستخدم على العنصر'),
    }, ['anchor_id', 'title', 'body']),
  },
  ui_guide: {
    description: 'إرشاد خطوة بخطوة عبر عدة عناصر أو شاشات.',
    parameters: obj({
      steps: {
        type: 'array',
        maxItems: 8,
        items: obj({
          route_id: str('الشاشة'),
          anchor_id: str('العنصر'),
          title: str('العنوان'),
          body: str('الشرح'),
          await_tap: bool('انتظر الضغط'),
        }, ['route_id', 'anchor_id', 'title', 'body']),
      },
      title: str('عنوان الإرشاد'),
    }, ['steps']),
  },
  ui_start_tour: {
    description: 'ابدأ جولة تعريفية جاهزة.',
    parameters: obj({ tour_id: str('معرّف الجولة') }, ['tour_id']),
  },
  setup_status: {
    description: 'حالة تجهيز المحل (الزيوت، أجرة الغيار، الموظفون، واتساب، الطابعة) والناقص بالترتيب. فقط حين يطلب المستخدم «جهّز محلي معي».',
    parameters: obj({}),
  },

  // ------------------------------------------------ القراءة (4.3)
  stock_search: {
    description:
      'ابحث في مخزون المحل بالاسم أو الماركة أو اللزوجة. يعيد الكمية وسعر البيع وحالة التنبيه. ' +
      'كلمة عامة وحدها مثل «زيت» أو «فلتر»: ابحث بها ولا تسأل أولاً، فالأداة تعيد كل المطابق ويظهر للمستخدم أزراراً يختار منها.',
    parameters: obj({ query: str('ما كتبه المستخدم، مثل 5W-30 أو فلتر كورولا'), kind: KIND, limit: int('حتى 20') }, ['query']),
  },
  stock_low: {
    description: 'الأصناف الناقصة أو المنتهية.',
    parameters: obj({ kind: KIND }),
  },
  product_detail: {
    description: 'تفاصيل صنف واحد: العبوات، الكمية لكل مخزن، الأسعار. سعر الشراء يظهر فقط لمن يملك الصلاحية المالية.',
    parameters: obj({ product_id: str('المعرّف إن عُرف'), name: str('الاسم إن لم يُعرف المعرّف') }),
  },
  oil_card_find: {
    description: 'ابحث في بطاقات تبديل الزيت: المعلّقة، اليوم، بلوحة أو باسم زبون.',
    parameters: obj({
      card_id: str('معرّف البطاقة من سياق الشاشة فقط'),
      plate: str('رقم اللوحة'),
      customer: str('اسم الزبون'),
      period: PERIOD,
      from: FROM,
      to: TO,
      status: str('الحالة', { enum: ['pending', 'invoiced', 'any'] }),
    }),
  },
  car_history: {
    description: 'سجل سيارة باللوحة: آخر 5 زيارات، الزيت، العدّاد، والموعد القادم. استعملها لكل سؤال عن سيارة بلوحتها: «اجت قبل؟»، «شوكت آخر مرة»، «عدادها»، «شنو حطينا الها».',
    parameters: obj({ plate: str('رقم اللوحة'), customer_id: str('معرّف الزبون') }),
  },
  sales_summary: {
    description: 'ملخص المبيعات لفترة وقناة: العدد والإجمالي والمتوسط والمرتجعات.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO, channel: str('القناة', { enum: ['oil', 'direct', 'wash', 'all'] }) }, ['period']),
  },
  top_products: {
    description: 'الأصناف الأكثر مبيعاً في فترة.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO, limit: int('حتى 20') }, ['period']),
  },
  debts_summary: {
    description: 'الديون المفتوحة: صف الإجمالي (open_total وdebtors)، ثم صف لكل مدين (customer وamount وinvoices) مرتبة من الأكبر ديناً إلى الأصغر (حتى 10)، أو ديون زبون محدد. «أكثر واحد عليه» هو أول صف فيه customer.',
    parameters: obj({ customer: str('اسم الزبون إن سُئل عن واحد') }),
  },
  cash_summary: {
    description: 'الصندوق (القاصة): الرصيد والداخل والخارج والمصاريف.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO }),
  },
  expenses_summary: {
    description: 'المصروفات المدفوعة في فترة: الصف الأول الإجمالي مع الفترة السابقة بنفس الطول (change_pct) ونسبتها من المبيعات والمستحق غير المدفوع، ثم صف لكل تصنيف. «كم صرفنا على المولدة» = category مولدة. الافتراضي هذا الشهر.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO, category: str('التصنيف إن سأل عن واحد (مولدة، إيجار، رواتب، كهرباء…)') }),
  },
  staff_status: {
    description: 'الوردية المفتوحة ومن يعمل الآن وعدد فواتير الوردية.',
    parameters: obj({}),
  },
  ratings_summary: {
    description: 'تقييمات الزبائن: المتوسط والعدد والتفصيل حسب الموظف.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO }),
  },
  wa_status: {
    description: 'حالة واتساب: الاتصال، والرسائل المرسلة والواصلة والفاشلة.',
    parameters: obj({ period: PERIOD, from: FROM, to: TO }),
  },
  customer_find: {
    description: 'ابحث عن زبون: الاسم وآخر زيارة والدين المفتوح. رقم الهاتف لا يُعاد لك، لكن بطاقة الزبون على الهاتف تعرضه مع زرّي اتصال وواتساب، فاستدعِها إذا طُلب رقم زبون.',
    parameters: obj({ query: str('الاسم أو جزء منه') }, ['query']),
  },

  // ------------------------------------------------ الإضافية (4.13ب، 4.13ج)
  reorder_suggest: {
    description:
      'اقتراح طلبية من المورد: لكل صنف المتوفر ويكفي كم يوماً والكمية المقترحة لثلاثين يوماً، ومعها الناقص تحت حدّه بلا مبيعات. ' +
      'اترك kind فارغاً إلا إذا ذكر المستخدم نوعاً بعينه (زيوت، فلاتر).',
    parameters: obj({ kind: KIND }),
  },
  due_customers: {
    description: 'الزبائن الذين حان موعد غيارهم أو تأخروا.',
    parameters: obj({ days_ahead: int('الأيام القادمة، الافتراضي 7') }),
  },
  compare_periods: {
    description: 'قارن فترتين: عدد السيارات ومتوسط الفاتورة والقنوات والأصناف والموظفين.',
    parameters: obj({ a: PERIOD, b: PERIOD }, ['a', 'b']),
  },
  account_audit: {
    description: 'فحص الحساب لصاحب المحل: مخزون سالب، صنف بلا سعر شراء، بيع تحت الكلفة، بطاقات معلّقة قديمة، ديون قديمة.',
    parameters: obj({}),
  },
  calc: {
    description:
      'حاسبة الورشة. الهاتف يحسب، أنت تختار الدالة وتملأ المعطيات فقط، والمبالغ بالدينار. ' +
      'liter_price_from_bulk {bulk_price_iqd, liters}: سعر اللتر من سعر برميل أو جالون. ' +
      'bottles_for_capacity {capacity_l, bottle_l}: كم عبوة لسعة محرك. ' +
      'next_change_km {odometer, interval_km}: عداد الغيار القادم. ' +
      'full_change_total {liters, liter_price_iqd, filter_price_iqd?, labor_iqd?}: كلفة غيار كامل. ' +
      'qty_times_price {qty, unit_price_iqd}: كمية × سعر الواحد، مثل «4 لتر بـ 7000 اللتر» أو «3 علب بـ 28000». ' +
      'percent_off {amount_iqd, percent}: خصم بنسبة مئوية والمبلغ بعده. ' +
      'لمجموع عدة أسطر احسب كل سطر بـ qty_times_price ثم اجمع النتائج كما هي.',
    parameters: obj({
      fn: str('الدالة', {
        enum: [
          'liter_price_from_bulk',
          'bottles_for_capacity',
          'next_change_km',
          'full_change_total',
          'qty_times_price',
          'percent_off',
        ],
      }),
      args: { type: 'object', description: 'معطيات الدالة بأسمائها المذكورة في الوصف' },
    }, ['fn', 'args']),
  },
  my_performance: {
    description: 'أداء المستخدم الحالي فقط: بطاقاته اليوم والأسبوع ومتوسط تقييم زبائنه.',
    parameters: obj({ period: PERIOD }),
  },
  day_summary: {
    description: 'ملخص اليوم حسب صلاحية المستخدم.',
    parameters: obj({}),
  },
  purchase_history: {
    description:
      'سجل شراء صنف من الموردين. landed_unit_fils = الكلفة الواصلة للقطعة (سعر الشراء + نصيبها من النقل والتحميل والجمرك)، و costs_share_fils = نصيبها من تكاليف قائمة الشراء.',
    parameters: obj({ product_id: str('المعرّف'), name: str('الاسم') }),
  },
  naboo_account: {
    description: 'حساب المحل في نابو: الاشتراك وتاريخ الانتهاء ورصيد رسائل واتساب.',
    parameters: obj({}),
  },
  car_spec: {
    description: 'مواصفات سيارة من دليل نابو: زيت المحرك (السعة مع الفلتر، اللزوجة، المواصفة، الفلتر، الفترة) وبقية السوائل إن وُجدت: زيت القير gear_oil، البريك brake_fluid، ماء الراديتر coolant، الهيدروليك power_steering، الدبل differential_oil، ودرجة الثقة.',
    parameters: obj({
      make: str('الشركة'),
      model: str('الموديل'),
      year: int('سنة الصنع'),
      engine: str('المحرك أو السعة'),
      fuel: str('الوقود', { enum: ['petrol', 'diesel', 'hybrid'] }),
      nickname: str('اسم السيارة كما قاله المستخدم بالضبط إن كان دارجاً («شاص»، «سفاري»، «جكسارة»)'),
      odometer_km: int('العداد بالكيلومتر إن عُرف'),
      origin: str('الوارد إن عُرف', { enum: ['gulf', 'us', 'korea', 'iraq_agency', 'europe', 'china', 'other'] }),
      swapped_engine: str('إن كانت المكينة مبدّلة: المكينة المركّبة («2.4»)'),
      swapped_gear: str('إن كان الكير مبدّلاً: نوع الكير المركّب'),
      vehicle_key: str('رقم الشاصي أو اللوحة إن عُرف، ليُقرأ ملف السيارة المحفوظ'),
    }, ['make', 'model']),
  },
  vehicle_profile: {
    description: 'احفظ ملف السيارة العراقية مرة واحدة: الوارد (خليجي/أمريكي/كوري/وكالة عراقية…)، وهل المكينة أو الكير مبدّل. يُقرأ تلقائياً في car_spec وvin_decode بنفس رقم الشاصي أو اللوحة.',
    parameters: obj({
      vehicle_key: str('رقم الشاصي أو اللوحة'),
      origin: str('الوارد', { enum: ['gulf', 'us', 'korea', 'iraq_agency', 'europe', 'china', 'other'] }),
      swapped_engine: str('المكينة المركّبة إن كانت مبدّلة («2.4»، «3.5 V6»)'),
      swapped_gear: str('الكير المركّب إن كان مبدّلاً («أوتوماتيك 6 سرعات»، «CVT»، «عادي»)'),
      note: str('ملاحظة قصيرة'),
    }, ['vehicle_key']),
  },
  vin_decode: {
    description: 'افهم السيارة من رقم الشاصي (VIN، 17 خانة) مكتوباً أو مقروءاً من صورة لوحة الشاصي أو ملصق الزجاج. إن عُرفت كاملة ترجع مواصفاتها وكل زيوتها مثل car_spec، وإلا الشركة والسنة فقط.',
    parameters: obj({ vin: str('رقم الشاصي كما هو، 17 خانة'), odometer_km: int('العداد بالكيلومتر إن عُرف') }, ['vin']),
  },
  memory_save: {
    description: 'احفظ معلومة عن المحل طلب المستخدم تذكّرها.',
    parameters: obj({ text: str('المعلومة') }, ['text']),
  },
  support_handoff: {
    description: 'حوّل المشكلة إلى فريق نابو بعد موافقة المستخدم.',
    parameters: obj({ summary: str('ملخص المشكلة بلا أرقام مالية') }, ['summary']),
  },

  // ------------------------------------------------ التنفيذ بتأكيد (4.5)
  prepare_oil_card: {
    description: 'افتح شاشة بطاقة غيار معبّأة. لا تحفظ: المستخدم يراجع ويضغط حفظ.',
    parameters: obj({
      plate: str('اللوحة: أرقام مع حرف، ملتصقة أو منفصلة، مثل 777ج أو 12345 ب'),
      customer: str('الزبون'),
      car: str('السيارة: الشركة والموديل مثل «كرايسلر 300» إن عُرفت من الكلام أو الصورة'),
      oil: str('الزيت كما في المخزون'),
      liters: num('اللترات'),
      odometer: int('العدّاد'),
      extras: { type: 'array', items: { type: 'string' } },
    }),
  },
  prepare_car_wash: {
    description: 'افتح شاشة غسيل معبّأة. «غسيل 777ج» = plate «777ج» بلا خدمات.',
    parameters: obj({
      plate: str('اللوحة: أرقام مع حرف، ملتصقة أو منفصلة، مثل 777ج أو 12345 ب'),
      customer: str('الزبون'),
      services: { type: 'array', items: { type: 'string' }, description: 'خدمات الغسيل إن ذكرها (داخلي، خارجي، كامل). لا تضع اللوحة ولا كلمة «غسيل» هنا' },
    }),
  },
  prepare_customer: {
    description: 'افتح شاشة زبون جديد معبّأة.',
    parameters: obj({ name: str('الاسم'), phone: str('الهاتف إن كتبه المستخدم') }, ['name']),
  },
  prepare_product: {
    description: 'افتح شاشة صنف جديد معبّأة.',
    parameters: obj({ name: str('الاسم'), kind: KIND, brand: str('الماركة'), sell_price: int('سعر البيع بالدينار كما كتبه المستخدم'), qty: num('الكمية') }, ['name', 'kind']),
  },
  prepare_direct_sale: {
    description: 'افتح شاشة البيع المباشر وسلتها معبّأة: أصناف من المخزون بكمياتها، والزبون، ونقد أو آجل. السعر سعر الصنف المسجّل ولا يتغير. «نزّل له/خصم/سوّيله بـ…» = discount على الفاتورة كلها: مبلغ بالدينار (discount_type amount) أو نسبة (percent). الشاشة تمنع البيع تحت سعر الشراء إلا بموافقة المالك، وتطلب موافقة للموظف المحدود عند الإتمام. «سوّيله المجموع بـ X» = discount هو الفرق، احسبه بـ calc بعد معرفة المجموع. البيع والطباعة بضغطة المستخدم. للبيع بلا سيارة ولا خدمة؛ إن ذُكرت لوحة أو غيار فهي prepare_oil_card. ask_product/ask_customer: اسأل أي واحد.',
    parameters: obj({
      items: {
        type: 'array',
        maxItems: 20,
        items: obj({ product: str('الصنف كما قاله'), product_id: str('المعرّف إن ظهر في المحادثة'), qty: num('العدد') }, ['qty']),
      },
      customer: str('الزبون إن ذكره'),
      payment: str('cash نقد أو credit آجل', { enum: ['cash', 'credit'] }),
      discount: num('الخصم على الفاتورة كلها: دنانير أو نسبة حسب discount_type'),
      discount_type: str('amount مبلغ بالدينار، percent نسبة مئوية', { enum: ['amount', 'percent'] }),
    }, ['items']),
  },
  prepare_expense: {
    description: 'افتح شاشة مصروف معبّأة ليراجعها المستخدم ويحفظ. املأ فقط ما قاله؛ لا تخمّن. «دفعت/صرفت» = paid، «عليّ/مستحق/يستحق يوم…» = pending.',
    parameters: obj({
      amount: int('المبلغ بالدينار كما كتبه المستخدم'),
      category: str('التصنيف كما قاله (إيجار، رواتب، كهرباء، مولدة، ماء، إنترنت، ضرائب، صيانة، نقل، ضيافة، مشتريات…)'),
      note: str('وصف قصير'),
      status: str('paid دُفع الآن، pending مستحق لم يُدفع', { enum: ['paid', 'pending'] }),
      pay_source: str('cash من الصندوق، outside من خارج المحل (جيب المالك/حساب)، supplier على حساب مورد', { enum: ['cash', 'outside', 'supplier'] }),
      supplier: str('اسم المورد إن كان على حسابه'),
      employee: str('اسم الموظف لراتب أو سلفة أو مكافأة'),
      salary_kind: str('salary راتب، advance سلفة، bonus مكافأة', { enum: ['salary', 'advance', 'bonus'] }),
      due_date: str('تاريخ الاستحقاق YYYY-MM-DD إن قال متى يستحق'),
      date: str('تاريخ الصرف YYYY-MM-DD إن ذكر يوماً غير اليوم'),
      invoice_ref: str('رقم الفاتورة أو الوصل إن ذكره'),
      repeat: str('إن قال إنه يتكرر: daily يومي، weekly أسبوعي، monthly شهري، yearly سنوي', { enum: ['daily', 'weekly', 'monthly', 'yearly'] }),
    }, ['amount']),
  },
  propose_price_change: {
    description: 'اعرض بطاقة تغيير سعر «قبل ← بعد» ليؤكدها المستخدم.',
    parameters: obj({ product_id: str('المعرّف'), new_sell_price: int('السعر الجديد بالدينار كما كتبه المستخدم') }, ['product_id', 'new_sell_price']),
  },
  propose_stock_adjust: {
    description: 'اعرض بطاقة تعديل كمية «قبل ← بعد» ليؤكدها المستخدم.',
    parameters: obj({ product_id: str('المعرّف'), delta: num('الفرق المضاف، موجب أو سالب. «أضف 100» = 100 دائماً، و«خليها 100» = 100 ناقص الكمية الحالية'), reason: str('السبب') }, ['product_id', 'delta', 'reason']),
  },
  propose_product_deactivate: {
    description: 'اعرض بطاقة إيقاف صنف (يختفي من البيع والقوائم ويبقى بسجلاته، ويُرجَع من شاشة المخزون) ليؤكدها المستخدم. هذا ليس مسحاً. اطلب product_id من stock_search أولاً.',
    parameters: obj({ product_id: str('المعرّف') }, ['product_id']),
  },
  propose_bulk_hide_products: {
    description: 'اعرض بطاقة حذف (إخفاء) منتجات كثيرة دفعة واحدة بتصفية قائمة المنتجات ليؤكدها المستخدم: «احذف كل منتجات تصنيف X»، «احذف كل اللي نفد». تحتاج تصفية واحدة على الأقل، فلا تحذف «كل المحل» من جملة غامضة. الحذف إخفاء يُسترجع من تصفية «معطّل». إن رجع matched=0 فقل ما لقيت منتجات بهذه التصفية. إن رجع all_have_stock فقل كلها فيها مخزون. قل العدد وما فيه مخزون من البطاقة، ولا تقل «حذفت» قبل أن يضغط.',
    parameters: obj({
      category: str('اسم التصنيف كما قاله'),
      brand: str('اسم الماركة كما قاله'),
      keyword: str('كلمة في اسم المنتج أو باركوده'),
      status: str('all أو out_of_stock (نفد) أو low (منخفض)'),
      keep_stocked: bool('true إن قال «اترك اللي بيه مخزون»'),
    }, []),
  },
  propose_products_export: {
    description: 'اعرض بطاقة طباعة أو تصدير قائمة المنتجات (جدول بشعار المحل: الاسم، التصنيف، الماركة، المخزن، سعر الشراء، سعر البيع، الكمية، وتحته عدد المنتجات وقيمة المخزون) ليؤكدها المستخدم: «اطبع قائمة الزيوت»، «صدّر المنتجات إكسل»، «PDF باللي نفد». بلا تصفية = كل المنتجات. الطباعة على طابعة الجهاز بمقاس ورقها، والملف يُشارك (وعلى الحاسوب يُحفظ في التنزيلات). سعر الشراء يظهر للمالك ومن يدير المنتجات فقط (buy_price_shown). matched=0: لا منتجات بهذه التصفية. لا تقل «طبعت» قبل أن يضغط.',
    parameters: obj({
      format: { type: 'string', enum: ['print', 'pdf', 'xlsx'], description: 'print طباعة، pdf ملف PDF، xlsx ملف إكسل' },
      category: str('اسم التصنيف كما قاله'),
      brand: str('اسم الماركة كما قاله'),
      keyword: str('كلمة في اسم المنتج أو باركوده'),
      status: str('all أو out_of_stock (نفد) أو low (منخفض)'),
    }, ['format']),
  },
  propose_stock_transfer: {
    description: 'اعرض بطاقة نقل كمية صنف بين مخزنين ليؤكدها المستخدم. إن رجع ask_warehouse فاسأل عن المخزن وحده (which: to إليه، from منه) والأزرار تظهر له. إن رجع single_warehouse فقل إن عنده مخزن واحد.',
    parameters: obj({
      product_id: str('المعرّف'),
      qty: num('الكمية'),
      to_warehouse: str('اسم المخزن الذي تُنقل إليه كما قاله'),
      from_warehouse: str('اسم المخزن الذي تُنقل منه، اتركه إن لم يذكره'),
    }, ['product_id', 'qty', 'to_warehouse']),
  },
  propose_purchase_cost: {
    description:
      'اعرض بطاقة إضافة تكلفة على قائمة مشتريات (نقل، عمال تحميل وتنزيل، جمرك، تخليص، أخرى) ليؤكدها المستخدم. إن رجع ask_list فاسأل «أي قائمة؟» بجملة والأزرار تظهر له، ثم أعد الاستدعاء بـ list_id من ids أو list بنص الزر. إن رجع no_list فقل ما لقيت قائمة مشتريات بهذا الاسم أو التاريخ. إن رجع ask_pay فاسأل: نقداً أم من برّا الصندوق (القائمة بلا مورّد فلا دين عليه). عند النجاح قل «جهّزت البطاقة… اضغط «أضفه»»، ولا تقل «حطيت» أو «أضفت» قبل أن يضغط. المسودة تدخل الكلفة عند «حفظ واستلام»، والمستلمة ترفع كلفة الباقي وحصة ما بيع مصروف عادي (capitalized_fils/expensed_fils). لا تخمّن المبلغ.',
    parameters: obj({
      amount: int('المبلغ بالدينار كما قاله'),
      type: str('نوع التكلفة: نقل، عمال تحميل وتنزيل، جمرك، تخليص، أخرى، أو نوع أضافه المحل'),
      list: str('القائمة: اسم المورّد، أو تاريخ yyyy-mm-dd، أو «اليوم» أو «امس». اتركه إن لم يذكرها'),
      list_id: str('معرّف القائمة إن اختارها المستخدم من الأزرار'),
      pay_mode: str('cash نقداً من الصندوق (الافتراضي)، account دين على مورّد القائمة، outside من برّا الصندوق'),
      note: str('ملاحظة إن ذكرها'),
    }, ['amount', 'type']),
  },
  campaign_status: {
    description: 'الرسائل الجماعية (عروض وتهاني لزبائن المحل بواتساب): هل متاحة للمحل، عدد الزبائن برقم واتساب، رصيد الرسائل، الرسالة الجارية وتقدمها وسبب توقفها، آخر الرسائل، والقوالب المعتمدة والتي تنتظر واتساب والجاهزة. كل زبون = رسالتين من الرصيد.',
    parameters: obj({}),
  },
  campaign_audience: {
    description: 'كم زبون يصله اختيار معيّن وكم يكلف قبل الإرسال: كل الزبائن (بلا معطيات)، أو الغائبون أكثر من absent_days يوماً، و/أو أصحاب سيارات معيّنة. list_cars=true يرجع السيارات المسجلة وعدد زبائن كل منها.',
    parameters: obj({
      absent_days: int('غائب عن المحل أكثر من هذه الأيام، إن قالها'),
      cars: { type: 'array', items: { type: 'string' }, maxItems: 10, description: 'أسماء السيارات كما قالها (كامري، النترا…)' },
      list_cars: bool('اعرض السيارات المسجلة فقط'),
    }),
  },
  propose_campaign: {
    description: 'اعرض بطاقة رسالة جماعية (عرض/تهنئة لزبائن المحل) بالقالب والعدد والكلفة والرسالة كما تصل، ليضغط صاحب المحل «أرسل». لا ترسل شيئاً بنفسك. إن رجع ask_template فاسأل «أي قالب؟» والأزرار تظهر. ask_offer: اسأل عن العرض نفسه (يظهر مكان {العرض}). no_approved_template: قل لا قالب معتمد بعد، واقترح قالباً جاهزاً من ready_templates (propose_campaign_template). campaign_running: رسالة سابقة لم تنتهِ. insufficient_balance: اذكر المطلوب والرصيد ودلّه على المحفظة. not_allowed: يحتاج رقم واتساب خاص بالمحل. no_recipients / no_car_match: قل ذلك. عند النجاح قل «جهّزت البطاقة… اضغط «أرسل»» واذكر العدد والكلفة.',
    parameters: obj({
      template: str('اسم القالب المعتمد كما قاله أو كما في الأزرار'),
      offer: str('نص العرض كما قاله (سطر واحد)'),
      absent_days: int('للغائبين أكثر من هذه الأيام فقط'),
      cars: { type: 'array', items: { type: 'string' }, maxItems: 10, description: 'لأصحاب هذه السيارات فقط' },
    }),
  },
  propose_campaign_control: {
    description: 'بطاقة لإلغاء باقي الرسالة الجماعية الجارية (cancel) أو إكمال رسالة متوقفة بعد حل سببها (resume). no_open_campaign: لا رسالة جارية.',
    parameters: obj({ action: str('cancel أو resume', { enum: ['cancel', 'resume'] }) }, ['action']),
  },
  propose_campaign_template: {
    description: 'بطاقة لرفع قالب رسالة جماعية لواتساب للموافقة: قالب جاهز باسمه (ready)، أو نص يكتبه صاحب المحل (title + body) بالمتغيرات {الاسم} {المحل} {السيارة} {العرض} فقط. لا يبدأ النص ولا ينتهي بمتغير. إن رجع problem فاقرأه له واقترح تصحيحاً. ask_ready: اسأل أي قالب جاهز والأزرار تظهر.',
    parameters: obj({
      ready: str('اسم القالب الجاهز'),
      title: str('اسم قالبه الخاص'),
      body: str('نص قالبه الخاص كما أملاه'),
    }),
  },
  whatsapp_texts_status: {
    description: 'شكل رسائل واتساب التلقائية والمحفظة: وضع بطاقة الغيار (صورة/نص)، ترتيب حقولها وأسماؤها والمخفي، طلب التقييم، نص المحل الخاص لبطاقة الغيار ولتذكير الدين وحالته عند واتساب (معتمد/بانتظار/مرفوض) وهل يُستعمل، ورصيد الرسائل وأقرب انتهاء، والاشتراك السنوي وكم شُحن والشحنة القادمة. قاعدة الباقات: أقل باقة 1000 رسالة وتزيد 50، السنوي يُشحن تلقائياً كل شهر 12 مرة، والشهري ينتهي بعد 30 يوماً.',
    parameters: obj({}),
  },
  propose_card_layout: {
    description: 'بطاقة لتغيير شكل بطاقة الغيار النصية على واتساب: order ترتيب الحقول كما قاله (يكفي ما ذكره، والباقي بعده)، hide/show إخفاء أو إظهار حقول، label_field + label اسم جديد لحقل (label فارغ = الاسم الأصلي)، rating_ask طلب التقييم، reset للترتيب والأسماء الأصلية. الحقول: السيارة، العداد، الزيت، هيدروليك القير، هيدروليك الباور، الفلاتر، المنتجات، الخدمات، الخصم، الحساب، الفني، الملاحظات. السيارة لا تُخفى. unknown_fields: اذكر الحقول المتاحة. no_change: لا تغيير. لا يحتاج موافقة واتساب.',
    parameters: obj({
      order: { type: 'array', items: { type: 'string' }, maxItems: 12, description: 'أسماء الحقول بالترتيب الذي قاله' },
      hide: { type: 'array', items: { type: 'string' }, maxItems: 12, description: 'حقول يخفيها' },
      show: { type: 'array', items: { type: 'string' }, maxItems: 12, description: 'حقول يرجعها' },
      label_field: str('الحقل الذي يغيّر اسمه'),
      label: str('الاسم الجديد كما قاله'),
      rating_ask: bool('طلب التقييم في آخر الرسالة'),
      reset: bool('رجوع للترتيب والأسماء الأصلية'),
    }),
  },
  propose_custom_text: {
    description: 'بطاقة لقالب جديد يبنيه صاحب المحل لرسالة واتساب تلقائية: kind=oil_card (بطاقة الغيار) أو debt (تذكير الدين) أو followup (تذكير موعد الغيار). body النص كاملاً كما أملاه، بالمتغيرات المتاحة فقط: للبطاقة {الاسم} {المحل} {السيارة} {اللوحة} {العداد} {الغيار_القادم} {الزيت} {الإجمالي} {المتبقي} {الفني} {التفاصيل}؛ وللدين {الاسم} {المحل} {المبلغ} {منذ}؛ وللتذكير {الاسم} {المحل} {السيارة} {آخر_قراءة} {القراءة_اللاحقة} {تاريخ_الغيار}. title اسم اختياري له. يُرفع لميتا للموافقة، ولا يتغير ما يُرسل حتى توافق ميتا ثم يختاره هو (propose_template_choice). ممنوع كلمات الترويج (خصم، عرض…). ask_body: اسأله عن النص واقترح starter. problem: اقرأه واقترح تصحيحاً. limit_reached: عنده 5 قوالب، يحذف واحداً أولاً. needs_official_whatsapp: القوالب تحتاج ربط واتساب الرسمي.',
    parameters: obj({
      kind: str('oil_card أو debt أو followup', { enum: ['oil_card', 'debt', 'followup'] }),
      body: str('نص الرسالة كاملاً'),
      title: str('اسم القالب إن ذكره'),
    }, ['kind']),
  },
  propose_template_choice: {
    description: 'بطاقة لاختيار القالب الذي تُرسل به رسالة تلقائية (أو حذف قالب): kind=oil_card أو debt أو followup. template رقم القالب أو اسمه كما في whatsapp_texts_status، أو ready للرسالة الجاهزة (لا جاهز لتذكير الغيار). delete=true يحذفه من قوالبه ومن ميتا. not_approved_yet: ميتا لم توافق بعد فلا يُختار. ask_template: اسأله أي واحد والخيارات في options. in_use_choose_other_first: يختار غيره قبل حذفه. already_in_use: هو المستعمل أصلاً.',
    parameters: obj({
      kind: str('oil_card أو debt أو followup', { enum: ['oil_card', 'debt', 'followup'] }),
      template: str('رقم القالب أو اسمه، أو ready'),
      delete: bool('true = احذف القالب'),
    }, ['kind', 'template']),
  },
  propose_debt_payment: {
    description: 'اعرض بطاقة تسديد دين زبون (استلام مبلغ منه) ليؤكدها المستخدم. إن رجع ask_amount فاسأل عن المبلغ وحده واذكر الدين. إن رجع ask_customer فاسأل «أي واحد؟» بجملة والأزرار تظهر له، ثم أعد الاستدعاء بالاسم الذي اختاره. إن رجع no_debt فقل ما عليه دين. إن رجع not_linked فقل إن دينه مسجّل بالاسم بلا بطاقة زبون، يسدّده من شاشة الديون بعد ربطه. لا تقل «جهزت البطاقة» إلا إذا رجع awaiting_confirm. لا تخمّن المبلغ.',
    parameters: obj({
      customer: str('اسم الزبون كما قاله'),
      amount: int('المبلغ المستلم بالدينار كما قاله'),
      fraction: num('جزء من الدين بدل المبلغ إذا قال «نصها» 0.5 أو «ربعه» 0.25 أو «كله» 1. لا تحسب المبلغ بنفسك'),
      customer_id: str('معرّف الزبون إن اختاره المستخدم من القائمة'),
    }, ['customer']),
  },
  propose_product_edit: {
    description: 'اعرض بطاقة تعديل صنف ليؤكدها المستخدم: الاسم، الباركود، سعر البيع، أدنى سعر، سعر الشراء، حد التنبيه. أرسل الحقول التي ذكرها فقط بالدينار. product_id من stock_search، أو product باسمه كما قاله. إن رجع ask_product فاسأل «أي واحد؟» والأزرار تظهر له. إن رجع ask_field فاسأل شنو يغيّر. barcode_taken: الباركود لصنف ثاني. min_above_sell: أدنى سعر أكبر من البيع. الكمية لا تُعدَّل هنا (propose_stock_adjust). لا خصم على صنف بعد.',
    parameters: obj({
      product_id: str('المعرّف'),
      product: str('اسم الصنف كما قاله إن لم يكن عندك المعرّف'),
      name: str('الاسم الجديد'),
      barcode: str('الباركود الجديد'),
      sell_price: int('سعر البيع الجديد بالدينار'),
      min_sell_price: int('أدنى سعر بيع بالدينار'),
      buy_price: int('سعر الشراء الجديد بالدينار'),
      low_stock: num('حد التنبيه الجديد'),
    }, []),
  },
  propose_product_reactivate: {
    description: 'اعرض بطاقة إرجاع صنف موقوف للبيع والقوائم. product باسمه كما قاله. ask_product: اسأل «أي واحد؟». none_inactive: ماكو أصناف موقوفة. not_found: ما لقيته بين الموقوفة.',
    parameters: obj({ product_id: str('المعرّف'), product: str('اسم الصنف كما قاله') }, []),
  },
  undo_last_action: {
    description: '«ارجع/تراجع عن آخر عملية»: بطاقة تأكيد تُرجع آخر عملية نفّذها المساعد في هذه الجلسة بعملية عكسية مسجّلة (لا محو). nothing_to_undo: ماكو عملية تُرجَع من المساعد؛ تسديد الدين يُلغى من شاشة الديون.',
    parameters: obj({}, []),
  },
  open_entity: {
    description: 'افتح شاشة شيء محدد: customer حساب الزبون، debt دينه وتسديداته، product تفاصيل الصنف، product_edit شاشة تعديل الصنف، oil_card آخر بطاقة غيار لسيارة، oil_card_edit تعديل بطاقة لم تُفوتر بعد، supplier حساب المورد، installment خطة تقسيط باسم الزبون، invoice_return إرجاع فاتورة (بالمعرّف فقط). id من نتيجة سابقة، أو name (اسم الزبون أو الصنف أو المورد، أو لوحة السيارة). ask_customer/ask_product/ask_supplier/ask_plan: اسأل أي واحد. not_found: ما لقيته. failed مع سبب: قل السبب كما هو. لا يغيّر شيئاً.',
    parameters: obj({
      kind: { type: 'string', enum: ['customer', 'debt', 'product', 'product_edit', 'oil_card', 'oil_card_edit', 'supplier', 'installment', 'invoice_return'], description: 'نوع الشاشة' },
      id: str('المعرّف إن ظهر في المحادثة'),
      name: str('الاسم أو اللوحة كما قالها'),
    }, ['kind']),
  },
  car_record_link: {
    description: 'رابط سجل السيارة للزبون (naboo.fun/c/…) الذي يفتحه ملصق QR على سيارته: سجل غياراته وموعد الغيار القادم. plate لوحة السيارة كما قالها. link: أعطه الرابط ليرسله للزبون بنفسه. no_sticker_yet: السجل يُنشأ أول ما يُطبع ملصقها؛ اعرض propose_car_sticker. car_not_found: لا سيارة بهذه اللوحة.',
    parameters: obj({ plate: str('لوحة السيارة') }, ['plate']),
  },
  propose_car_sticker: {
    description: 'بطاقة لطباعة ملصق QR لسيارة (سجلها للزبون) يؤكدها المستخدم: على طابعة الملصقات، أو ملف PDF للمشاركة إن لم تُربط طابعة (output). same_code_as_before: لها ملصق سابق وسيُطبع الرمز نفسه. feature_off_note: الطباعة التلقائية بعد البيع مطفأة ويمكن تشغيلها بـ propose_setting_change car_record_qr. car_not_found: لا سيارة بهذه اللوحة.',
    parameters: obj({ plate: str('لوحة السيارة') }, ['plate']),
  },
  propose_sticker_calibration: {
    description: 'ضبط اتجاه ملصق السيارة في طابعة الملصقات (ملصق يطلع بالعرض بدل الطول، مدوَّر، مقلوب، يمتد على ملصقين، مقصوص). بلا result: بطاقة لطباعة «ملصق قياس» (إطار وسهم «أعلى»)، ثم اسأل وين يشير السهم وهل الإطار كامل. مع result (كيف خرج ملصق القياس أو الملصق): ok صحيح، points_right السهم يشير لليمين، points_left لليسار، points_down مقلوب، spans يمتد على ملصقين أو منزاح للأعلى/للأسفل، cut مقصوص من الجانب؛ تظهر بطاقة «قبل ← بعد» تضبط الطابعة. manual: الضبط يدوي من شاشة الطباعة (hint). no_label_printer: لا طابعة ملصقات مربوطة.',
    parameters: obj({ result: { type: 'string', enum: ['ok', 'points_right', 'points_left', 'points_down', 'spans', 'cut'], description: 'كيف خرج الملصق، إن قاله المستخدم' } }, []),
  },
  propose_barcode_labels: {
    description: 'بطاقة لطباعة ملصقات باركود المنتجات على طابعة الملصقات، يؤكدها المستخدم. mode: missing كل المنتجات التي بلا باركود (أو برمز داخلي لم يُطبع له ملصق)، price_changed المنتجات التي تغيّر سعرها بعد آخر ملصق، product منتج واحد باسمه (product). copies عدد الملصقات لكل منتج إن قاله؛ بدونه العدد = كمية المخزون (منتج الوزن ملصق واحد). بعد الطباعة يُعطى المنتج بلا باركود رمزاً رقمياً يُقرأ بالماسح. none: لا منتجات لهذا الطلب. ask_product: اسأل أي واحد (candidates). not_found: لا منتج بهذا الاسم. no_label_printer: لا طابعة ملصقات مربوطة (hint). limited_to: كثيرة، البطاقة لأولها والباقي من الشاشة.',
    parameters: obj({
      mode: { type: 'string', enum: ['missing', 'price_changed', 'product'], description: 'أي منتجات' },
      product: str('اسم المنتج كما قاله (مع mode=product)'),
      copies: num('عدد الملصقات لكل منتج، إن قاله'),
    }, ['mode']),
  },
  propose_barcode_label_setup: {
    description: 'بطاقة «قبل ← بعد» لضبط ملصق الباركود: المقاس بالمليمتر (width_mm وheight_mm، الشائعة 50×30، 40×30، 40×25، 38×25، 40×20، 30×20، 58×40، 60×40، 30×50) وعدد الملصقات في صف اللفّة per_row (1–3) — وهذان لطابعة هذا الجهاز فقط — والتصميم style (classic كلاسيكي، priceTag السعر بارز، band شريط المحل، minimal بسيط) وما يظهر (show_logo الشعار، show_store اسم المحل، show_name اسم المنتج، show_spec اللزوجة/الحجم، show_price السعر)، وهذه للمحل كله. أرسل فقط ما طلبه. unchanged: هكذا أصلاً، ومعه المقاسات والتصاميم المتاحة.',
    parameters: obj({
      width_mm: num('عرض الملصق بالمليمتر'),
      height_mm: num('ارتفاع الملصق بالمليمتر'),
      per_row: num('ملصقات في الصف 1–3'),
      style: { type: 'string', enum: ['classic', 'priceTag', 'band', 'minimal'], description: 'التصميم' },
      show_logo: { type: 'boolean', description: 'الشعار' },
      show_store: { type: 'boolean', description: 'اسم المحل' },
      show_name: { type: 'boolean', description: 'اسم المنتج' },
      show_spec: { type: 'boolean', description: 'اللزوجة أو الحجم' },
      show_price: { type: 'boolean', description: 'السعر' },
    }, []),
  },
  settings_get: {
    description: 'إعدادات التطبيق التي تقدر تغيّرها، بقيمها الحالية: الوضع الداكن (dark_mode)، التنبيهات المختصرة (compact_snack)، الديون/البيع الآجل (debts_enabled، للمالك)، ألوان التطبيق (color_palette ومخططاتها)، سجل السيارة برمز QR (car_record_qr، للمالك) وطباعته تلقائياً في أول زيارة (car_record_auto_first، للمالك)، وحقول شاشة «إضافة منتج» (add_product_*، ظاهر أو مخفي، للمالك). استدعها قبل التغيير إن لم تعرف القيمة الحالية.',
    parameters: obj({}, []),
  },
  propose_setting_change: {
    description: 'بطاقة تغيير إعداد «قبل ← بعد» ليؤكدها المستخدم، والتراجع متاح بعدها. «خلي الوضع داكن/ليلي» = dark_mode true، و«فاتح/نهاري» = false. color_palette بقيمة اسم المخطط (كحلي ملكي، منتصف الليل، محيط، غابة، نبيذي، فحمي، أردوازي، نحاسي). unchanged: الإعداد أصلاً هكذا. ask_value: اسأل أي مخطط والأزرار تظهر. حقول «إضافة منتج» (للمالك): add_product_<الحقل> بـ true للإظهار وfalse للإخفاء: description الوصف، image الصورة، category التصنيف، brand الماركة، warehouse المخزن، extra_units وحدات البيع الإضافية، supplier معلومات المورد، barcode الباركود، advanced_pricing التسعير المتقدم، low_stock تنبيه النقص، dates_weight الوزن والتواريخ، internal_notes الملاحظات الداخلية، tags الوسوم (السمات). الاسم والسعران والكمية وتتبع المخزون أساسية لا تُخفى: قل ذلك بجملة. «أخفِ الوصف والصورة»: بطاقة لكل حقل في نفس الرد. «شغّل ملصق السيارة/سجل السيارة» = car_record_qr true، و«لا تطبعه تلقائياً، اسألني» = car_record_auto_first false. أي إعداد غير هذه: افتح شاشته بـ ui_navigate وقل إن التغيير بيده.',
    parameters: obj({
      setting: { type: 'string', enum: ['dark_mode', 'compact_snack', 'debts_enabled', 'color_palette', 'car_record_qr', 'car_record_auto_first', 'add_product_description', 'add_product_image', 'add_product_category', 'add_product_brand', 'add_product_warehouse', 'add_product_extra_units', 'add_product_supplier', 'add_product_barcode', 'add_product_advanced_pricing', 'add_product_low_stock', 'add_product_dates_weight', 'add_product_internal_notes', 'add_product_tags'], description: 'الإعداد' },
      value: str('القيمة: true أو false للمفاتيح، أو اسم المخطط للألوان'),
    }, ['setting', 'value']),
  },
  read_supplier_invoice: {
    description:
      'اقرأ صورة فاتورة المورّد المرسلة بدقة: كل سطر بالاسم الحرفي والاسم القياسي والنوع (زيت محرك، هيدروليك، فلتر هواء… أو خدمة) ' +
      'والعدد والمفرد والمجموع، مع التحقق الحسابي وتعليم كل سطر مشكوك فيه. استدعها قبل propose_supplier_intake.',
    parameters: obj({}),
  },
  propose_supplier_intake: {
    description: 'جدول مراجعة لأصناف فاتورة مورّد، من نتيجة read_supplier_invoice: البضاعة فقط بلا الخدمات.',
    parameters: obj({
      supplier: str('المورّد'),
      items: {
        type: 'array',
        maxItems: 40,
        items: obj({
          name: str('الاسم القياسي name من القراءة'),
          qty: num('العدد (stock_qty إن وُجد)'),
          unit_price: int('سعر المفرد بالدينار (stock_unit_price إن وُجد)'),
          kind: KIND,
        }, ['name', 'qty']),
      },
    }, ['items']),
  },
  propose_stock_count: {
    description: 'جدول مراجعة لجرد قاله المستخدم بصوته أو كتبه: الصنف والعدد الذي عدّه. الفرق عن المخزون يُسجَّل بعد تأكيده.',
    parameters: obj({
      items: {
        type: 'array',
        maxItems: 40,
        items: obj({ name: str('الصنف كما قاله'), qty: num('العدد الذي عدّه فعلاً') }, ['name', 'qty']),
      },
    }, ['items']),
  },
  open_print_preview: {
    description: 'افتح معاينة طباعة جاهزة. الطباعة بضغطة المستخدم.',
    parameters: obj({ kind: str('النوع', { enum: ['receipt', 'report', 'label'] }), ref: str('المرجع') }, ['kind']),
  },
  reminder_set: {
    description: 'جهّز تذكيراً على الجهاز بعد تأكيد المستخدم.',
    parameters: obj({ text: str('نص التذكير'), when: str('الموعد بصيغة ISO أو كلمة مثل tomorrow_9am') }, ['text', 'when']),
  },
};

/** أقصى عدد أدوات تُعلن في طلب واحد: حد DeepSeek 128. كان 64 فصارت آخر الأدوات
 *  (قراءة فاتورة المورد، الجرد، التذكير…) تُقطع عن المالك بصمت حين زادت على 64. */
export const MAX_TOOLS = 128;

/** يعيد تعريفات الأدوات المطلوبة المعروفة فقط، بترتيب ثابت حتى يبقى الجزء المخزَّن ثابتاً. */
export function toolDefsFor(names: unknown): unknown[] {
  const wanted = new Set(Array.isArray(names) ? names.map(String) : []);
  return Object.entries(TOOL_DEFS)
    .filter(([n]) => wanted.has(n))
    .slice(0, MAX_TOOLS)
    .map(([name, d]) => ({ type: 'function', function: { name, description: d.description, parameters: withReplaces(name, d.parameters) } }));
}

/** أدوات البطاقات تقبل «replaces_previous»: تصحيح يلغي بطاقة الأداة نفسها السابقة
 * التي لم تُؤكَّد («لا قصدي التوتال» كان يترك بطاقة الشل وزر تأكيدها حياً). */
export const isCardTool = (name: string) => name.startsWith('propose_') || name.startsWith('prepare_');

const REPLACES = bool('true فقط إذا هذا تصحيح لطلب سابق بنفس الأداة لم يُؤكَّد (لا قصدي، مو هذا، غلط): تُلغى البطاقة السابقة');

function withReplaces(name: string, p: Schema): Schema {
  if (!isCardTool(name) || p.type !== 'object') return p;
  return { ...p, properties: { ...(p.properties as Record<string, Schema>), replaces_previous: REPLACES } };
}

export function knownToolNames(names: unknown): string[] {
  return (Array.isArray(names) ? names.map(String) : []).filter((n) => n in TOOL_DEFS);
}
