/** نص الرسالة كما يراه الزبون (للسجل وصفحة «رسائل هذا القسم»). */
export function renderCampaignBody(
  arabic: string,
  values: { customer?: string; shop?: string; car?: string; offer?: string },
): string {
  const v = (x: string | undefined, fallback: string) => {
    const t = String(x ?? '').replace(/[\n\t]+/g, ' ').trim();
    return t || fallback;
  };
  return arabic
    .split('{الاسم}').join(v(values.customer, 'زبوننا العزيز'))
    .split('{المحل}').join(v(values.shop, 'المحل'))
    .split('{السيارة}').join(v(values.car, 'سيارتك'))
    .split('{العرض}').join(v(values.offer, ''))
    .trim();
}
