import '../models/oil_change_oil_catalog_entry.dart';

/// يطابق اسم زيت كتبه المساعد («زيت كاسترول 0W-20 4 لتر») مع صنف من كتالوج
/// البطاقة، المقسوم إلى اسم ولزوجة. بلا مطابقة كانت قائمة «اسم الزيت» تبقى
/// فارغة رغم أن شريط المساعد يعرض الزيت.
OilChangeOilCatalogEntry? matchAssistantOil(String oil, List<OilChangeOilCatalogEntry> catalog) {
  final text = _norm(oil);
  if (text.isEmpty || catalog.isEmpty) return null;
  final byBrand = [
    for (final e in catalog)
      if (_norm(e.brandName).isNotEmpty && text.contains(_norm(e.brandName))) e,
  ];
  if (byBrand.isEmpty) return null;
  // الاسم الأطول أولاً: «موبيل 1» قبل «موبيل».
  byBrand.sort((a, b) => _norm(b.brandName).length.compareTo(_norm(a.brandName).length));
  final top = _norm(byBrand.first.brandName);
  final sameBrand = byBrand.where((e) => _norm(e.brandName) == top).toList();
  final vis = _visc(oil);
  if (vis != null) {
    for (final e in sameBrand) {
      if (_visc(e.viscosity) == vis) return e;
    }
  }
  return sameBrand.length == 1 ? sameBrand.first : null;
}

String _norm(String s) => s
    .toLowerCase()
    .replaceAll(RegExp('[أإآ]'), 'ا')
    .replaceAll('ة', 'ه')
    .replaceAll('ى', 'ي')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// «0W-20» و«0w20» و«0W 20» كلها 0w20.
String? _visc(String s) {
  final m = RegExp(r'(\d{1,2})\s*w\s*-?\s*(\d{1,2})', caseSensitive: false).firstMatch(s);
  return m == null ? null : '${m.group(1)}w${m.group(2)}';
}
