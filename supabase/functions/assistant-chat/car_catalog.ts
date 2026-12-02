/**
 * أرشيف سيارات العراق: كل موديل بأجياله ومحركاته وأسمائه الدارجة.
 * المصدر الوحيد لملء الدليل (seed_cars.ts) ولجدول الأسماء assistant_car_aliases.
 *
 * - names: أسماء الموديل وتهجئاته (تُعتمد فوراً).
 * - gen.names: أسماء جيل بعينه («شاص»، «سفاري») تذهب لمراجعة صاحب المشروع
 *   أولاً (status = review) لأن الخطأ فيها يعطي زيت جيل آخر.
 * المراجعة: docs/specs/car_names_review_ar.md.
 */

export type Gen = { from: number; to: number; engines: string[]; diesel?: string[]; names?: string[]; note?: string };
export type CatalogModel = { make: string; model: string; ar: string; names: string[]; gens: Gen[] };

const m = (make: string, model: string, ar: string, names: string[], gens: Gen[]): CatalogModel => ({ make, model, ar, names, gens });

export const CATALOG: CatalogModel[] = [
  // ------------------------------------------------------------ تويوتا
  m('toyota', 'corolla', 'تويوتا كورولا', ['كورولا', 'كرولا', 'كورلا'], [
    { from: 2008, to: 2013, engines: ['1.6', '1.8'] },
    { from: 2014, to: 2019, engines: ['1.6', '1.8'] },
    { from: 2020, to: 2025, engines: ['1.6', '2.0'] },
  ]),
  m('toyota', 'camry', 'تويوتا كامري', ['كامري', 'كمري', 'كامريه'], [
    { from: 2007, to: 2011, engines: ['2.4', '3.5'] },
    { from: 2012, to: 2017, engines: ['2.5', '3.5'] },
    { from: 2018, to: 2025, engines: ['2.5', '3.5'] },
  ]),
  m('toyota', 'land cruiser', 'تويوتا لاندكروزر', ['لاندكروزر', 'لاندكروز', 'لاند كروزر', 'gxr', 'vxr'], [
    { from: 2008, to: 2021, engines: ['4.0', '4.6', '5.7'], names: ['جكسارة', 'لاندكروزر 200'] },
    { from: 2022, to: 2025, engines: ['3.5'], names: ['لاندكروزر 300'] },
  ]),
  m('toyota', 'land cruiser 70', 'تويوتا لاندكروزر 70 (البيكب)', ['لاندكروزر بيكب', 'لاندكروزر 79'], [
    { from: 2007, to: 2024, engines: ['4.0'], diesel: ['4.5'], names: ['شاص', 'شاص تويوتا'] },
  ]),
  m('toyota', 'prado', 'تويوتا برادو', ['برادو', 'برادوا'], [
    { from: 2010, to: 2023, engines: ['2.7', '4.0'] },
  ]),
  m('toyota', 'hilux', 'تويوتا هايلوكس', ['هايلوكس', 'هيلوكس', 'هايلكس', 'بيكب تويوتا', 'حوض'], [
    { from: 2005, to: 2015, engines: ['2.7'], diesel: ['2.5'] },
    { from: 2016, to: 2024, engines: ['2.7'], diesel: ['2.4'] },
  ]),
  m('toyota', 'yaris', 'تويوتا يارس', ['يارس', 'يارِس', 'ياريس'], [{ from: 2014, to: 2020, engines: ['1.5'] }]),
  m('toyota', 'avalon', 'تويوتا افالون', ['افالون', 'أفالون'], [{ from: 2013, to: 2018, engines: ['3.5'] }]),
  m('toyota', 'fortuner', 'تويوتا فورتشنر', ['فورتشنر', 'فورجنر'], [{ from: 2016, to: 2024, engines: ['2.7'] }]),
  m('toyota', 'rav4', 'تويوتا راف فور', ['راف فور', 'راف4', 'رافور'], [
    { from: 2013, to: 2018, engines: ['2.5'] },
    { from: 2019, to: 2024, engines: ['2.5'] },
  ]),
  m('toyota', 'hiace', 'تويوتا هايس', ['هايس', 'هاي ايس'], [{ from: 2005, to: 2019, engines: ['2.7'], diesel: ['2.5'], names: ['كيا تويوتا'] }]),
  m('toyota', 'coaster', 'تويوتا كوستر', ['كوستر', 'كوستره'], [{ from: 2000, to: 2016, engines: [], diesel: ['4.2'] }]),
  // ------------------------------------------------------------ لكزس
  m('lexus', 'lx570', 'لكزس LX570', ['ال اكس', 'lx', 'لكزس ال اكس'], [{ from: 2008, to: 2021, engines: ['5.7'] }]),
  m('lexus', 'es350', 'لكزس ES350', ['اي اس', 'es'], [{ from: 2013, to: 2018, engines: ['3.5'] }]),
  m('lexus', 'gx460', 'لكزس GX460', ['جي اكس', 'gx'], [{ from: 2010, to: 2023, engines: ['4.6'] }]),
  // ------------------------------------------------------------ هيونداي
  m('hyundai', 'elantra', 'هيونداي النترا', ['النترا', 'ألنترا', 'النتره', 'افانتي'], [
    { from: 2011, to: 2015, engines: ['1.6', '1.8'] },
    { from: 2016, to: 2020, engines: ['1.6', '2.0'] },
    { from: 2021, to: 2025, engines: ['1.6', '2.0'] },
  ]),
  m('hyundai', 'sonata', 'هيونداي سوناتا', ['سوناتا', 'سونتا'], [
    { from: 2011, to: 2014, engines: ['2.4'], names: ['سوناتا واي اف', 'سوناتا yf'] },
    { from: 2015, to: 2019, engines: ['2.4'], names: ['سوناتا ال اف', 'سوناتا lf'] },
    { from: 2020, to: 2024, engines: ['2.5'] },
  ]),
  m('hyundai', 'accent', 'هيونداي اكسنت', ['اكسنت', 'أكسنت', 'اكسينت'], [
    { from: 2011, to: 2017, engines: ['1.4', '1.6'] },
    { from: 2018, to: 2022, engines: ['1.4', '1.6'] },
  ]),
  m('hyundai', 'tucson', 'هيونداي توسان', ['توسان', 'توكسان', 'تكسن'], [
    { from: 2016, to: 2021, engines: ['2.0'] },
    { from: 2022, to: 2025, engines: ['2.0'] },
  ]),
  m('hyundai', 'santa fe', 'هيونداي سنتافي', ['سنتافي', 'سانتافي', 'سنتا في'], [
    { from: 2013, to: 2018, engines: ['2.4'] },
    { from: 2019, to: 2023, engines: ['2.4'] },
  ]),
  m('hyundai', 'azera', 'هيونداي ازيرا', ['ازيرا', 'أزيرا', 'كرانديور'], [{ from: 2012, to: 2017, engines: ['3.0', '3.3'] }]),
  m('hyundai', 'creta', 'هيونداي كريتا', ['كريتا'], [{ from: 2016, to: 2024, engines: ['1.6'] }]),
  m('hyundai', 'h1', 'هيونداي H1', ['اتش ون', 'ستاركس', 'h1'], [{ from: 2008, to: 2021, engines: ['2.4'], diesel: ['2.5'] }]),
  m('hyundai', 'i10', 'هيونداي i10', ['اي تن', 'i10'], [{ from: 2014, to: 2019, engines: ['1.2'] }]),
  m('hyundai', 'porter', 'هيونداي بورتر', ['بورتر', 'حمل هيونداي', 'h100'], [{ from: 2005, to: 2020, engines: [], diesel: ['2.5'] }]),
  // ------------------------------------------------------------ كيا
  m('kia', 'cerato', 'كيا سيراتو', ['سيراتو', 'فورتي', 'سراتو'], [
    { from: 2014, to: 2018, engines: ['1.6', '2.0'] },
    { from: 2019, to: 2023, engines: ['1.6', '2.0'] },
  ]),
  m('kia', 'optima', 'كيا اوبتيما', ['اوبتيما', 'أوبتيما', 'اوبتما', 'كي فايف', 'k5'], [
    { from: 2011, to: 2015, engines: ['2.4'] },
    { from: 2016, to: 2020, engines: ['2.4'] },
    { from: 2021, to: 2024, engines: ['2.5'] },
  ]),
  m('kia', 'rio', 'كيا ريو', ['ريو'], [
    { from: 2012, to: 2017, engines: ['1.4', '1.6'] },
    { from: 2018, to: 2023, engines: ['1.4', '1.6'] },
  ]),
  m('kia', 'sportage', 'كيا سبورتاج', ['سبورتج', 'سبورتاج', 'سبورتيج'], [
    { from: 2011, to: 2015, engines: ['2.0', '2.4'] },
    { from: 2016, to: 2021, engines: ['2.0', '2.4'] },
    { from: 2022, to: 2025, engines: ['2.0'] },
  ]),
  m('kia', 'sorento', 'كيا سورنتو', ['سورنتو', 'سورينتو'], [{ from: 2015, to: 2020, engines: ['2.4', '3.3'] }]),
  m('kia', 'picanto', 'كيا بيكانتو', ['بيكانتو', 'بكانتو'], [
    { from: 2012, to: 2017, engines: ['1.2'] },
    { from: 2018, to: 2024, engines: ['1.2'] },
  ]),
  m('kia', 'pride', 'كيا برايد', ['برايد', 'سايبا برايد'], [{ from: 2000, to: 2014, engines: ['1.3'] }]),
  m('kia', 'carnival', 'كيا كرنفال', ['كرنفال', 'كارنفال'], [{ from: 2015, to: 2020, engines: ['3.3'] }]),
  m('kia', 'mohave', 'كيا موهافي', ['موهافي'], [{ from: 2009, to: 2020, engines: ['3.8'] }]),
  // ------------------------------------------------------------ نيسان
  m('nissan', 'sunny', 'نيسان صني', ['صني', 'سني'], [
    { from: 2012, to: 2019, engines: ['1.5'] },
    { from: 2020, to: 2024, engines: ['1.6'] },
  ]),
  m('nissan', 'altima', 'نيسان التيما', ['التيما', 'ألتيما', 'التما'], [
    { from: 2013, to: 2018, engines: ['2.5', '3.5'] },
    { from: 2019, to: 2024, engines: ['2.5'] },
  ]),
  m('nissan', 'patrol', 'نيسان باترول', ['باترول', 'بترول نيسان'], [
    { from: 1998, to: 2021, engines: ['4.8'], names: ['سفاري', 'سوبر سفاري', 'باترول سفاري'], note: 'Y61' },
    { from: 2010, to: 2024, engines: ['4.0', '5.6'], note: 'Y62' },
  ]),
  m('nissan', 'navara', 'نيسان نافارا', ['نافارا', 'بيكب نيسان'], [{ from: 2015, to: 2021, engines: ['2.5'], diesel: ['2.5'] }]),
  m('nissan', 'x-trail', 'نيسان اكس تريل', ['اكس تريل', 'اكستريل'], [{ from: 2014, to: 2021, engines: ['2.5'] }]),
  m('nissan', 'maxima', 'نيسان ماكسيما', ['ماكسيما', 'مكسيما'], [{ from: 2016, to: 2023, engines: ['3.5'] }]),
  // ------------------------------------------------------------ شيفروليه وجي ام سي
  m('chevrolet', 'cruze', 'شيفروليه كروز', ['كروز'], [{ from: 2009, to: 2016, engines: ['1.8'] }]),
  m('chevrolet', 'malibu', 'شيفروليه ماليبو', ['ماليبو'], [
    { from: 2013, to: 2015, engines: ['2.5'] },
    { from: 2016, to: 2024, engines: ['1.5', '2.5'] },
  ]),
  m('chevrolet', 'captiva', 'شيفروليه كابتيفا', ['كابتيفا', 'كابتفا'], [{ from: 2007, to: 2018, engines: ['2.4', '3.0'] }]),
  m('chevrolet', 'tahoe', 'شيفروليه تاهو', ['تاهو'], [
    { from: 2007, to: 2014, engines: ['5.3'] },
    { from: 2015, to: 2020, engines: ['5.3'] },
  ]),
  m('chevrolet', 'silverado', 'شيفروليه سلفرادو', ['سلفرادو', 'سيلفرادو'], [{ from: 2014, to: 2018, engines: ['5.3'] }]),
  m('chevrolet', 'caprice', 'شيفروليه كابرس', ['كابرس', 'كابريس'], [{ from: 2011, to: 2017, engines: ['3.6', '6.0'] }]),
  m('chevrolet', 'lumina', 'شيفروليه لومينا', ['لومينا'], [{ from: 2006, to: 2013, engines: ['3.6'] }]),
  m('chevrolet', 'impala', 'شيفروليه امبالا', ['امبالا', 'إمبالا'], [{ from: 2014, to: 2020, engines: ['2.5', '3.6'] }]),
  m('chevrolet', 'optra', 'شيفروليه اوبترا', ['اوبترا', 'أوبترا'], [{ from: 2004, to: 2013, engines: ['1.6', '1.8'] }]),
  m('chevrolet', 'aveo', 'شيفروليه افيو', ['افيو', 'أفيو'], [{ from: 2007, to: 2016, engines: ['1.4', '1.6'] }]),
  m('chevrolet', 'epica', 'شيفروليه ابيكا', ['ابيكا', 'إبيكا'], [{ from: 2007, to: 2012, engines: ['2.0', '2.5'] }]),
  m('chevrolet', 'spark', 'شيفروليه سبارك', ['سبارك'], [{ from: 2010, to: 2018, engines: ['1.2'] }]),
  m('gmc', 'yukon', 'جي ام سي يوكن', ['يوكن', 'جمس', 'جمس يوكن'], [
    { from: 2007, to: 2014, engines: ['5.3'] },
    { from: 2015, to: 2020, engines: ['5.3'] },
  ]),
  m('gmc', 'sierra', 'جي ام سي سييرا', ['سييرا', 'سيرا'], [{ from: 2014, to: 2018, engines: ['5.3'] }]),
  // ------------------------------------------------------------ فورد
  m('ford', 'taurus', 'فورد تورس', ['تورس', 'توروس'], [{ from: 2010, to: 2019, engines: ['3.5'] }]),
  m('ford', 'explorer', 'فورد اكسبلورر', ['اكسبلورر', 'اكسبلور'], [{ from: 2011, to: 2019, engines: ['3.5'] }]),
  m('ford', 'expedition', 'فورد اكسبديشن', ['اكسبدشن', 'اكسبديشن'], [{ from: 2007, to: 2014, engines: ['5.4'] }]),
  m('ford', 'f-150', 'فورد F-150', ['اف 150', 'f150'], [{ from: 2015, to: 2020, engines: ['3.5', '5.0'] }]),
  // ------------------------------------------------------------ كرايسلر ودوج وجيب
  m('chrysler', '300', 'كرايسلر 300', ['كرايسلر', 'كرايزلر', 'كرايسلر 300c', '300c'], [
    { from: 2011, to: 2023, engines: ['3.6', '5.7'], names: ['اوباما'] },
  ]),
  m('dodge', 'charger', 'دوج جارجر', ['جارجر', 'تشارجر', 'شارجر'], [{ from: 2011, to: 2023, engines: ['3.6', '5.7'] }]),
  m('ram', '1500', 'رام 1500', ['رام', 'دوج رام'], [{ from: 2013, to: 2018, engines: ['5.7'] }]),
  m('jeep', 'grand cherokee', 'جيب جراند شيروكي', ['شيروكي', 'جراند شيروكي', 'كراند شيروكي'], [{ from: 2011, to: 2021, engines: ['3.6', '5.7'] }]),
  m('jeep', 'wrangler', 'جيب رانجلر', ['رانجلر', 'رانكلر'], [{ from: 2012, to: 2018, engines: ['3.6'] }]),
  // ------------------------------------------------------------ متسوبيشي
  m('mitsubishi', 'pajero', 'متسوبيشي باجيرو', ['باجيرو', 'بجيرو', 'باجيروا'], [{ from: 2007, to: 2021, engines: ['3.5', '3.8'] }]),
  m('mitsubishi', 'lancer', 'متسوبيشي لانسر', ['لانسر', 'لانصر'], [{ from: 2008, to: 2017, engines: ['1.6', '2.0'] }]),
  m('mitsubishi', 'attrage', 'متسوبيشي اترج', ['اترج', 'أتراج', 'اتراج'], [{ from: 2014, to: 2023, engines: ['1.2'] }]),
  m('mitsubishi', 'l200', 'متسوبيشي L200', ['ال 200', 'بيكب متسوبيشي'], [{ from: 2015, to: 2023, engines: [], diesel: ['2.4'] }]),
  // ------------------------------------------------------------ هوندا
  m('honda', 'accord', 'هوندا اكورد', ['اكورد', 'أكورد'], [
    { from: 2013, to: 2017, engines: ['2.4', '3.5'] },
    { from: 2018, to: 2022, engines: ['1.5'] },
  ]),
  m('honda', 'civic', 'هوندا سيفيك', ['سيفك', 'سيفيك'], [{ from: 2016, to: 2021, engines: ['1.5', '2.0'] }]),
  m('honda', 'cr-v', 'هوندا CR-V', ['سي ار في', 'crv'], [{ from: 2017, to: 2022, engines: ['1.5', '2.4'] }]),
  m('honda', 'pilot', 'هوندا بايلوت', ['بايلوت', 'بايلت'], [{ from: 2016, to: 2022, engines: ['3.5'] }]),
  // ------------------------------------------------------------ مازدا
  m('mazda', '6', 'مازدا 6', ['مازدا 6', 'مزدا 6'], [{ from: 2014, to: 2021, engines: ['2.5'] }]),
  m('mazda', '3', 'مازدا 3', ['مازدا 3', 'مزدا 3'], [{ from: 2014, to: 2018, engines: ['1.6', '2.0'] }]),
  m('mazda', 'cx-5', 'مازدا CX-5', ['سي اكس 5', 'cx5'], [{ from: 2017, to: 2024, engines: ['2.5'] }]),
  // ------------------------------------------------------------ الإيرانية
  m('saipa', 'saba', 'سايبا صبا', ['سايبا', 'صبا', 'سايبا 131', 'سايبا 132'], [{ from: 2000, to: 2020, engines: ['1.3'] }]),
  m('saipa', 'tiba', 'سايبا تيبا', ['تيبا'], [{ from: 2009, to: 2022, engines: ['1.5'] }]),
  m('iran khodro', 'samand', 'ايران خودرو سمند', ['سمند'], [{ from: 2002, to: 2020, engines: ['1.7'] }]),
  m('peugeot', '405', 'بيجو 405', ['بيجو 405', '405'], [{ from: 1995, to: 2020, engines: ['1.8'] }]),
  m('peugeot', 'pars', 'بيجو بارس', ['بارس', 'بيجو بارس'], [{ from: 2001, to: 2020, engines: ['1.8'] }]),
  // ------------------------------------------------------------ الصينية
  m('chery', 'tiggo 7', 'شيري تيكو 7', ['تيكو 7', 'تيغو 7'], [{ from: 2019, to: 2024, engines: ['1.5'] }]),
  m('chery', 'tiggo 8', 'شيري تيكو 8', ['تيكو 8', 'تيغو 8'], [{ from: 2019, to: 2024, engines: ['1.6'] }]),
  m('chery', 'arrizo 5', 'شيري اريزو 5', ['اريزو', 'أريزو 5'], [{ from: 2016, to: 2023, engines: ['1.5'] }]),
  m('geely', 'emgrand', 'جيلي امكراند', ['امغراند', 'امكراند', 'جيلي'], [{ from: 2016, to: 2023, engines: ['1.5'] }]),
  m('geely', 'coolray', 'جيلي كولراي', ['كولراي', 'كول راي'], [{ from: 2019, to: 2024, engines: ['1.5'] }]),
  m('changan', 'cs35', 'شانجان CS35', ['cs35', 'شانجان 35', 'جانجان'], [{ from: 2018, to: 2024, engines: ['1.6'] }]),
  m('changan', 'cs75', 'شانجان CS75', ['cs75', 'شانجان 75'], [{ from: 2018, to: 2024, engines: ['1.5'] }]),
  m('changan', 'alsvin', 'شانجان السفين', ['السفين', 'ألسفين'], [{ from: 2019, to: 2024, engines: ['1.5'] }]),
  m('mg', 'zs', 'ام جي ZS', ['ام جي زد اس', 'mg zs'], [{ from: 2018, to: 2024, engines: ['1.5'] }]),
  m('mg', '5', 'ام جي 5', ['ام جي 5', 'mg5'], [{ from: 2020, to: 2024, engines: ['1.5'] }]),
  m('haval', 'h6', 'هافال H6', ['هافال', 'اج 6'], [{ from: 2017, to: 2024, engines: ['1.5', '2.0'] }]),
  // ------------------------------------------------------------ أخرى
  m('volkswagen', 'passat', 'فولكس باسات', ['باسات', 'بسات'], [{ from: 2012, to: 2019, engines: ['1.8', '2.5'] }]),
  m('isuzu', 'd-max', 'ايسوزو دي ماكس', ['دي ماكس', 'ديماكس', 'بيكب ايسوزو'], [{ from: 2012, to: 2020, engines: [], diesel: ['2.5', '3.0'] }]),
];

/** نفس تطبيع الخادم (car_spec.ts → norm). */
function normKey(s: string): string {
  return s.trim().toLowerCase()
    .replace(/[أإآ]/g, 'ا').replace(/ة/g, 'ه').replace(/ى/g, 'ي')
    .replace(/[^a-z0-9ء-ي]+/g, ' ').trim();
}

export type SeedCar = { make: string; model: string; year: number; engine: string; fuel?: string };

/** كل جيل × محرك سيارة للبحث، بسنة منتصف الجيل. */
export function seedList(): SeedCar[] {
  const out: SeedCar[] = [];
  for (const c of CATALOG) {
    for (const g of c.gens) {
      const year = Math.round((g.from + g.to) / 2);
      for (const e of g.engines) out.push({ make: c.make, model: c.model, year, engine: e });
      for (const e of g.diesel ?? []) out.push({ make: c.make, model: c.model, year, engine: e, fuel: 'diesel' });
    }
  }
  return out;
}

export type AliasRow = { alias_norm: string; make: string; model: string; year_from: number | null; year_to: number | null; status: 'approved' | 'review' };

/** صفوف جدول الأسماء. اسم الجيل يُراجع أولاً، وأسماء الموديل تُعتمد. */
export function aliasRows(): AliasRow[] {
  const rows = new Map<string, AliasRow>();
  for (const c of CATALOG) {
    const model = normKey(c.model);
    for (const n of [...c.names, c.model, c.ar]) {
      const k = normKey(n);
      // رقم وحده («300»، «6») يطابق أي كلام فيه رقم: يبقى مع اسم الشركة فقط.
      if (/^\d+$/.test(k) || k.length < 2) continue;
      if (k && !rows.has(k)) rows.set(k, { alias_norm: k, make: c.make, model, year_from: null, year_to: null, status: 'approved' });
    }
    for (const g of c.gens) {
      for (const n of g.names ?? []) {
        rows.set(normKey(n), { alias_norm: normKey(n), make: c.make, model, year_from: g.from, year_to: g.to, status: 'review' });
      }
    }
  }
  return [...rows.values()];
}
