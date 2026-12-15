/// تحديد المنتجات في قائمة إدارة المنتجات
/// (docs/specs/products_bulk_select_study_ar.md).
///
/// «تحديد الكل» يحدد كل المطابق للتصفية، لا الظاهر فقط: يُحفظ «الكل ما عدا
/// هذه» حتى لا تُحمَّل آلاف الصفوف لمجرد عرض المربعات.
class ProductSelection {
  bool active = false;
  bool _all = false;
  final Set<int> _picked = <int>{};
  final Set<int> _excluded = <int>{};
  int? _anchor;

  bool get allMatching => _all;
  bool get isEmpty => !_all && _picked.isEmpty;

  bool isSelected(int id) =>
      _all ? !_excluded.contains(id) : _picked.contains(id);

  /// العدد المحدد من أصل [matchedTotal] منتجاً مطابقاً.
  int count(int matchedTotal) => _all
      ? (matchedTotal - _excluded.length).clamp(0, matchedTotal)
      : _picked.length;

  bool allChecked(int matchedTotal) =>
      matchedTotal > 0 && count(matchedTotal) == matchedTotal;

  void start([int? id]) {
    active = true;
    if (id != null) toggle(id);
  }

  void exit() {
    active = false;
    clear();
  }

  void clear() {
    _all = false;
    _picked.clear();
    _excluded.clear();
    _anchor = null;
  }

  void toggle(int id) {
    _anchor = id;
    if (_all) {
      if (!_excluded.remove(id)) _excluded.add(id);
    } else {
      if (!_picked.remove(id)) _picked.add(id);
    }
  }

  void selectAll() {
    _all = true;
    _picked.clear();
    _excluded.clear();
  }

  /// Shift+نقر: يحدد من آخر منتج نُقر إلى [id] ضمن الصفوف الظاهرة [order].
  void selectRange(int id, List<int> order) {
    final a = _anchor == null ? -1 : order.indexOf(_anchor!);
    final b = order.indexOf(id);
    if (a < 0 || b < 0) {
      toggle(id);
      return;
    }
    final from = a < b ? a : b;
    final to = a < b ? b : a;
    for (var i = from; i <= to; i++) {
      final x = order[i];
      if (_all) {
        _excluded.remove(x);
      } else {
        _picked.add(x);
      }
    }
    _anchor = id;
  }

  /// الأرقام الفعلية: [allMatchingIds] تُستدعى فقط مع «تحديد الكل».
  Future<List<int>> resolve(Future<List<int>> Function() allMatchingIds) async {
    if (!_all) return _picked.toList();
    final all = await allMatchingIds();
    return [
      for (final id in all)
        if (!_excluded.contains(id)) id,
    ];
  }
}
