import 'package:flutter/material.dart';

import '../../models/expense.dart';
import '../../services/database_helper.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';

/// إدارة تصنيفات المصروفات: إضافة، تسمية، نوع، إخفاء، ترتيب بالسحب.
/// التصنيف المستعمل لا يُحذف بل يُخفى فتبقى مصروفاته القديمة كما هي.
class ExpenseCategoriesScreen extends StatefulWidget {
  const ExpenseCategoriesScreen({super.key});

  @override
  State<ExpenseCategoriesScreen> createState() =>
      _ExpenseCategoriesScreenState();
}

class _ExpenseCategoriesScreenState extends State<ExpenseCategoriesScreen> {
  List<ExpenseCategory> _items = const [];
  bool _loading = true;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await DatabaseHelper().getAllExpenseCategories();
    if (!mounted) return;
    setState(() {
      _items = rows.map(ExpenseCategory.fromMap).toList();
      _loading = false;
    });
  }

  Future<void> _edit([ExpenseCategory? c]) async {
    final res = await showDialog<({String name, String kind})>(
      context: context,
      builder: (ctx) => _CategoryDialog(existing: c),
    );
    if (res == null) return;
    final db = DatabaseHelper();
    if (c == null) {
      await db.addExpenseCategory(name: res.name, kind: res.kind);
    } else {
      final ok = await db.updateExpenseCategory(
          id: c.id, name: res.name, kind: res.kind);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('يوجد تصنيف بنفس الاسم.')),
        );
      }
    }
    _changed = true;
    await _load();
  }

  Future<void> _toggle(ExpenseCategory c) async {
    if (c.isSystem && c.isActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تصنيف أساسي لا يُخفى، يمكن تغيير اسمه.')),
      );
      return;
    }
    await DatabaseHelper()
        .updateExpenseCategory(id: c.id, isActive: !c.isActive);
    _changed = true;
    await _load();
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    final active = _items.where((c) => c.isActive).toList();
    if (newIndex > oldIndex) newIndex -= 1;
    final moved = active.removeAt(oldIndex);
    active.insert(newIndex, moved);
    setState(() {
      _items = [...active, ..._items.where((c) => !c.isActive)];
    });
    await DatabaseHelper()
        .reorderExpenseCategories([for (final c in active) c.id]);
    _changed = true;
  }

  @override
  Widget build(BuildContext context) {
    final active = _items.where((c) => c.isActive).toList();
    final hidden = _items.where((c) => !c.isActive).toList();
    final sec = OilChangeFormTheme.secondaryText(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Theme(
          data: OilChangeFormTheme.wrap(context, Theme.of(context)),
          child: Scaffold(
            appBar: OilChangeFormTheme.appBar(
              context: context,
              title: 'تصنيفات المصروفات',
              actions: [
                IconButton(
                  tooltip: 'تصنيف جديد',
                  onPressed: () => _edit(),
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
            body: _loading
                ? const Center(child: CircularProgressIndicator())
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
                        children: [
                          Text(
                            'اسحب لتغيير الترتيب. الأكثر استعمالاً يظهر أولاً في نموذج المصروف.',
                            style: TextStyle(color: sec, fontSize: 12.5),
                          ),
                          const SizedBox(height: 8),
                          ReorderableListView(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            buildDefaultDragHandles: false,
                            onReorder: _reorder,
                            children: [
                              for (var i = 0; i < active.length; i++)
                                _tile(active[i], i, key: ValueKey(active[i].id)),
                            ],
                          ),
                          if (hidden.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Text('مخفية',
                                style: TextStyle(
                                    color: sec, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 6),
                            for (final c in hidden)
                              _tile(c, null, key: ValueKey(c.id)),
                          ],
                        ],
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _tile(ExpenseCategory c, int? index, {required Key key}) {
    final cs = Theme.of(context).colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    return Container(
      key: key,
      margin: const EdgeInsets.only(bottom: 8),
      decoration: OilChangeRoyalCard.decoration(cs,
          context: context,
          borderWidth: 1,
          radius: 12,
          borderAlpha: c.isActive ? 0.6 : 0.25),
      child: ListTile(
        leading: Icon(expenseCategoryIconFor(c.icon, c.name),
            color: c.isActive ? gold : sec),
        title: Text(c.name,
            style: TextStyle(
                fontWeight: FontWeight.w700,
                color: c.isActive ? null : sec)),
        subtitle: Text(
          '${ExpenseKind.label(c.kind)} • ${c.useCount} مصروف'
          '${c.isSystem ? ' • أساسي' : ''}',
          style: TextStyle(fontSize: 12, color: sec),
        ),
        onTap: () => _edit(c),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: c.isActive ? 'إخفاء' : 'إظهار',
              onPressed: () => _toggle(c),
              icon: Icon(c.isActive
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined),
            ),
            if (index != null)
              ReorderableDragStartListener(
                index: index,
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(Icons.drag_indicator_rounded),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({this.existing});

  final ExpenseCategory? existing;

  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.existing?.name ?? '');
  late String _kind = widget.existing?.kind ?? ExpenseKind.general;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final n = _name.text.trim();
    if (n.isEmpty) return;
    Navigator.pop(context, (name: n, kind: _kind));
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text(widget.existing == null ? 'تصنيف جديد' : 'تعديل التصنيف'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'الاسم'),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _kind,
                decoration: const InputDecoration(
                  labelText: 'النوع',
                  helperText: 'يحدد الحقول الإضافية (موظف، رقم فاتورة، مؤجر…)',
                ),
                items: [
                  for (final k in ExpenseKind.all)
                    DropdownMenuItem(value: k, child: Text(ExpenseKind.label(k))),
                ],
                onChanged: (v) => setState(() => _kind = v ?? _kind),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء')),
          FilledButton(onPressed: _submit, child: const Text('حفظ')),
        ],
      ),
    );
  }
}
