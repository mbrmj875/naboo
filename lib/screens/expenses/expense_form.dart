import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../assistant/exec/assistant_name_match.dart';
import '../../assistant/exec/assistant_prefill.dart';
import '../../assistant/ui/assistant_return_chip.dart';
import '../../models/expense.dart';
import '../../services/database_helper.dart';
import '../../services/expense_attachment_store.dart';
import '../../theme/app_corner_style.dart';
import '../../utils/iraqi_currency_format.dart';
import '../../utils/numeric_format.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../widgets/product_media_image.dart';
import 'expense_receipt_printer.dart';
import 'widgets/expense_select_box.dart';

final _dayFmt = DateFormat('dd/MM/yyyy', 'en');

/// مصادر الدفع مع تلميح كل منها، لصندوق «من أين دُفع؟».
const _paySources = [
  (
    v: ExpensePaySource.cash,
    label: 'الصندوق',
    hint: 'يُخصم من صندوق اليوم',
    icon: Icons.point_of_sale_rounded,
  ),
  (
    v: ExpensePaySource.outside,
    label: 'من الخارج',
    hint: 'من جيبك أو البنك، لا يمس الصندوق',
    icon: Icons.account_balance_wallet_outlined,
  ),
  (
    v: ExpensePaySource.supplier,
    label: 'على مورد',
    hint: 'يُسجَّل ديناً على حساب المورد',
    icon: Icons.local_shipping_outlined,
  ),
];

/// نتيجة النموذج: حُفظ؟ ورقم المصروف، أو طُلب الحذف.
typedef ExpenseFormResult = ({
  bool ok,
  int? id,
  bool deleteRequested,
  bool printed,
});

/// يفتح نموذج المصروف: ورقة على الهاتف، نافذة جانبية على الحاسوب.
Future<ExpenseFormResult?> showExpenseForm(
  BuildContext context, {
  required List<ExpenseCategory> categories,
  ExpenseEntry? existing,
  AssistantPrefill? assistant,
  String? actorName,
  bool canDelete = false,
  bool asDialog = false,
}) {
  Widget body(BuildContext ctx) => Theme(
    data: OilChangeFormTheme.wrap(ctx, Theme.of(ctx)),
    child: ExpenseForm(
      categories: categories,
      existing: existing,
      assistant: assistant,
      actorName: actorName,
      canDelete: canDelete,
    ),
  );
  if (asDialog) {
    return showDialog<ExpenseFormResult>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Material(
            color: Theme.of(ctx).scaffoldBackgroundColor,
            child: SizedBox(
              width: 460,
              height: MediaQuery.sizeOf(ctx).height,
              child: body(ctx),
            ),
          ),
        ),
      ),
    );
  }
  final q = MediaQuery.of(context);
  return showModalBottomSheet<ExpenseFormResult>(
    context: context,
    // فوق شريط التنقل السفلي للتطبيق لا تحته.
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    barrierColor: Colors.black54,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: q.size.height * 0.92),
        child: body(ctx),
      ),
    ),
  );
}

class ExpenseForm extends StatefulWidget {
  const ExpenseForm({
    super.key,
    required this.categories,
    this.existing,
    this.assistant,
    this.actorName,
    this.canDelete = false,
  });

  final List<ExpenseCategory> categories;
  final ExpenseEntry? existing;
  final AssistantPrefill? assistant;
  final String? actorName;
  final bool canDelete;

  @override
  State<ExpenseForm> createState() => _ExpenseFormState();
}

class _ExpenseFormState extends State<ExpenseForm> {
  final _amountCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _invoiceRefCtrl = TextEditingController();
  final _landlordCtrl = TextEditingController();
  final _taxKindCtrl = TextEditingController();
  final _everyCtrl = TextEditingController(text: '10');
  final _amountFocus = FocusNode();

  int _amount = 0;
  int _categoryId = 0;
  bool _paid = true;
  DateTime _date = DateTime.now();
  String _paySource = ExpensePaySource.cash;
  int? _supplierId;
  String _supplierName = '';
  int? _employeeId;
  String _employeeName = '';
  String _salaryKind = 'salary';
  bool _recurring = false;
  String _period = ExpensePeriod.monthly;
  String? _attachmentPath;
  bool _moreOpen = false;
  bool _saving = false;
  List<int> _mostUsed = const [];

  ExpenseEntry? get _e => widget.existing;
  bool get _hasSchedule => _e?.fromSchedule ?? false;

  ExpenseCategory? get _category {
    for (final c in widget.categories) {
      if (c.id == _categoryId) return c;
    }
    return null;
  }

  String get _kind => _category?.kind ?? ExpenseKind.general;

  @override
  void initState() {
    super.initState();
    final e = _e;
    if (e != null) {
      _amount = e.amount.round();
      _amountCtrl.text = NumericFormat.formatNumber(_amount);
      _categoryId = e.categoryId;
      _paid = !e.isPending;
      _date = e.isPending ? (e.dueDate ?? e.occurredAt) : e.occurredAt;
      _paySource = e.paymentSource;
      _supplierId = e.supplierId;
      _supplierName = e.supplierName;
      _employeeId = e.employeeUserId;
      _employeeName = e.employeeName;
      _salaryKind = e.salaryKind ?? 'salary';
      _descCtrl.text = e.description;
      _invoiceRefCtrl.text = e.invoiceRef ?? '';
      _landlordCtrl.text = e.landlordOrProperty ?? '';
      _taxKindCtrl.text = e.taxKind ?? '';
      _attachmentPath = e.attachmentPath;
      _moreOpen =
          _employeeId != null ||
          (e.invoiceRef ?? '').isNotEmpty ||
          (e.landlordOrProperty ?? '').isNotEmpty ||
          (e.taxKind ?? '').isNotEmpty ||
          (e.attachmentPath ?? '').isNotEmpty;
    } else {
      final ap = widget.assistant;
      if (ap != null) {
        final a = ap.number('amount')?.round() ?? 0;
        if (a > 0) {
          _amount = a;
          _amountCtrl.text = NumericFormat.formatNumber(a);
        }
        _descCtrl.text = ap.str('note') ?? '';
        final said = ap.str('category');
        if (said != null) {
          final m = AssistantNameMatch.match(said, [
            for (final c in widget.categories) {'id': c.id, 'name': c.name},
          ]);
          if (m.grade == AssistantMatchGrade.matched) {
            _categoryId = m.productId ?? 0;
          }
        }
        // ما قاله المستخدم عن الدفع والاستحقاق والتكرار.
        if (ap.str('status') == 'pending') _paid = false;
        final due = DateTime.tryParse(ap.str('due_date') ?? '');
        if (due != null) {
          _paid = false;
          _date = due;
        } else {
          final d = DateTime.tryParse(ap.str('date') ?? '');
          if (d != null) _date = d;
        }
        final src = ap.str('pay_source');
        if (src == ExpensePaySource.cash ||
            src == ExpensePaySource.outside ||
            src == ExpensePaySource.supplier) {
          _paySource = src!;
        }
        final inv = ap.str('invoice_ref');
        if (inv != null) {
          _invoiceRefCtrl.text = inv;
          _moreOpen = true;
        }
        final sk = ap.str('salary_kind');
        if (sk == 'salary' || sk == 'advance' || sk == 'bonus')
          _salaryKind = sk!;
        final rp = ap.str('repeat');
        if (rp != null && ExpensePeriod.all.contains(rp)) {
          _recurring = true;
          _period = rp;
        }
        unawaited(_matchAssistantPeople(ap));
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _amount == 0) _amountFocus.requestFocus();
      });
    }
    unawaited(_loadMostUsed());
  }

  /// يطابق اسم المورد والموظف كما قالهما المستخدم مع القوائم المحلية.
  /// لا يختار إلا تطابقاً واضحاً؛ غير ذلك يبقى للمستخدم.
  Future<void> _matchAssistantPeople(AssistantPrefill ap) async {
    try {
      final sup = ap.str('supplier');
      if (sup != null) {
        final list = await DatabaseHelper().listActiveSuppliersForPicker();
        final m = AssistantNameMatch.match(sup, [
          for (final s in list) {'id': s.id, 'name': s.name},
        ]);
        if (m.grade == AssistantMatchGrade.matched && mounted) {
          final id = m.productId;
          setState(() {
            _paySource = ExpensePaySource.supplier;
            _supplierId = id;
            _supplierName =
                list.where((s) => s.id == id).map((s) => s.name).firstOrNull ??
                sup;
          });
        }
      }
      final emp = ap.str('employee');
      if (emp != null) {
        final rows = await DatabaseHelper().searchEmployeesForExpense(
          limit: 200,
        );
        final opts = rows.map(ExpenseEmployeeOption.fromMap).toList();
        final m = AssistantNameMatch.match(emp, [
          for (final o in opts) {'id': o.id, 'name': o.name},
        ]);
        if (m.grade == AssistantMatchGrade.matched && mounted) {
          final id = m.productId;
          setState(() {
            _employeeId = id;
            _employeeName =
                opts.where((o) => o.id == id).map((o) => o.name).firstOrNull ??
                emp;
            _moreOpen = true;
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _loadMostUsed() async {
    try {
      final ids = await DatabaseHelper().mostUsedExpenseCategoryIds(limit: 6);
      if (mounted) setState(() => _mostUsed = ids);
    } catch (_) {}
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _descCtrl.dispose();
    _invoiceRefCtrl.dispose();
    _landlordCtrl.dispose();
    _taxKindCtrl.dispose();
    _everyCtrl.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  /// شريط التصنيفات: الأكثر استعمالاً أولاً، ثم البقية بالترتيب.
  List<ExpenseCategory> get _chipOrder {
    final byId = {for (final c in widget.categories) c.id: c};
    final out = <ExpenseCategory>[
      for (final id in _mostUsed)
        if (byId[id] != null) byId[id]!,
    ];
    for (final c in widget.categories) {
      if (!out.contains(c)) out.add(c);
    }
    return out;
  }

  void _selectCategory(ExpenseCategory c) {
    setState(() {
      _categoryId = c.id;
      if (c.kind == ExpenseKind.salary || c.kind == ExpenseKind.rent) {
        _moreOpen = true;
        if (_e == null && !_hasSchedule) _recurring = true;
      }
    });
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2018),
      // المستحق يقبل موعداً قادماً؛ المدفوع لا يتجاوز اليوم.
      lastDate: _paid
          ? DateTime(today.year, today.month, today.day)
          : DateTime(today.year + 2, 12, 31),
      initialDate: _date.isAfter(today) && _paid ? today : _date,
      builder: (ctx, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _pickSupplier() async {
    final list = await DatabaseHelper().listActiveSuppliersForPicker();
    if (!mounted) return;
    final picked = await showDialog<({int id, String name})>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SimpleDialog(
          title: const Text('اختر المورد'),
          children: [
            if (list.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('لا يوجد موردون. أضف مورداً من شاشة الموردين.'),
              ),
            for (final s in list)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, s),
                child: Text(s.name),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      setState(() {
        _supplierId = picked.id;
        _supplierName = picked.name;
      });
    }
  }

  Future<void> _pickEmployee() async {
    final picked = await showDialog<ExpenseEmployeeOption>(
      context: context,
      builder: (_) => const ExpenseEmployeePickerDialog(),
    );
    if (picked != null) {
      setState(() {
        _employeeId = picked.id;
        _employeeName = picked.name.isNotEmpty
            ? picked.name
            : 'موظف #${picked.id}';
      });
    }
  }

  Future<void> _pickAttachment(ImageSource source) async {
    try {
      final x = await ImagePicker().pickImage(
        source: source,
        imageQuality: 70,
        maxWidth: 1400,
      );
      if (x == null) return;
      final saved = await ExpenseAttachmentStore.instance.saveBytes(
        await x.readAsBytes(),
      );
      if (mounted) setState(() => _attachmentPath = saved);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تعذر أخذ الصورة.')));
    }
  }

  String? _t(TextEditingController c) {
    final s = c.text.trim();
    return s.isEmpty ? null : s;
  }

  String? get _validation {
    if (_amount <= 0) return 'اكتب المبلغ.';
    if (_categoryId <= 0) return 'اختر التصنيف.';
    if (_paid &&
        _paySource == ExpensePaySource.supplier &&
        _supplierId == null) {
      return 'اختر المورد.';
    }
    if (_recurring && _period == ExpensePeriod.everyDays) {
      final n = int.tryParse(_everyCtrl.text.trim()) ?? 0;
      if (n < 1) return 'اكتب عدد الأيام للتكرار.';
    }
    return null;
  }

  Future<void> _save({bool print = false}) async {
    final err = _validation;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final db = DatabaseHelper();
    var desc = _descCtrl.text.trim();
    if (desc.length > 200) desc = desc.substring(0, 200);
    final source = _paid
        ? _paySource
        : (_e?.paymentSource ?? ExpensePaySource.cash);
    final status = _paid ? 'paid' : 'pending';
    final kind = _kind;
    try {
      String? scheduleGid = _e?.scheduleGlobalId;
      if (_recurring && !_hasSchedule) {
        scheduleGid = await db.saveExpenseSchedule(
          categoryId: _categoryId,
          amount: _amount.toDouble(),
          description: desc.isEmpty ? null : desc,
          period: _period,
          everyDays: _period == ExpensePeriod.everyDays
              ? int.tryParse(_everyCtrl.text.trim())
              : null,
          startDate: _date,
          lastDueDate: _date,
          paymentSource: source,
          supplierId: source == ExpensePaySource.supplier ? _supplierId : null,
          employeeUserId: kind == ExpenseKind.salary ? _employeeId : null,
          salaryKind: kind == ExpenseKind.salary ? _salaryKind : null,
          invoiceRef: kind == ExpenseKind.utility ? _t(_invoiceRefCtrl) : null,
          landlordOrProperty: kind == ExpenseKind.rent
              ? _t(_landlordCtrl)
              : null,
        );
      }
      final extra = <String, Object?>{
        'paymentSource': source,
        'supplierId': source == ExpensePaySource.supplier ? _supplierId : null,
        'salaryKind': kind == ExpenseKind.salary ? _salaryKind : null,
        'schedule_global_id': scheduleGid,
        if (!_paid) 'dueDate': _dayKeyUi(_date),
        if (_paid) 'paidAt': _date.toIso8601String(),
      };
      final common = (
        categoryId: _categoryId,
        amount: _amount.toDouble(),
        occurredAt: _date,
        status: status,
        description: desc.isEmpty ? null : desc,
        employeeUserId: kind == ExpenseKind.salary ? _employeeId : null,
        attachmentPath: _attachmentPath,
        affectsCash: ExpensePaySource.affectsCash(source),
        invoiceRef: kind == ExpenseKind.utility ? _t(_invoiceRefCtrl) : null,
        landlordOrProperty: kind == ExpenseKind.rent ? _t(_landlordCtrl) : null,
        taxKind: kind == ExpenseKind.tax ? _t(_taxKindCtrl) : null,
      );
      late int id;
      final e = _e;
      if (e == null) {
        id = await db.insertExpense(
          categoryId: common.categoryId,
          amount: common.amount,
          occurredAt: common.occurredAt,
          status: common.status,
          description: common.description,
          employeeUserId: common.employeeUserId,
          attachmentPath: common.attachmentPath,
          affectsCash: common.affectsCash,
          invoiceRef: common.invoiceRef,
          landlordOrProperty: common.landlordOrProperty,
          taxKind: common.taxKind,
          actorName: widget.actorName,
          extra: extra,
        );
      } else {
        id = e.id;
        await db.updateExpense(
          id: e.id,
          categoryId: common.categoryId,
          amount: common.amount,
          occurredAt: common.occurredAt,
          status: common.status,
          description: common.description,
          employeeUserId: common.employeeUserId,
          isRecurring: false,
          recurringDay: null,
          attachmentPath: common.attachmentPath,
          affectsCash: common.affectsCash,
          invoiceRef: common.invoiceRef,
          landlordOrProperty: common.landlordOrProperty,
          taxKind: common.taxKind,
          actorName: widget.actorName,
          extra: extra,
        );
      }
      if (print && mounted) {
        final row = await db.getExpenseJoinedById(id);
        if (row != null && mounted) {
          await ExpenseReceiptPrinter.show(
            ExpenseEntry.fromJoinedRow(row),
            context: context,
          );
        }
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(e == null ? 'تم تسجيل المصروف' : 'تم تحديث المصروف'),
        ),
      );
      nav.pop((ok: true, id: id, deleteRequested: false, printed: print));
    } catch (err) {
      messenger.showSnackBar(SnackBar(content: Text('تعذر الحفظ: $err')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final gold = OilChangeFormTheme.goldOf(context);
    final title = _e == null ? 'مصروف جديد' : 'تعديل مصروف';
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        color: theme.scaffoldBackgroundColor,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 8, 4),
              child: Row(
                children: [
                  Icon(Icons.receipt_long_rounded, color: gold),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: OilChangeFormTheme.emphasisText(context),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: gold.withValues(alpha: 0.35)),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                children: [
                  _amountField(context),
                  const SizedBox(height: 14),
                  _categoryBox(context),
                  const SizedBox(height: 14),
                  _textField(
                    context,
                    label: 'الوصف',
                    hint: 'مثال: غداء العمال',
                    controller: _descCtrl,
                  ),
                  const SizedBox(height: 14),
                  _statusBox(context),
                  const SizedBox(height: 14),
                  _dateField(context),
                  if (_paid) ...[
                    const SizedBox(height: 14),
                    _paySourceBox(context),
                    if (_paySource == ExpensePaySource.supplier) ...[
                      const SizedBox(height: 14),
                      _pickerField(
                        context,
                        label: 'المورد',
                        value: _supplierName,
                        empty: 'اختر المورد',
                        icon: Icons.local_shipping_outlined,
                        onTap: _pickSupplier,
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  _moreToggle(context),
                  if (_moreOpen) ..._moreFields(context),
                ],
              ),
            ),
            _actions(context, cs),
          ],
        ),
      ),
    );
  }

  /// المبلغ كبيراً في أول النموذج، بنفس إطار الصناديق تحته.
  Widget _amountField(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return TextField(
      controller: _amountCtrl,
      focusNode: _amountFocus,
      keyboardType: TextInputType.number,
      inputFormatters: [IraqiCurrencyFormat.moneyInputFormatter()],
      style: TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        color: OilChangeFormTheme.emphasisText(context),
      ),
      decoration:
          OilChangeFormTheme.field(
            context: context,
            labelText: 'المبلغ *',
            hintText: '0',
            prefixIcon: Icon(Icons.payments_outlined, color: gold),
            suffixIcon: Padding(
              padding: const EdgeInsetsDirectional.only(end: 14),
              child: Text(
                'د.ع',
                style: TextStyle(color: gold, fontWeight: FontWeight.w800),
              ),
            ),
          ).copyWith(
            suffixIconConstraints: const BoxConstraints(
              minWidth: 0,
              minHeight: 0,
            ),
          ),
      onChanged: (t) => setState(() => _amount = NumericFormat.parseNumber(t)),
    );
  }

  Widget _textField(
    BuildContext context, {
    required String label,
    required String hint,
    required TextEditingController controller,
  }) {
    return TextField(
      controller: controller,
      decoration: OilChangeFormTheme.field(
        context: context,
        labelText: '$label (اختياري)',
        hintText: hint,
      ),
    );
  }

  Widget _categoryBox(BuildContext context) {
    final c = _category;
    return ExpenseSelectBox(
      label: 'التصنيف',
      icon: c == null
          ? Icons.category_outlined
          : expenseCategoryIconFor(c.icon, c.name),
      value: c?.name ?? 'اختر التصنيف',
      muted: c == null,
      options: [
        for (final x in _chipOrder)
          ExpenseSelectOption(
            label: x.name,
            icon: expenseCategoryIconFor(x.icon, x.name),
            selected: x.id == _categoryId,
            onTap: () => _selectCategory(x),
          ),
      ],
    );
  }

  Widget _statusBox(BuildContext context) {
    void set(bool paid) => setState(() {
      _paid = paid;
      final today = DateTime.now();
      if (_paid && _date.isAfter(today)) _date = today;
    });
    return ExpenseSelectBox(
      label: 'الحالة',
      icon: _paid ? Icons.check_circle_outline_rounded : Icons.schedule_rounded,
      value: _paid ? 'مدفوع' : 'مستحق (لم يُدفع)',
      options: [
        ExpenseSelectOption(
          label: 'مدفوع',
          subtitle: 'دُفع المبلغ فعلاً',
          icon: Icons.check_circle_outline_rounded,
          selected: _paid,
          onTap: () => set(true),
        ),
        ExpenseSelectOption(
          label: 'مستحق (لم يُدفع)',
          subtitle: 'يظهر في المستحقات حتى تضغط «دُفع»',
          icon: Icons.schedule_rounded,
          selected: !_paid,
          onTap: () => set(false),
        ),
      ],
    );
  }

  Widget _dateField(BuildContext context) {
    return _pickerField(
      context,
      label: _paid ? 'تاريخ الدفع' : 'موعد الاستحقاق',
      value: _dayFmt.format(_date),
      empty: '',
      icon: Icons.event_rounded,
      onTap: _pickDate,
    );
  }

  Widget _pickerField(
    BuildContext context, {
    required String label,
    required String value,
    required String empty,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return ExpenseFieldBox(
      label: label,
      icon: icon,
      value: value.isEmpty ? empty : value,
      muted: value.isEmpty,
      trailing: Icons.chevron_left_rounded,
      onTap: () {
        FocusScope.of(context).unfocus();
        onTap();
      },
    );
  }

  Widget _paySourceBox(BuildContext context) {
    final cur = _paySources.firstWhere(
      (p) => p.v == _paySource,
      orElse: () => _paySources.first,
    );
    return ExpenseSelectBox(
      label: 'من أين دُفع؟',
      icon: cur.icon,
      value: cur.label,
      helper: cur.hint,
      options: [
        for (final p in _paySources)
          ExpenseSelectOption(
            label: p.label,
            subtitle: p.hint,
            icon: p.icon,
            selected: p.v == _paySource,
            onTap: () => setState(() => _paySource = p.v),
          ),
      ],
    );
  }

  Widget _moreToggle(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return TextButton.icon(
      onPressed: () => setState(() => _moreOpen = !_moreOpen),
      icon: Icon(
        _moreOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded,
        color: gold,
      ),
      label: Text(
        _moreOpen
            ? 'إخفاء التفاصيل'
            : 'تفاصيل أكثر (فاتورة، موظف، تكرار، صورة)',
        style: TextStyle(color: gold, fontWeight: FontWeight.w700),
      ),
    );
  }

  List<Widget> _moreFields(BuildContext context) {
    final kind = _kind;
    return [
      if (kind == ExpenseKind.salary) ...[
        const SizedBox(height: 6),
        _pickerField(
          context,
          label: 'الموظف',
          value: _employeeName,
          empty: 'اختر الموظف',
          icon: Icons.badge_outlined,
          onTap: _pickEmployee,
        ),
        const SizedBox(height: 8),
        _salaryKindBox(context),
      ],
      if (kind == ExpenseKind.utility) ...[
        const SizedBox(height: 6),
        _textField(
          context,
          label: 'رقم الفاتورة',
          hint: 'رقم فاتورة الخدمة',
          controller: _invoiceRefCtrl,
        ),
      ],
      if (kind == ExpenseKind.rent) ...[
        const SizedBox(height: 6),
        _textField(
          context,
          label: 'العقار أو المالك',
          hint: 'اسم المالك أو العقار',
          controller: _landlordCtrl,
        ),
      ],
      if (kind == ExpenseKind.tax) ...[
        const SizedBox(height: 6),
        _textField(
          context,
          label: 'نوع الضريبة أو الرسم',
          hint: 'مثال: رسوم البلدية',
          controller: _taxKindCtrl,
        ),
      ],
      const SizedBox(height: 12),
      _recurringBox(context),
      const SizedBox(height: 12),
      _attachmentBox(context),
    ];
  }

  Widget _salaryKindBox(BuildContext context) {
    const kinds = [
      (v: 'salary', label: 'راتب', icon: Icons.payments_outlined),
      (v: 'advance', label: 'سلفة', icon: Icons.request_quote_outlined),
      (v: 'bonus', label: 'مكافأة', icon: Icons.card_giftcard_outlined),
    ];
    final cur = kinds.firstWhere(
      (k) => k.v == _salaryKind,
      orElse: () => kinds.first,
    );
    return ExpenseSelectBox(
      label: 'نوع الدفعة',
      icon: cur.icon,
      value: cur.label,
      options: [
        for (final k in kinds)
          ExpenseSelectOption(
            label: k.label,
            icon: k.icon,
            selected: k.v == _salaryKind,
            onTap: () => setState(() => _salaryKind = k.v),
          ),
      ],
    );
  }

  static String _periodLabel(String p) =>
      p == ExpensePeriod.everyDays ? 'كل عدد أيام' : ExpensePeriod.label(p);

  Widget _recurringBox(BuildContext context) {
    if (_hasSchedule) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: OilChangeFormTheme.fieldContainerDecoration(context),
        child: const Row(
          children: [
            Icon(Icons.repeat_rounded),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'هذا المصروف من متكرر. غيّر المبلغ أو الدورة من «المتكررات».',
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'يتكرر',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: const Text(
              'يظهر مستحقاً في موعده، ولا يُخصم حتى تضغط «دُفع».',
            ),
            value: _recurring,
            onChanged: (v) => setState(() => _recurring = v),
          ),
          if (_recurring)
            Row(
              children: [
                Expanded(
                  child: ExpenseSelectBox(
                    label: 'الدورة',
                    icon: Icons.event_repeat_rounded,
                    value: _periodLabel(_period),
                    options: [
                      for (final p in ExpensePeriod.all)
                        ExpenseSelectOption(
                          label: _periodLabel(p),
                          icon: Icons.event_repeat_rounded,
                          selected: p == _period,
                          onTap: () => setState(() => _period = p),
                        ),
                    ],
                  ),
                ),
                if (_period == ExpensePeriod.everyDays) ...[
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 110,
                    child: TextField(
                      controller: _everyCtrl,
                      keyboardType: TextInputType.number,
                      decoration: OilChangeFormTheme.field(
                        context: context,
                        labelText: 'كل (يوم)',
                      ),
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _attachmentBox(BuildContext context) {
    final has = (_attachmentPath ?? '').isNotEmpty;
    final gold = OilChangeFormTheme.goldOf(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              borderRadius: context.appCorners.sm,
              border: Border.all(color: gold.withValues(alpha: 0.4)),
            ),
            clipBehavior: Clip.antiAlias,
            child: has
                ? ProductMediaImage(
                    pathOrUrl: _attachmentPath,
                    fit: BoxFit.cover,
                  )
                : Icon(Icons.receipt_long_outlined, color: gold),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              has ? 'صورة الفاتورة مرفقة' : 'صورة الفاتورة (اختياري)',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            tooltip: 'الكاميرا',
            onPressed: () => _pickAttachment(ImageSource.camera),
            icon: Icon(Icons.photo_camera_outlined, color: gold),
          ),
          IconButton(
            tooltip: 'المعرض',
            onPressed: () => _pickAttachment(ImageSource.gallery),
            icon: Icon(Icons.photo_library_outlined, color: gold),
          ),
          if (has)
            IconButton(
              tooltip: 'إزالة',
              onPressed: () => setState(() => _attachmentPath = null),
              icon: Icon(
                Icons.close_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context, ColorScheme cs) {
    // زر «رجوع للمحادثة» يطفو أسفل الشاشة حين يفتح المساعد النموذج،
    // فترتفع الأزرار فوقه كي لا يغطي «حفظ وسند».
    final chip = AssistantReturnChip.isShowing ? 64.0 : 0.0;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 12 + chip),
        child: Row(
          children: [
            if (_e != null && widget.canDelete) ...[
              OutlinedButton.icon(
                onPressed: _saving
                    ? null
                    : () => Navigator.of(context).pop((
                        ok: false,
                        id: _e!.id,
                        deleteRequested: true,
                        printed: false,
                      )),
                style: OutlinedButton.styleFrom(
                  foregroundColor: cs.error,
                  side: BorderSide(color: cs.error),
                  minimumSize: const Size(0, 48),
                ),
                icon: const Icon(Icons.delete_outline_rounded),
                label: const Text('حذف'),
              ),
              const SizedBox(width: 8),
            ],
            OutlinedButton.icon(
              onPressed: _saving ? null : () => _save(print: true),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              icon: const Icon(Icons.print_outlined),
              label: const Text('حفظ وسند'),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: _saving ? null : () => _save(),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
                  backgroundColor: OilChangeFormTheme.goldOf(context),
                  foregroundColor: Colors.black,
                ),
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_rounded),
                label: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _dayKeyUi(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// نافذة الدفع لمستحق: من أين دُفع (والمورد إن لزم) وتاريخ الدفع.
Future<({String source, int? supplierId, DateTime paidAt})?>
showPayExpenseDialog(BuildContext context, ExpenseEntry e) {
  return showDialog<({String source, int? supplierId, DateTime paidAt})>(
    context: context,
    builder: (ctx) => _PayDialog(entry: e),
  );
}

class _PayDialog extends StatefulWidget {
  const _PayDialog({required this.entry});
  final ExpenseEntry entry;

  @override
  State<_PayDialog> createState() => _PayDialogState();
}

class _PayDialogState extends State<_PayDialog> {
  late String _source = widget.entry.paymentSource;
  int? _supplierId;
  String _supplierName = '';
  DateTime _date = DateTime.now();

  @override
  void initState() {
    super.initState();
    _supplierId = widget.entry.supplierId;
    _supplierName = widget.entry.supplierName;
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final amount = NumericFormat.formatNumber(e.amount.round());
    final note = switch (_source) {
      ExpensePaySource.cash => 'سيُخصم $amount د.ع من الصندوق.',
      ExpensePaySource.supplier =>
        'يُضاف $amount د.ع على حساب المورد ولا يمس الصندوق.',
      _ => 'دُفع من خارج المحل، فلا يمس الصندوق.',
    };
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تسجيل الدفع'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${e.categoryName}${e.description.isEmpty ? '' : ' — ${e.description}'}: $amount د.ع',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              ExpenseSelectBox(
                label: 'من أين دُفع؟',
                icon: _paySources
                    .firstWhere(
                      (p) => p.v == _source,
                      orElse: () => _paySources.first,
                    )
                    .icon,
                value: _paySources
                    .firstWhere(
                      (p) => p.v == _source,
                      orElse: () => _paySources.first,
                    )
                    .label,
                options: [
                  for (final p in _paySources)
                    ExpenseSelectOption(
                      label: p.label,
                      subtitle: p.hint,
                      icon: p.icon,
                      selected: p.v == _source,
                      onTap: () => setState(() => _source = p.v),
                    ),
                ],
              ),
              if (_source == ExpensePaySource.supplier) ...[
                const SizedBox(height: 12),
                ExpenseFieldBox(
                  label: 'المورد',
                  icon: Icons.local_shipping_outlined,
                  value: _supplierName.isEmpty ? 'اختر المورد' : _supplierName,
                  muted: _supplierName.isEmpty,
                  trailing: Icons.chevron_left_rounded,
                  onTap: () async {
                    final list = await DatabaseHelper()
                        .listActiveSuppliersForPicker();
                    if (!context.mounted) return;
                    final p = await showDialog<({int id, String name})>(
                      context: context,
                      builder: (c) => SimpleDialog(
                        title: const Text('اختر المورد'),
                        children: [
                          for (final s in list)
                            SimpleDialogOption(
                              onPressed: () => Navigator.pop(c, s),
                              child: Text(s.name),
                            ),
                        ],
                      ),
                    );
                    if (p != null) {
                      setState(() {
                        _supplierId = p.id;
                        _supplierName = p.name;
                      });
                    }
                  },
                ),
              ],
              const SizedBox(height: 12),
              ExpenseFieldBox(
                label: 'تاريخ الدفع',
                icon: Icons.event_rounded,
                value: _dayFmt.format(_date),
                trailing: Icons.chevron_left_rounded,
                onTap: () async {
                  final t = DateTime.now();
                  final p = await showDatePicker(
                    context: context,
                    firstDate: DateTime(2018),
                    lastDate: DateTime(t.year, t.month, t.day),
                    initialDate: _date,
                  );
                  if (p != null) setState(() => _date = p);
                },
              ),
              const SizedBox(height: 10),
              Text(
                note,
                style: TextStyle(
                  color: OilChangeFormTheme.secondaryText(context),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed:
                _source == ExpensePaySource.supplier && _supplierId == null
                ? null
                : () => Navigator.pop(context, (
                    source: _source,
                    supplierId: _source == ExpensePaySource.supplier
                        ? _supplierId
                        : null,
                    paidAt: _date,
                  )),
            child: const Text('دُفع'),
          ),
        ],
      ),
    );
  }
}

/// اختيار موظف لمصروف الراتب.
class ExpenseEmployeePickerDialog extends StatefulWidget {
  const ExpenseEmployeePickerDialog({super.key});

  @override
  State<ExpenseEmployeePickerDialog> createState() =>
      _ExpenseEmployeePickerDialogState();
}

class _ExpenseEmployeePickerDialogState
    extends State<ExpenseEmployeePickerDialog> {
  final _search = TextEditingController();
  List<ExpenseEmployeeOption> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _search.addListener(() => unawaited(_reload()));
    unawaited(_reload());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final rows = await DatabaseHelper().searchEmployeesForExpense(
      query: _search.text,
    );
    if (!mounted) return;
    setState(() {
      _items = rows.map(ExpenseEmployeeOption.fromMap).toList();
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('اختيار موظف'),
        content: SizedBox(
          width: 480,
          height: 400,
          child: Column(
            children: [
              TextField(
                controller: _search,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded),
                  hintText: 'ابحث بالاسم أو الهاتف',
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _items.isEmpty
                    ? const Center(child: Text('لا توجد نتائج.'))
                    : ListView.separated(
                        itemCount: _items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final e = _items[i];
                          return ListTile(
                            leading: CircleAvatar(
                              child: Text(e.name.isNotEmpty ? e.name[0] : '?'),
                            ),
                            title: Text(e.name),
                            subtitle: e.jobTitle.isEmpty
                                ? null
                                : Text(e.jobTitle),
                            onTap: () => Navigator.of(context).pop(e),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
        ],
      ),
    );
  }
}
