// خطة الاستيراد، المرحلة 3: شاشة استيراد الزبائن وديونهم أو الموردين وأرصدتهم.
//
// نفس خطوات استيراد المواد: ملف ← ربط الأعمدة ← معاينة ← حفظ برمز المالك ←
// نتيجة، والتراجع خلال 7 أيام.

import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../services/database_helper.dart';
import '../../services/tenant_context_service.dart';
import '../../theme/app_corner_style.dart';
import '../../theme/app_spacing.dart';
import '../../theme/design_tokens.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_owner_pin_confirm_dialog.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../product_preview.dart' show PreviewAction;
import '../assist/import_assist_client.dart';
import '../column_mapper.dart' show ColumnMatch;
import '../raw_table.dart';
import '../sources/import_file_reader.dart';
import '../staging_store.dart';
import '../undo.dart' show ImportUndo, ImportUndoException;
import '../parties/opening_debt_gate.dart';
import '../parties/party_committer.dart';
import '../parties/party_mapper.dart';
import '../parties/party_preview.dart';
import '../parties/party_schema.dart';
import '../parties/vehicle_import.dart';
import '../import_reject_log.dart';
import '../incoming/incoming_import_file.dart';

enum _Step { source, mapping, preview, saving, result }

enum _Tab { insert, existing, warnings, rejected }

class PartyImportWizardScreen extends StatefulWidget {
  const PartyImportWizardScreen({
    super.key,
    required this.kind,
    this.initialFile,
    this.initialSheet,
  });

  /// «افتح أي ملف»: الورقة التي فُهمت لهذا النوع تُفتح مباشرة.
  final String? initialSheet;

  final PartyKind kind;

  /// ملف وصل بالمشاركة أو رفع QR: يُفتح مباشرة بلا خطوة اختيار.
  final ImportIncomingFile? initialFile;

  @override
  State<PartyImportWizardScreen> createState() =>
      _PartyImportWizardScreenState();
}

class _PartyImportWizardScreenState extends State<PartyImportWizardScreen> {
  static final _money = NumberFormat('#,##0', 'en');

  PartyKind get _kind => widget.kind;
  bool get _isCustomer => _kind == PartyKind.customer;
  bool get _isVehicle => _kind == PartyKind.vehicle;

  _Step _step = _Step.source;
  bool _busy = false;
  String? _error;

  List<Map<String, Object?>> _batches = const [];
  final _paste = TextEditingController();
  bool _pasteOpen = false;

  ImportFileContent? _file;
  int _sheet = 0;
  PartyMapping? _mapping;
  bool _fromTemplate = false;

  PartyPolicy _policy = const PartyPolicy();
  final _rate = TextEditingController();
  PartyPreview? _preview;
  _Tab _tab = _Tab.insert;
  final Map<int, PreviewAction> _skipped = {};

  int _done = 0;
  int _total = 0;
  PartyCommitResult? _result;
  PartyUndoResult? _undoResult;

  int get _tenantId =>
      TenantContextService.instance.activeTenantId.clamp(1, 999999999);

  RawTable? get _table =>
      _file == null || _file!.tables.isEmpty ? null : _file!.tables[_sheet];

  String? get _actor {
    try {
      final n = context.read<AuthProvider>().displayName.trim();
      return n.isEmpty ? null : n;
    } catch (_) {
      return null;
    }
  }

  String get _balanceWord => _isCustomer ? 'دين' : 'رصيد';

  @override
  void initState() {
    super.initState();
    unawaited(_loadBatches());
    final f = widget.initialFile;
    if (f != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_openBytes(f.bytes, f.name));
      });
    }
  }

  @override
  void dispose() {
    _paste.dispose();
    _rate.dispose();
    super.dispose();
  }

  Future<void> _loadBatches() async {
    try {
      final db = await DatabaseHelper().database;
      final b = await ImportStagingStore.recentBatches(
        db,
        tenantId: _tenantId,
        entity: _kind.entity,
        limit: 10,
      );
      if (mounted) setState(() => _batches = b);
    } catch (_) {}
  }

  // ───────────── المصدر ─────────────

  Future<void> _pickFile() async {
    final picked = await FilePicker.pickFile(type: FileType.any);
    if (picked == null) return;
    Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {
      bytes = Uint8List(0);
    }
    await _openBytes(bytes, picked.name);
  }

  Future<void> _usePaste() async {
    final text = _paste.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'الصق الجدول أولاً.');
      return;
    }
    await _openBytes(Uint8List.fromList(utf8.encode(text)), 'لصق.csv');
  }

  Future<void> _openBytes(Uint8List bytes, String name) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (bytes.isEmpty) {
        throw const ImportFileException('empty', 'تعذر قراءة الملف المختار.');
      }
      final f = await ImportFileReader.read(bytes, fileName: name);
      final usable = [
        for (final t in f.tables)
          if (t.rows.isNotEmpty) t,
      ];
      if (usable.isEmpty) {
        throw const ImportFileException(
          'no_rows',
          'لم نجد في الملف أسطراً فيها بيانات.',
        );
      }
      var best = 0;
      for (var i = 1; i < usable.length; i++) {
        if (usable[i].rows.length > usable[best].rows.length) best = i;
      }
      final wanted = usable.indexWhere((t) => t.name == widget.initialSheet);
      if (wanted >= 0) best = wanted;
      _file = ImportFileContent(
        kind: f.kind,
        fileName: f.fileName,
        tables: usable,
      );
      await _selectSheet(best);
      if (!mounted) return;
      setState(() => _step = _Step.mapping);
    } on ImportFileException catch (e) {
      if (mounted) setState(() => _error = e.messageAr);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر قراءة الملف: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectSheet(int i) async {
    _sheet = i;
    final t = _table!;
    PartyMapping? saved;
    try {
      final db = await DatabaseHelper().database;
      final j = await ImportStagingStore.templateFor(
        db,
        PartyMapper.signature(_kind, t),
      );
      if (j != null) {
        saved = PartyMapping.fromJson(
          _kind,
          (jsonDecode(j) as Map).cast<String, Object?>(),
          t.columnCount,
        );
        if (saved.missingRequired.isNotEmpty) saved = null;
      }
    } catch (_) {
      saved = null;
    }
    if (!mounted) return;
    setState(() {
      _fromTemplate = saved != null;
      _assistNote = null;
      _mapping = saved ?? PartyMapper.suggest(_kind, t);
    });
  }

  bool _assisting = false;
  String? _assistNote;

  bool get _canAssist {
    final m = _mapping;
    if (m == null || _fromTemplate) return false;
    return m.missingRequired.isNotEmpty ||
        m.fields.values.any((x) => x.needsReview);
  }

  Future<void> _assist() async {
    final t = _table;
    final m = _mapping;
    if (t == null || m == null) return;
    setState(() {
      _assisting = true;
      _assistNote = null;
      _error = null;
    });
    try {
      final fields = _kind.fields;
      final got = await ImportAssistClient.mapColumns(
        entity: _kind.entity,
        table: t,
        fields: [
          for (final f in fields)
            AssistField(
              f.name,
              _kind.labelOf(f),
              required: _kind.isRequired(f),
            ),
        ],
      );
      var next = _mapping!;
      var changed = 0;
      for (final f in fields) {
        final cur = next.fields[f];
        final a = got[f.name];
        if (a == null || (cur != null && !cur.needsReview)) continue;
        // لا يأخذ عموداً عليه حقل واضح.
        final taken = next.fields.entries.any(
          (e) =>
              e.key != f && e.value.column == a.column && !e.value.needsReview,
        );
        if (taken || cur?.column == a.column) continue;
        next = next.withMatch(
          f,
          ColumnMatch(
            a.column,
            a.confidence.clamp(0.0, 0.69),
            'اقتراح المساعد',
          ),
        );
        changed++;
      }
      if (!mounted) return;
      setState(() {
        _mapping = next;
        _assistNote = changed == 0
            ? 'لم يجد المساعد ربطاً أفضل.'
            : 'اقترح المساعد $changed. راجعها، فكلها عليها «تحقق».';
      });
    } on ImportAssistException catch (e) {
      if (mounted) setState(() => _assistNote = e.messageAr);
    } finally {
      if (mounted) setState(() => _assisting = false);
    }
  }

  Widget _assistButton(BuildContext context) {
    if (!_canAssist && _assistNote == null) return const SizedBox.shrink();
    final sec = OilChangeFormTheme.secondaryText(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_canAssist)
            OutlinedButton.icon(
              onPressed: _busy || _assisting ? null : _assist,
              icon: _assisting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_awesome_rounded),
              label: const Text('ساعدني في ربط الأعمدة'),
            ),
          if (_canAssist)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'يُرسل العناوين و20 سطراً فقط (الأرقام الطويلة مخفية).',
                style: TextStyle(fontSize: 12, color: sec),
              ),
            ),
          if (_assistNote != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(_assistNote!, style: TextStyle(color: sec)),
            ),
        ],
      ),
    );
  }

  // ───────────── المعاينة ─────────────

  Future<void> _buildPreview({bool keepChoices = false}) async {
    final skipped = keepChoices ? {..._skipped.keys} : <int>{};
    final oldTab = _tab;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final db = await DatabaseHelper().database;
      final p = _isVehicle
          ? await VehiclePreviewBuilder.build(
              db: db,
              table: _table!,
              mapping: _mapping!,
              tenantId: _tenantId,
            )
          : await PartyPreviewBuilder.build(
              db: db,
              kind: _kind,
              table: _table!,
              mapping: _mapping!,
              tenantId: _tenantId,
              policy: _policy,
            );
      if (!mounted) return;
      _skipped.clear();
      for (final r in p.rows) {
        if (skipped.contains(r.sourceRow) &&
            (r.action == PreviewAction.insert ||
                r.action == PreviewAction.update)) {
          _skipped[r.sourceRow] = r.action;
          r.action = PreviewAction.skip;
        }
      }
      // يُحفظ ربط الأعمدة لملف بنفس العناوين.
      unawaited(
        ImportStagingStore.saveTemplate(
          db,
          signature: PartyMapper.signature(_kind, _table!),
          entity: _kind.entity,
          mapping: _mapping!.toJson(),
        ),
      );
      setState(() {
        _preview = p;
        _step = _Step.preview;
        _tab = keepChoices
            ? oldTab
            : p.count(PreviewAction.insert) > 0
            ? _Tab.insert
            : _Tab.existing;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر تجهيز المعاينة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPolicy(PartyPolicy p) async {
    _policy = p;
    await _buildPreview(keepChoices: true);
  }

  void _toggleSkip(PartyRow r) {
    setState(() {
      if (r.action == PreviewAction.skip) {
        r.action = _skipped.remove(r.sourceRow) ?? PreviewAction.insert;
      } else {
        _skipped[r.sourceRow] = r.action;
        r.action = PreviewAction.skip;
      }
    });
  }

  // ───────────── الحفظ ─────────────

  int get _writes =>
      (_preview?.count(PreviewAction.insert) ?? 0) +
      (_preview?.count(PreviewAction.update) ?? 0);

  Future<void> _save() async {
    final p = _preview;
    if (p == null || _writes == 0) return;
    final bal = p.balanceFilsToAdd;
    if ((_isCustomer && bal > 0) ||
        (_isVehicle && p.count(PreviewAction.insert) > 0)) {
      setState(() => _busy = true);
      final gate = await OpeningDebtGate.check(vehicles: _isVehicle);
      if (!mounted) return;
      setState(() => _busy = false);
      if (!gate.allowed) {
        setState(
          () => _error = [
            gate.message ?? 'لا يمكن استيراد الديون الآن.',
            for (final d in gate.oldDevices) '• $d',
          ].join('\n'),
        );
        return;
      }
    }
    final ok = await confirmOwnerPinForSensitiveAction(
      context,
      title: 'حفظ الاستيراد',
      message:
          'سيُضاف ${p.count(PreviewAction.insert)} ${_kind.singularAr} جديد '
          'ويُحدَّث ${p.count(PreviewAction.update)}'
          '${bal > 0 ? '، ويُسجَّل $_balanceWord افتتاحي مجموعه ${_money.format(bal / 1000)} د.ع' : ''}. '
          'يمكنك التراجع خلال ${ImportStagingStore.undoDays} أيام.',
      confirmLabel: 'حفظ',
    );
    if (!ok || !mounted) return;
    setState(() {
      _step = _Step.saving;
      _done = 0;
      _total = p.rows.length;
      _error = null;
    });
    try {
      final r = await PartyImportCommitter().commit(
        p,
        tenantId: _tenantId,
        fileName: _file?.fileName,
        sourceKind: _file?.kind.name,
        actor: _actor,
        onProgress: _onProgress,
      );
      if (!mounted) return;
      setState(() {
        _result = r;
        _undoResult = null;
        _step = _Step.result;
      });
      unawaited(_loadBatches());
      ImportRejectLog.send(
        ImportRejectLog.payload(
          entity: _kind.entity,
          fileKind: _file?.kind,
          totalRows: p.rows.length,
          reasons: ImportRejectLog.partyReasons(p),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error =
            'توقف الحفظ: $e\nما حُفظ قبل التوقف يمكن التراجع عنه من «آخر عمليات الاستيراد».';
        _step = _Step.preview;
      });
      unawaited(_loadBatches());
    }
  }

  void _onProgress(int done, int total) {
    if (!mounted) return;
    setState(() {
      _done = done;
      _total = total;
    });
  }

  Future<void> _undo(int batchId) async {
    final ok = await confirmOwnerPinForSensitiveAction(
      context,
      title: 'التراجع عن الاستيراد',
      message: _isVehicle
          ? 'تُحذف السيارات التي أضافها هذا الاستيراد. السيارة التي فُتحت '
                'لها بطاقة بعده تبقى.'
          : 'يُحذف من أضافه هذا الاستيراد مع ${_isCustomer ? 'ديونهم' : 'أرصدتهم'} '
                'الافتتاحية. من تعامل معه أحد بعد الاستيراد يبقى كما هو.',
      confirmLabel: 'تراجع',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await PartyImportCommitter().undo(batchId, tenantId: _tenantId);
      if (!mounted) return;
      final onResult = _step == _Step.result && _result?.batchId == batchId;
      setState(() => _undoResult = r);
      if (!onResult) _showUndo(r);
      unawaited(_loadBatches());
    } on ImportUndoException catch (e) {
      if (mounted) setState(() => _error = e.messageAr);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر التراجع: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showUndo(PartyUndoResult r) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تم التراجع'),
          content: SingleChildScrollView(child: _undoSummary(ctx, r)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('حسناً'),
            ),
          ],
        ),
      ),
    );
  }

  void _restart() {
    setState(() {
      _step = _Step.source;
      _file = null;
      _mapping = null;
      _preview = null;
      _result = null;
      _undoResult = null;
      _error = null;
      _policy = const PartyPolicy();
      _rate.clear();
      _paste.clear();
      _pasteOpen = false;
    });
  }

  bool _back() {
    switch (_step) {
      case _Step.mapping:
        _restart();
        return false;
      case _Step.preview:
        setState(() => _step = _Step.mapping);
        return false;
      case _Step.saving:
        return false;
      case _Step.source:
      case _Step.result:
        return true;
    }
  }

  // ───────────── البناء ─────────────

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: PopScope(
          canPop: _step == _Step.source || _step == _Step.result,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _back();
          },
          child: Builder(
            builder: (context) => Scaffold(
              appBar: OilChangeFormTheme.appBar(
                context: context,
                title: 'استيراد ${_kind.labelAr}',
                actions: const [],
              ),
              body: SafeArea(
                child: switch (_step) {
                  _Step.source => _sourceView(context),
                  _Step.mapping => _mappingView(context),
                  _Step.preview => _previewView(context),
                  _Step.saving => _savingView(context),
                  _Step.result => _resultView(context),
                },
              ),
              bottomNavigationBar: _bottomBar(context),
            ),
          ),
        ),
      ),
    );
  }

  Widget? _bottomBar(BuildContext context) {
    Widget bar(Widget child) => SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: child,
      ),
    );
    switch (_step) {
      case _Step.mapping:
        final missing = _mapping?.missingRequired ?? const [];
        return bar(
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (missing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: Text(
                    'اختر عمود: ${missing.map(_kind.labelOf).join('، ')}',
                    style: const TextStyle(
                      color: AppSemanticColors.danger,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              FilledButton.icon(
                onPressed: _busy || missing.isNotEmpty ? null : _buildPreview,
                icon: const Icon(Icons.visibility_rounded),
                label: const Text('معاينة قبل الحفظ'),
              ),
            ],
          ),
        );
      case _Step.preview:
        final p = _preview;
        if (p == null) return null;
        return bar(
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                onPressed: _busy || _writes == 0 ? null : _save,
                icon: const Icon(Icons.lock_rounded),
                label: Text(
                  _writes == 0
                      ? 'لا شيء يُحفظ'
                      : 'حفظ: ${p.count(PreviewAction.insert)} جديد · ${p.count(PreviewAction.update)} تحديث',
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'يطلب رمز المالك · يمكن التراجع خلال ${ImportStagingStore.undoDays} أيام',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: OilChangeFormTheme.secondaryText(context),
                ),
              ),
            ],
          ),
        );
      default:
        return null;
    }
  }

  Widget _errorBox(BuildContext context) {
    if (_error == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppSemanticColors.danger.withValues(alpha: 0.10),
        borderRadius: AppCornerStyle.of(context).md,
        border: Border.all(
          color: AppSemanticColors.danger.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppSemanticColors.danger,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(child: Text(_error!, style: const TextStyle(height: 1.4))),
        ],
      ),
    );
  }

  Widget _progressBox(BuildContext context, String label) {
    final v = _total > 0 ? _done / _total : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            value: v,
            color: OilChangeFormTheme.goldOf(context),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _total > 0 ? '$label… $_done من $_total' : '$label…',
            style: TextStyle(
              fontSize: 12,
              color: OilChangeFormTheme.secondaryText(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stat(BuildContext context, String label, String n, Color c) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.10),
        borderRadius: AppCornerStyle.of(context).md,
        border: Border.all(color: c.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            n,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: c,
            ),
          ),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  // ───── المصدر ─────

  Widget _sourceView(BuildContext context) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final example = switch (_kind) {
      PartyKind.customer => 'الاسم · الهاتف · العنوان · الدين',
      PartyKind.supplier => 'اسم المورد · الهاتف · المستحق له',
      PartyKind.vehicle => 'اللوحة · نوع السيارة · العداد · هاتف صاحبها',
    };
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        OilChangeRoyalCard.section(
          context: context,
          title: 'ملف ${_kind.labelAr}',
          icon: switch (_kind) {
            PartyKind.customer => Icons.people_alt_rounded,
            PartyKind.supplier => Icons.local_shipping_rounded,
            PartyKind.vehicle => Icons.directions_car_rounded,
          },
          children: [
            Text(
              'ملف Excel أو CSV فيه سطر لكل ${_kind.singularAr}، مثل: $example. '
              'نريك كل شيء قبل الحفظ، ولا يُكتب شيء حتى توافق.',
              style: TextStyle(color: sec, height: 1.45),
            ),
            const SizedBox(height: AppSpacing.md),
            FilledButton.icon(
              onPressed: _busy ? null : _pickFile,
              icon: const Icon(Icons.folder_open_rounded),
              label: const Text('اختيار ملف'),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => setState(() => _pasteOpen = !_pasteOpen),
              icon: const Icon(Icons.content_paste_rounded),
              label: const Text('لصق جدول من Excel'),
            ),
            if (_pasteOpen) ...[
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _paste,
                minLines: 4,
                maxLines: 8,
                textDirection: TextDirection.rtl,
                decoration: OilChangeFormTheme.field(
                  context: context,
                  labelText: 'الجدول',
                  hintText: 'انسخ من Excel الأسطر مع سطر العناوين، والصقها هنا',
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              FilledButton.tonal(
                onPressed: _busy ? null : _usePaste,
                child: const Text('متابعة'),
              ),
            ],
            if (_busy) _progressBox(context, 'جاري قراءة الملف'),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        OilChangeRoyalCard.section(
          context: context,
          title: 'آخر عمليات الاستيراد',
          icon: Icons.history_rounded,
          children: [
            if (_batches.isEmpty)
              Text(
                'لا يوجد استيراد سابق على هذا الجهاز.',
                style: TextStyle(color: sec),
              )
            else
              for (final b in _batches) _batchTile(context, b),
          ],
        ),
      ],
    );
  }

  Widget _batchTile(BuildContext context, Map<String, Object?> b) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final id = (b['id'] as num).toInt();
    Map<String, Object?> s = {};
    try {
      final j = b['summary_json'];
      if (j is String && j.isNotEmpty) {
        s = (jsonDecode(j) as Map).cast<String, Object?>();
      }
    } catch (_) {}
    final at = DateTime.tryParse(
      (b['committed_at'] ?? b['created_at'] ?? '').toString(),
    )?.toLocal();
    final when = at == null
        ? ''
        : DateFormat('yyyy/MM/dd – HH:mm', 'en').format(at);
    final block = ImportUndo.blockReason(b);
    final status = (b['status'] ?? '').toString();
    final state = switch (status) {
      'undone' => 'تم التراجع',
      'partially_undone' => 'تراجع جزئي',
      _ => block ?? 'التراجع متاح',
    };
    final bal = (s['balanceFils'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (b['file_name'] ?? 'ملف').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '$when · جديد ${s['inserted'] ?? 0} · تحديث ${s['updated'] ?? 0}'
                  '${bal > 0 ? ' · $_balanceWord ${_money.format(bal / 1000)}' : ''}',
                  style: TextStyle(fontSize: 12, color: sec),
                ),
                Text(state, style: TextStyle(fontSize: 12, color: sec)),
              ],
            ),
          ),
          if (block == null)
            TextButton.icon(
              onPressed: _busy ? null : () => _undo(id),
              icon: const Icon(Icons.undo_rounded, size: 18),
              label: const Text('تراجع'),
              style: TextButton.styleFrom(
                foregroundColor: AppSemanticColors.danger,
              ),
            ),
        ],
      ),
    );
  }

  // ───── ربط الأعمدة ─────

  Widget _mappingView(BuildContext context) {
    final t = _table!;
    final m = _mapping!;
    final sec = OilChangeFormTheme.secondaryText(context);
    final sample = t.rows.first;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        Text(
          '${_file!.fileName} · ${t.rows.length} سطر',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          _fromTemplate
              ? 'استعملنا ربط الأعمدة الذي حفظته آخر مرة لملف بنفس العناوين.'
              : 'ربطنا الأعمدة من عناوينها. راجع ما عليه «تحقق».',
          style: TextStyle(color: sec, height: 1.4),
        ),
        _assistButton(context),
        if (_file!.tables.length > 1) ...[
          const SizedBox(height: AppSpacing.md),
          DropdownButtonFormField<int>(
            initialValue: _sheet,
            decoration: OilChangeFormTheme.field(
              context: context,
              labelText: 'الورقة',
            ),
            items: [
              for (var i = 0; i < _file!.tables.length; i++)
                DropdownMenuItem(
                  value: i,
                  child: Text(
                    '${_file!.tables[i].name} (${_file!.tables[i].rows.length} سطر)',
                  ),
                ),
            ],
            onChanged: _busy ? null : (v) => v == null ? null : _selectSheet(v),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        OilChangeRoyalCard.section(
          context: context,
          title: 'ربط الأعمدة',
          icon: Icons.view_column_rounded,
          children: [
            for (final f in _kind.fields) _fieldRow(context, t, m, f, sample),
          ],
        ),
        if (_busy) _progressBox(context, 'جاري تجهيز المعاينة'),
      ],
    );
  }

  Widget _fieldRow(
    BuildContext context,
    RawTable t,
    PartyMapping m,
    PartyField f,
    RawRow sample,
  ) {
    final match = m.fields[f];
    final sec = OilChangeFormTheme.secondaryText(context);
    final value = match == null ? null : sample.cell(match.column);
    final label = _kind.labelOf(f);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _kind.isRequired(f) ? '$label *' : label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              if (match != null) _badge(context, ok: !match.needsReview),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          DropdownButtonFormField<int?>(
            key: ValueKey('map_${f.name}_${match?.column}'),
            initialValue: match?.column,
            isExpanded: true,
            decoration: OilChangeFormTheme.field(
              context: context,
              labelText: 'العمود',
            ),
            items: [
              const DropdownMenuItem<int?>(
                value: null,
                child: Text('— لا شيء —'),
              ),
              for (var c = 0; c < t.columnCount; c++)
                DropdownMenuItem<int?>(
                  value: c,
                  child: Text(
                    t.headers[c],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: _busy
                ? null
                : (c) => setState(() {
                    _mapping = _mapping!.withField(f, c);
                    _fromTemplate = false;
                  }),
          ),
          if (value != null && value.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'مثال: ${value.trim()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: sec),
              ),
            ),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, {required bool ok}) {
    final c = ok ? AppSemanticColors.success : AppSemanticColors.warning;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: AppCornerStyle.of(context).md,
        border: Border.all(color: c.withValues(alpha: 0.6)),
      ),
      child: Text(
        ok ? 'واضح' : 'تحقق',
        style: TextStyle(fontSize: 12, color: c, fontWeight: FontWeight.w700),
      ),
    );
  }

  // ───── المعاينة ─────

  List<PartyRow> _rowsFor(PartyPreview p, _Tab t) => switch (t) {
    _Tab.insert => [
      for (final r in p.rows)
        if (r.action == PreviewAction.insert ||
            (r.action == PreviewAction.skip &&
                _skipped[r.sourceRow] == PreviewAction.insert))
          r,
    ],
    _Tab.existing => [
      for (final r in p.rows)
        if (r.existingId != null && r.action != PreviewAction.reject) r,
    ],
    _Tab.warnings => [
      for (final r in p.rows)
        if (r.action != PreviewAction.reject && r.warnings.isNotEmpty) r,
    ],
    _Tab.rejected => [
      for (final r in p.rows)
        if (r.action == PreviewAction.reject) r,
    ],
  };

  Widget _previewView(BuildContext context) {
    final p = _preview!;
    final rows = _rowsFor(p, _tab);
    final sec = OilChangeFormTheme.secondaryText(context);
    const cap = 300;
    final bal = p.balanceFilsToAdd;
    final existing = p.rows
        .where((r) => r.existingId != null && r.action != PreviewAction.reject)
        .length;
    final warn = p.rows
        .where((r) => r.action != PreviewAction.reject && r.warnings.isNotEmpty)
        .length;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            _stat(
              context,
              'جديد',
              '${p.count(PreviewAction.insert)}',
              AppSemanticColors.success,
            ),
            _stat(
              context,
              'موجود',
              '$existing',
              OilChangeFormTheme.goldOf(context),
            ),
            _stat(
              context,
              'مرفوض',
              '${p.count(PreviewAction.reject)}',
              AppSemanticColors.danger,
            ),
            if (bal > 0)
              _stat(
                context,
                '$_balanceWord افتتاحي (${p.balanceRows})',
                _money.format(bal / 1000),
                AppSemanticColors.warning,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        if (!_isVehicle) _policyCard(context),
        const SizedBox(height: AppSpacing.md),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<_Tab>(
            segments: [
              ButtonSegment(
                value: _Tab.insert,
                label: Text('جديد ${p.count(PreviewAction.insert)}'),
              ),
              ButtonSegment(
                value: _Tab.existing,
                label: Text('موجود $existing'),
              ),
              ButtonSegment(value: _Tab.warnings, label: Text('تنبيه $warn')),
              ButtonSegment(
                value: _Tab.rejected,
                label: Text('مرفوض ${p.count(PreviewAction.reject)}'),
              ),
            ],
            selected: {_tab},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Text(
              'لا أسطر هنا.',
              textAlign: TextAlign.center,
              style: TextStyle(color: sec),
            ),
          )
        else
          for (final r in rows.take(cap)) _rowCard(context, r),
        if (rows.length > cap)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Text(
              'و ${rows.length - cap} سطراً آخر بنفس الحالة.',
              textAlign: TextAlign.center,
              style: TextStyle(color: sec),
            ),
          ),
        if (_busy) _progressBox(context, 'جاري تحديث المعاينة'),
      ],
    );
  }

  Widget _policyCard(BuildContext context) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final hasUsd = _preview!.rows.any(
      (r) =>
          (r.reasonAr ?? '').contains('سعر الصرف') ||
          r.warnings.any((w) => w.contains('دولار')),
    );
    return OilChangeRoyalCard.section(
      context: context,
      title: 'الأرصدة',
      icon: Icons.account_balance_wallet_rounded,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _policy.debtForExisting,
          onChanged: _busy
              ? null
              : (v) => _setPolicy(_policy.copyWith(debtForExisting: v)),
          title: Text(
            _isCustomer
                ? 'أضف الدين للزبائن الموجودين أصلاً'
                : 'أضف الرصيد للموردين الموجودين أصلاً',
          ),
          subtitle: Text(
            'اتركه مطفأً إن كانت ${_isCustomer ? 'ديونهم' : 'أرصدتهم'} مسجلة في نابو من قبل، '
            'وإلا تتضاعف.',
            style: TextStyle(color: sec, fontSize: 12),
          ),
        ),
        if (hasUsd || _policy.usdRate != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _rate,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: OilChangeFormTheme.field(
                    context: context,
                    labelText: 'سعر الدولار بالدينار',
                    hintText: 'مثال: 1500',
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton.tonal(
                onPressed: _busy
                    ? null
                    : () {
                        final v = double.tryParse(_rate.text.trim());
                        if (v == null || v <= 0) return;
                        _setPolicy(_policy.copyWith(usdRate: v));
                      },
                child: const Text('حوّل'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'الأرصدة المكتوبة بالدولار تُحوَّل إلى دينار بهذا السعر مرة واحدة.',
            style: TextStyle(color: sec, fontSize: 12),
          ),
        ],
      ],
    );
  }

  Widget _rowCard(BuildContext context, PartyRow r) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final skipped = r.action == PreviewAction.skip;
    final canSkip =
        skipped ||
        r.action == PreviewAction.insert ||
        r.action == PreviewAction.update;
    final v = r is VehicleRow ? r : null;
    final lines = <String>[
      if (v != null)
        [
          v.carName,
          v.model,
          v.engineSize,
          if (v.odometer != null) 'عداد ${_money.format(v.odometer)}',
        ].whereType<String>().where((x) => x.isNotEmpty).join(' · '),
      if (v?.ownerName != null) 'صاحبها: ${v!.ownerName}',
      if (v?.revive == true) 'كانت محذوفة — تعود',
      if (r.phone != null) r.phone!,
      if (r.existingId != null)
        'موجود: ${r.existingName ?? ''}'
            '${r.fill.isEmpty ? '' : ' · يُملأ: ${r.fill.keys.map(_fieldWord).join('، ')}'}',
      if (r.balanceFils > 0)
        '$_balanceWord ${_money.format(r.balanceFils / 1000)} د.ع'
            '${r.addBalance ? '' : ' (لن يُضاف)'}',
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.name.isEmpty ? 'سطر ${r.sourceRow}' : r.name,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      decoration: skipped ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  for (final l in lines)
                    Text(l, style: TextStyle(fontSize: 12, color: sec)),
                  if (r.reasonAr != null)
                    Text(
                      'السطر ${r.sourceRow}: ${r.reasonAr}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppSemanticColors.danger,
                      ),
                    ),
                  for (final w in r.warnings)
                    Text(
                      w,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppSemanticColors.warning,
                      ),
                    ),
                ],
              ),
            ),
            if (canSkip)
              TextButton(
                onPressed: _busy ? null : () => _toggleSkip(r),
                child: Text(skipped ? 'أرجعه' : 'استبعد'),
              ),
          ],
        ),
      ),
    );
  }

  static String _fieldWord(String k) => switch (k) {
    'phone' => 'الهاتف',
    'address' => 'العنوان',
    'notes' => 'الملاحظات',
    'name' => 'النوع',
    'model' => 'الموديل',
    'engine_size' => 'المحرك',
    'last_odometer' => 'العداد',
    'customer_name' => 'صاحبها',
    'customer_phone' => 'هاتف صاحبها',
    _ => k,
  };

  // ───── الحفظ والنتيجة ─────

  Widget _savingView(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.save_rounded,
              size: 48,
              color: OilChangeFormTheme.goldOf(context),
            ),
            const SizedBox(height: AppSpacing.md),
            const Text(
              'جاري الحفظ',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            _progressBox(context, 'سطر'),
          ],
        ),
      ),
    );
  }

  Widget _resultView(BuildContext context) {
    final r = _result!;
    final sec = OilChangeFormTheme.secondaryText(context);
    final u = _undoResult;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        Icon(
          u == null ? Icons.check_circle_rounded : Icons.undo_rounded,
          size: 56,
          color: u == null
              ? AppSemanticColors.success
              : OilChangeFormTheme.goldOf(context),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          u == null ? 'تم الاستيراد' : 'تم التراجع عن هذا الاستيراد',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: AppSpacing.md),
        if (u == null)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _stat(
                context,
                'أُضيف',
                '${r.inserted}',
                AppSemanticColors.success,
              ),
              _stat(
                context,
                'حُدّث',
                '${r.updated}',
                OilChangeFormTheme.goldOf(context),
              ),
              _stat(context, 'بلا تغيير', '${r.unchanged}', sec),
              _stat(
                context,
                'لم يدخل',
                '${r.notImported}',
                AppSemanticColors.danger,
              ),
              if (r.balanceFils > 0)
                _stat(
                  context,
                  '$_balanceWord افتتاحي (${r.balanceCount})',
                  _money.format(r.balanceFils / 1000),
                  AppSemanticColors.warning,
                ),
            ],
          )
        else
          _undoSummary(context, u),
        if (u == null && r.balanceFils > 0) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            _isCustomer
                ? 'الديون تظهر في «الديون» ويُسدَّد منها كأي دين آجل. لا تدخل في المبيعات ولا الصندوق.'
                : 'الأرصدة تظهر في حساب كل مورد كقائمة «رصيد افتتاحي»، بلا أثر على المخزون.',
            textAlign: TextAlign.center,
            style: TextStyle(color: sec, height: 1.4),
          ),
        ],
        if (r.failures.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          for (final f in r.failures.take(20))
            Text(
              '• السطر ${f.sourceRow} ${f.name}: ${f.reasonAr}',
              style: const TextStyle(color: AppSemanticColors.danger),
            ),
        ],
        const SizedBox(height: AppSpacing.lg),
        if (u == null)
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _undo(r.batchId),
            icon: const Icon(Icons.undo_rounded),
            label: const Text('تراجع عن هذا الاستيراد'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppSemanticColors.danger,
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton(
          onPressed: _busy ? null : _restart,
          child: const Text('استيراد ملف آخر'),
        ),
        const SizedBox(height: AppSpacing.sm),
        FilledButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('تم'),
        ),
      ],
    );
  }

  Widget _undoSummary(BuildContext context, PartyUndoResult u) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'حُذف ${u.removed}، وعاد ${u.restored} كما كان'
          '${_isVehicle ? '.' : '، وأُلغي ${u.balancesRemoved} $_balanceWord افتتاحي.'}',
        ),
        if (u.kept.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            'بقي ${u.kept.length}:',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          for (final k in u.kept.take(30))
            Text(
              '• ${k.name.isEmpty ? 'سطر ${k.sourceRow}' : k.name} — ${k.reasonAr}',
            ),
        ],
      ],
    );
  }
}
