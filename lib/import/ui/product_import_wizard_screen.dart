import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../providers/auth_provider.dart';
import '../../screens/settings/market_pos_import_screen.dart';
import '../../services/app_settings_repository.dart';
import '../../services/business_setup_settings.dart';
import '../../services/database_helper.dart';
import '../../services/tenant_context_service.dart';
import '../../theme/app_corner_style.dart';
import '../../theme/app_spacing.dart';
import '../../theme/design_tokens.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_owner_pin_confirm_dialog.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../column_mapper.dart';
import '../committer.dart';
import '../entity_schema.dart';
import '../product_preview.dart';
import '../assist/import_assist_client.dart';
import '../raw_table.dart';
import '../sources/import_file_reader.dart';
import '../staging_store.dart';
import '../undo.dart';
import 'import_row_edit_sheet.dart';
import 'rejected_rows_csv.dart';
import '../import_reject_log.dart';
import '../incoming/incoming_import_file.dart';

enum _Step { source, mapping, preview, saving, result }

enum _Tab { insert, update, warnings, rejected }

/// «الانتقال إلى نابو»: ملف ← ربط الأعمدة ← معاينة ← حفظ برمز المالك ←
/// نتيجة، مع التراجع خلال 7 أيام. لا يُكتب شيء قبل الحفظ.
class ProductImportWizardScreen extends StatefulWidget {
  const ProductImportWizardScreen({
    super.key,
    this.initialFile,
    this.initialSheet,
  });

  /// «افتح أي ملف»: الورقة التي فُهمت مواداً تُفتح مباشرة.
  final String? initialSheet;

  /// ملف وصل بالمشاركة أو رفع QR: يُفتح مباشرة بلا خطوة اختيار.
  final ImportIncomingFile? initialFile;

  @override
  State<ProductImportWizardScreen> createState() =>
      _ProductImportWizardScreenState();
}

class _ProductImportWizardScreenState extends State<ProductImportWizardScreen> {
  static final _money = NumberFormat('#,##0.##', 'en');

  _Step _step = _Step.source;
  bool _busy = false;
  String? _error;

  // المصدر
  List<Map<String, Object?>> _batches = const [];
  bool _supermarket = false;

  /// محل تبديل زيت: الزيوت تدخل باللتر ولزوجاتها.
  bool _oilShop = false;
  final _paste = TextEditingController();
  bool _pasteOpen = false;

  // الملف
  ImportFileContent? _file;
  int _sheet = 0;
  ColumnMapping? _mapping;
  bool _fromTemplate = false;

  // المعاينة
  ImportPolicy _policy = const ImportPolicy();
  ImportPreview? _preview;
  _Tab _tab = _Tab.insert;
  final Map<int, PreviewAction> _skipped = {};

  // الحفظ والنتيجة
  int _done = 0;
  int _total = 0;
  ImportCommitResult? _result;
  UndoResult? _undoResult;
  Duration _undoElapsed = Duration.zero;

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

  @override
  void initState() {
    super.initState();
    unawaited(_loadSource());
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
    super.dispose();
  }

  Future<void> _loadSource() async {
    try {
      final db = await DatabaseHelper().database;
      final b = await ImportStagingStore.recentBatches(
        db,
        tenantId: _tenantId,
        entity: 'product',
        limit: 10,
      );
      if (mounted) setState(() => _batches = b);
    } catch (_) {}
    try {
      final setup = await BusinessSetupSettingsData.load(
        AppSettingsRepository.instance,
      );
      if (mounted) {
        setState(() {
          _supermarket = setup.businessVertical == BusinessVertical.supermarket;
          _oilShop = setup.businessVertical == BusinessVertical.oilChange;
        });
      }
    } catch (_) {
      // فشل قراءة التخصص: قاعدة السوبرماركت تبقى مخفية.
    }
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
      // الورقة الافتراضية: أكثرها أسطراً.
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
    ColumnMapping? saved;
    try {
      final db = await DatabaseHelper().database;
      final j = await ImportStagingStore.templateFor(
        db,
        ColumnMapper.headerSignature(t),
      );
      if (j != null) {
        saved = ColumnMapping.fromJson(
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
      _mapping = saved ?? ColumnMapper.suggest(t);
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
      final fields = ProductField.values;
      final got = await ImportAssistClient.mapColumns(
        entity: 'product',
        table: t,
        fields: [
          for (final f in fields)
            AssistField(f.name, f.labelAr, required: f.required),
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

  /// [keepChoices]: عند تغيير السياسة تبقى اختيارات الدمج والاستبعاد.
  Future<void> _buildPreview({bool keepChoices = false}) async {
    final old = keepChoices ? _preview : null;
    final merged = <int>{
      if (old != null)
        for (final r in old.rows)
          if (r.altExisting != null &&
              (r.action == PreviewAction.update ||
                  r.action == PreviewAction.unchanged ||
                  _skipped[r.sourceRow] == PreviewAction.update))
            r.sourceRow,
    };
    // دمج محفوظ من استيراد سابق اختار صاحب المحل تركه: يبقى «مادة جديدة».
    final keptNew = <int>{
      if (old != null)
        for (final r in old.rows)
          if (r.altExisting != null &&
              (r.action == PreviewAction.insert ||
                  _skipped[r.sourceRow] == PreviewAction.insert))
            r.sourceRow,
    };
    final skipped = keepChoices ? {..._skipped.keys} : <int>{};
    final oldTab = _tab;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final db = await DatabaseHelper().database;
      final p = await ProductPreviewBuilder.build(
        db: db,
        table: _table!,
        mapping: _mapping!,
        tenantId: _tenantId,
        policy: _policy,
        fluidShop: _oilShop,
      );
      if (!mounted) return;
      _skipped.clear();
      for (final r in p.rows) {
        if (merged.contains(r.sourceRow) && r.altExisting != null) {
          ProductPreviewBuilder.chooseMerge(p, r, merge: true);
        } else if (keptNew.contains(r.sourceRow) && r.altExisting != null) {
          ProductPreviewBuilder.chooseMerge(p, r, merge: false);
        }
        if (skipped.contains(r.sourceRow) &&
            (r.action == PreviewAction.insert ||
                r.action == PreviewAction.update)) {
          _skipped[r.sourceRow] = r.action;
          r.action = PreviewAction.skip;
        }
      }
      setState(() {
        _preview = p;
        _step = _Step.preview;
        _tab = keepChoices
            ? oldTab
            : p.count(PreviewAction.insert) > 0 ||
                  p.count(PreviewAction.update) == 0
            ? _Tab.insert
            : _Tab.update;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر تجهيز المعاينة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPolicy(ImportPolicy p) async {
    _policy = p;
    await _buildPreview(keepChoices: true);
  }

  void _toggleSkip(PreviewRow r) {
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
    final ok = await confirmOwnerPinForSensitiveAction(
      context,
      title: 'حفظ الاستيراد',
      message:
          'ستُضاف ${p.count(PreviewAction.insert)} مادة جديدة '
          'وتُحدَّث ${p.count(PreviewAction.update)}. يمكنك التراجع خلال '
          '${ImportStagingStore.undoDays} أيام.',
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
      final r = await ProductImportCommitter().commit(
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
      unawaited(_loadSource());
      ImportRejectLog.send(
        ImportRejectLog.payload(
          entity: 'product',
          fileKind: _file?.kind,
          totalRows: p.rows.length,
          reasons: ImportRejectLog.productReasons(p),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error =
            'توقف الحفظ: $e\nما حُفظ قبل التوقف يمكن التراجع عنه من «آخر عمليات الاستيراد».';
        _step = _Step.preview;
      });
      unawaited(_loadSource());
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
      message:
          'تُحذف المواد التي أضافها هذا الاستيراد وتعود الأسعار القديمة. '
          'المواد التي بيعت أو عُدّلت بعده تبقى كما هي.',
      confirmLabel: 'تراجع',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _done = 0;
      _total = 0;
    });
    try {
      final watch = Stopwatch()..start();
      final r = await ImportUndo().undo(
        batchId,
        tenantId: _tenantId,
        actor: _actor,
        onProgress: _onProgress,
      );
      watch.stop();
      if (!mounted) return;
      // من شاشة النتيجة تظهر أرقام التراجع على الشاشة نفسها؛
      // من قائمة الدفعات (لا شاشة نتيجة لها) تظهر في نافذة.
      final onResultScreen =
          _step == _Step.result && _result?.batchId == batchId;
      setState(() {
        _undoResult = r;
        _undoElapsed = watch.elapsed;
      });
      if (!onResultScreen) _showUndoResult(r);
      unawaited(_loadSource());
    } on ImportUndoException catch (e) {
      if (mounted) setState(() => _error = e.messageAr);
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر التراجع: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showUndoResult(UndoResult r) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تم التراجع'),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  // صيغة عدد لا تحتاج مطابقة المعدود («3 مادة» كانت خطأ).
                  'المواد المحذوفة: ${r.removed} · العائدة كما كانت: ${r.restored}',
                ),
                if (r.kept.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'بقيت ${r.kept.length}:',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  for (final k in r.kept.take(30))
                    Text(
                      '• ${k.name.isEmpty ? 'سطر ${k.sourceRow}' : k.name} — ${k.reasonAr}',
                    ),
                  if (r.kept.length > 30) Text('و ${r.kept.length - 30} أخرى'),
                ],
              ],
            ),
          ),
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

  Future<void> _shareRejected() async {
    final p = _preview;
    if (p == null) return;
    final bytes = rejectedRowsCsv(p, failures: _result?.failures ?? const []);
    final base = (_file?.fileName ?? 'استيراد').replaceAll(
      RegExp(r'\.[^.]+$'),
      '',
    );
    final name = '$base - لم تدخل.csv';
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile.fromData(bytes, name: name, mimeType: 'text/csv')],
        fileNameOverrides: [name],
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
      _policy = const ImportPolicy();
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
                title: 'استيراد المواد',
                actions: const [],
              ),
              body: SafeArea(child: _body(context)),
              bottomNavigationBar: _bottomBar(context),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    return switch (_step) {
      _Step.source => _sourceView(context),
      _Step.mapping => _mappingView(context),
      _Step.preview => _previewView(context),
      _Step.saving => _savingView(context),
      _Step.result => _resultView(context),
    };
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
                    'اختر عمود: ${missing.map((f) => f.labelAr).join('، ')}',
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
                      : 'حفظ: ${p.count(PreviewAction.insert)} جديدة · ${p.count(PreviewAction.update)} تحديث',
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

  // ───── شاشة المصدر ─────

  Widget _sourceView(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sec = OilChangeFormTheme.secondaryText(context);
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        OilChangeRoyalCard.section(
          context: context,
          title: 'من أين تأتي المواد؟',
          icon: Icons.upload_file_rounded,
          children: [
            Text(
              'ملف Excel أو CSV من برنامجك القديم، أو قاعدة .db. نقرأ الملف ونريك '
              'كل شيء قبل الحفظ، ولا يُكتب شيء حتى توافق.',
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
                  helperText: 'سطر العناوين أولاً، ثم سطر لكل مادة',
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              FilledButton.tonal(
                onPressed: _busy ? null : _usePaste,
                child: const Text('متابعة'),
              ),
            ],
            if (_busy) _progressBox(context, 'جاري قراءة الملف'),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'يقبل: ‎.xlsx ‎.csv ‎.db ‎.zip — ملف ‎.xls القديم احفظه أولاً بصيغة ‎.xlsx',
              style: TextStyle(fontSize: 12, color: sec),
            ),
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
        const SizedBox(height: AppSpacing.md),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.storage_rounded, color: gold),
          title: Text(
            _supermarket
                ? 'Market POS والقاعدة المضمّنة'
                : 'من برنامج Market POS',
          ),
          subtitle: const Text('الطريقة السابقة لملفات Market POS'),
          trailing: const Icon(Icons.chevron_left_rounded),
          onTap: _busy
              ? null
              : () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const MarketPosImportScreen(),
                    ),
                  );
                  unawaited(_loadSource());
                },
        ),
      ],
    );
  }

  Widget _batchTile(BuildContext context, Map<String, Object?> b) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final id = (b['id'] as num).toInt();
    Map<String, Object?> summary = {};
    try {
      final s = b['summary_json'];
      if (s is String && s.isNotEmpty)
        summary = (jsonDecode(s) as Map).cast<String, Object?>();
    } catch (_) {}
    final at = DateTime.tryParse(
      (b['committed_at'] ?? b['created_at'] ?? '').toString(),
    )?.toLocal();
    final when = at == null
        ? ''
        : DateFormat('yyyy/MM/dd – HH:mm', 'en').format(at);
    final status = (b['status'] ?? '').toString();
    final block = ImportUndo.blockReason(b);
    final String state;
    switch (status) {
      case 'undone':
        state = 'تم التراجع';
      case 'partially_undone':
        state = 'تراجع جزئي';
      case 'committing' when block != null:
        state = block;
      default:
        if (block == null && at != null) {
          final stopped = status != 'committed';
          final left =
              ImportStagingStore.undoDays -
              DateTime.now().difference(at).inDays;
          state =
              '${stopped ? 'توقف قبل أن يكتمل · ' : ''}'
              'التراجع متاح ($left ${left == 1 ? 'يوم' : 'أيام'})';
        } else {
          state = block ?? '';
        }
    }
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
                  '$when · جديد ${summary['inserted'] ?? 0} · تحديث ${summary['updated'] ?? 0}',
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

  // ───── شاشة ربط الأعمدة ─────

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
            for (final f in ProductField.values)
              _fieldRow(context, t, m, f, sample),
          ],
        ),
        if (_busy) _progressBox(context, 'جاري تجهيز المعاينة'),
      ],
    );
  }

  Widget _fieldRow(
    BuildContext context,
    RawTable t,
    ColumnMapping m,
    ProductField f,
    RawRow sample,
  ) {
    final match = m.fields[f];
    final sec = OilChangeFormTheme.secondaryText(context);
    final value = match == null ? null : sample.cell(match.column);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs + 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  f.required ? '${f.labelAr} *' : f.labelAr,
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
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ok ? Icons.check_rounded : Icons.help_outline_rounded,
            size: 14,
            color: c,
          ),
          const SizedBox(width: 3),
          Text(
            ok ? 'واضح' : 'تحقق',
            style: TextStyle(
              fontSize: 12,
              color: c,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  // ───── شاشة المعاينة ─────

  Widget _previewView(BuildContext context) {
    final p = _preview!;
    final rows = _rowsFor(p, _tab);
    const cap = 300;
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
              'جديدة',
              p.count(PreviewAction.insert),
              AppSemanticColors.success,
            ),
            _stat(
              context,
              'تحديث',
              p.count(PreviewAction.update),
              OilChangeFormTheme.goldOf(context),
            ),
            _stat(
              context,
              'بلا تغيير',
              p.count(PreviewAction.unchanged),
              OilChangeFormTheme.secondaryText(context),
            ),
            _stat(
              context,
              'لن تدخل',
              p.count(PreviewAction.reject),
              AppSemanticColors.danger,
            ),
            if (p.count(PreviewAction.skip) > 0)
              _stat(
                context,
                'استبعدتها',
                p.count(PreviewAction.skip),
                OilChangeFormTheme.secondaryText(context),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _policyCard(context),
        const SizedBox(height: AppSpacing.md),
        SegmentedButton<_Tab>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: _Tab.insert,
              label: Text('جديدة ${p.count(PreviewAction.insert)}'),
            ),
            ButtonSegment(
              value: _Tab.update,
              label: Text('تحديث ${p.count(PreviewAction.update)}'),
            ),
            ButtonSegment(
              value: _Tab.warnings,
              label: Text('تنبيه ${p.warningRows}'),
            ),
            ButtonSegment(
              value: _Tab.rejected,
              label: Text('مرفوض ${p.count(PreviewAction.reject)}'),
            ),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_tab == _Tab.rejected && p.count(PreviewAction.reject) > 0)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _shareRejected,
              icon: const Icon(Icons.share_rounded, size: 18),
              label: const Text('مشاركة المرفوض كملف لتصحيحه'),
            ),
          ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Text(
              'لا شيء هنا.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
          ),
        for (final r in rows.take(cap)) _rowCard(context, r),
        if (rows.length > cap)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Text(
              'و ${rows.length - cap} سطراً آخر بنفس الحالة.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
          ),
        if (_busy) _progressBox(context, 'جاري تحديث المعاينة'),
      ],
    );
  }

  List<PreviewRow> _rowsFor(ImportPreview p, _Tab tab) => switch (tab) {
    _Tab.insert => [
      for (final r in p.rows)
        if (r.action == PreviewAction.insert ||
            (r.action == PreviewAction.skip &&
                _skipped[r.sourceRow] == PreviewAction.insert))
          r,
    ],
    _Tab.update => [
      for (final r in p.rows)
        if (r.action == PreviewAction.update ||
            (r.action == PreviewAction.skip &&
                _skipped[r.sourceRow] == PreviewAction.update))
          r,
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

  Widget _stat(BuildContext context, String label, int n, Color c) {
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
            '$n',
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

  Widget _policyCard(BuildContext context) {
    final sec = OilChangeFormTheme.secondaryText(context);
    return OilChangeRoyalCard.section(
      context: context,
      title: 'المواد الموجودة في المحل',
      icon: Icons.tune_rounded,
      children: [
        Text(
          'الكمية',
          style: TextStyle(fontWeight: FontWeight.w700, color: sec),
        ),
        const SizedBox(height: AppSpacing.xs),
        SegmentedButton<QtyPolicy>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: QtyPolicy.keep, label: Text('لا تُمس')),
            ButtonSegment(value: QtyPolicy.replace, label: Text('كمية الملف')),
            ButtonSegment(value: QtyPolicy.add, label: Text('تُضاف')),
          ],
          selected: {_policy.qtyOnUpdate},
          onSelectionChanged: _busy
              ? null
              : (s) => _setPolicy(
                  ImportPolicy(
                    qtyOnUpdate: s.first,
                    updatePrices: _policy.updatePrices,
                    updateNames: _policy.updateNames,
                  ),
                ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('تحديث الأسعار من الملف'),
          value: _policy.updatePrices,
          onChanged: _busy
              ? null
              : (v) => _setPolicy(
                  ImportPolicy(
                    qtyOnUpdate: _policy.qtyOnUpdate,
                    updatePrices: v,
                    updateNames: _policy.updateNames,
                  ),
                ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('تغيير الأسماء إلى أسماء الملف'),
          subtitle: const Text('الافتراضي: يبقى الاسم كما سمّيته في المحل'),
          value: _policy.updateNames,
          onChanged: _busy
              ? null
              : (v) => _setPolicy(
                  ImportPolicy(
                    qtyOnUpdate: _policy.qtyOnUpdate,
                    updatePrices: _policy.updatePrices,
                    updateNames: v,
                  ),
                ),
        ),
      ],
    );
  }

  Widget _rowCard(BuildContext context, PreviewRow r) {
    final sec = OilChangeFormTheme.secondaryText(context);
    final d = r.draft;
    final skipped = r.action == PreviewAction.skip;
    final title =
        d?.name ??
        (r.raw.values.firstWhere(
              (v) => v != null && v.trim().isNotEmpty,
              orElse: () => '',
            ) ??
            '');
    final lines = <String>[];
    if (r.action == PreviewAction.reject) {
      lines.add(
        'سطر ${r.sourceRow} · ${r.reject == null ? 'مرفوض' : rejectReasonAr(r.reject!)}',
      );
    } else if (d != null) {
      lines.add(
        [
          'سطر ${r.sourceRow}',
          if (d.barcode.isNotEmpty) d.barcode,
          'بيع ${_money.format(d.sellPrice)}',
          if (d.buyPrice != null) 'شراء ${_money.format(d.buyPrice)}',
          if (d.qty != null &&
              (r.action == PreviewAction.insert ||
                  r.changes.containsKey('isActive') ||
                  _policy.qtyOnUpdate != QtyPolicy.keep))
            'كمية ${_money.format(d.qty)}',
          if (d.category.isNotEmpty)
            d.categorySuggested ? '${d.category} (مقترح)' : d.category,
          if (d.packLabel != null) d.packLabel!,
        ].join(' · '),
      );
      final fl = d.fluid;
      if (fl != null && r.action == PreviewAction.insert) {
        lines.add('يدخل: ${fl.productName} — ${fl.summaryAr}');
      } else if (d.fluidReviewAr != null) {
        lines.add(d.fluidReviewAr!);
      }
      if (r.existing != null && r.changes.isNotEmpty) {
        lines.add('يتغير: ${_changesAr(r)}');
      }
      if (r.existing != null && r.qtyDelta.abs() > 1e-9) {
        lines.add(
          'الكمية ${r.qtyDelta > 0 ? '+' : ''}${_money.format(r.qtyDelta)}',
        );
      }
    }
    final p = _preview!;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Opacity(
        opacity: skipped ? 0.55 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      decoration: skipped ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
                if (r.action == PreviewAction.insert && d != null)
                  IconButton(
                    tooltip: 'تعديلها',
                    visualDensity: VisualDensity.compact,
                    onPressed: () async {
                      if (await showImportRowEditSheet(context, r) && mounted) {
                        setState(() {});
                      }
                    },
                    icon: const Icon(Icons.edit_rounded, size: 20),
                  ),
                if (r.action != PreviewAction.reject &&
                    r.action != PreviewAction.unchanged)
                  IconButton(
                    tooltip: skipped ? 'إرجاعها' : 'استبعادها',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _toggleSkip(r),
                    icon: Icon(
                      skipped
                          ? Icons.undo_rounded
                          : Icons.remove_circle_outline_rounded,
                      size: 20,
                    ),
                  ),
              ],
            ),
            for (final l in lines)
              Text(
                l,
                style: TextStyle(fontSize: 12.5, color: sec, height: 1.4),
              ),
            for (final w in r.warnings)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.warning_amber_rounded,
                      size: 15,
                      color: AppSemanticColors.warning,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        previewWarningAr(w),
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ),
            if (r.altExisting != null &&
                !skipped &&
                r.action != PreviewAction.reject) ...[
              const SizedBox(height: AppSpacing.sm),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  const ButtonSegment(value: false, label: Text('مادة جديدة')),
                  ButtonSegment(
                    value: true,
                    label: Text(
                      'دمج مع «${r.altExisting!.name}»',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                selected: {r.action == PreviewAction.update},
                onSelectionChanged: (s) => setState(() {
                  ProductPreviewBuilder.chooseMerge(p, r, merge: s.first);
                }),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _changesAr(PreviewRow r) {
    final e = r.existing!;
    String money(Object? v) => v is num ? _money.format(v) : '—';
    final out = <String>[];
    r.changes.forEach((k, v) {
      switch (k) {
        case 'sellPrice':
          out.add('سعر البيع ${money(e['sellPrice'])} ← ${money(v)}');
        case 'buyPrice':
          out.add('الشراء ${money(e['buyPrice'])} ← ${money(v)}');
        case 'name':
          out.add('الاسم ← $v');
        case 'barcode':
          out.add('باركود ← $v');
        case 'category':
          out.add('التصنيف ← $v');
        case 'buyConversionLabel':
          out.add('العبوة ← $v');
        case 'lowStockThreshold':
          out.add('حد النقص ← ${money(v)}');
        case 'supplierName':
          out.add('المورد ← $v');
        case 'isActive':
          out.add('تُعاد من الأرشيف');
      }
    });
    return out.join(' · ');
  }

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
            Text(
              'لا تغلق الشاشة. كل 500 سطر تُحفظ معاً، فإن انقطع شيء يبقى ما حُفظ سليماً.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: OilChangeFormTheme.secondaryText(context),
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultView(BuildContext context) {
    final r = _result!;
    final p = _preview!;
    final sec = OilChangeFormTheme.secondaryText(context);
    final rejected = rejectedRowsCount(p, failures: r.failures);
    final u = _undoResult;
    if (u != null) return _undoneView(context, u);
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        const Icon(
          Icons.check_circle_rounded,
          size: 56,
          color: AppSemanticColors.success,
        ),
        const SizedBox(height: AppSpacing.sm),
        const Text(
          'تم الاستيراد',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        Text(
          'في ${(r.elapsed.inMilliseconds / 1000).toStringAsFixed(1)} ثانية',
          textAlign: TextAlign.center,
          style: TextStyle(color: sec),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            _stat(context, 'أُضيفت', r.inserted, AppSemanticColors.success),
            _stat(
              context,
              'حُدّثت',
              r.updated,
              OilChangeFormTheme.goldOf(context),
            ),
            _stat(context, 'بلا تغيير', r.unchanged, sec),
            _stat(context, 'لم تدخل', rejected, AppSemanticColors.danger),
            if (r.createdCategories > 0)
              _stat(
                context,
                'تصنيف جديد',
                r.createdCategories,
                AppSemanticColors.info,
              ),
          ],
        ),
        if (r.failures.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          OilChangeRoyalCard.section(
            context: context,
            title: 'أسطر توقفت عند الحفظ',
            icon: Icons.error_outline_rounded,
            children: [
              for (final f in r.failures.take(30))
                Text(
                  '• سطر ${f.sourceRow} ${f.name} — ${f.reasonAr}',
                  style: const TextStyle(height: 1.4),
                ),
              if (r.failures.length > 30)
                Text('و ${r.failures.length - 30} أخرى'),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        if (rejected > 0)
          OutlinedButton.icon(
            onPressed: _shareRejected,
            icon: const Icon(Icons.share_rounded),
            label: Text('مشاركة ما لم يدخل ($rejected) لتصحيحه'),
          ),
        const SizedBox(height: AppSpacing.sm),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _undo(r.batchId),
          icon: const Icon(Icons.undo_rounded),
          label: const Text('تراجع عن هذا الاستيراد'),
          style: OutlinedButton.styleFrom(
            foregroundColor: AppSemanticColors.danger,
          ),
        ),
        if (_busy) _progressBox(context, 'جاري التراجع'),
        const SizedBox(height: AppSpacing.sm),
        FilledButton.icon(
          onPressed: _busy ? null : _restart,
          icon: const Icon(Icons.upload_file_rounded),
          label: const Text('استيراد ملف آخر'),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
          child: const Text('تم'),
        ),
      ],
    );
  }

  /// شاشة النتيجة بعد التراجع: أرقام التراجع لا أرقام الحفظ.
  Widget _undoneView(BuildContext context, UndoResult u) {
    final r = _result!;
    final sec = OilChangeFormTheme.secondaryText(context);
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _errorBox(context),
        const Icon(
          Icons.undo_rounded,
          size: 56,
          color: AppSemanticColors.warning,
        ),
        const SizedBox(height: AppSpacing.sm),
        const Text(
          'تم التراجع عن هذا الاستيراد',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        Text(
          'في ${(_undoElapsed.inMilliseconds / 1000).toStringAsFixed(1)} ثانية',
          textAlign: TextAlign.center,
          style: TextStyle(color: sec),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            _stat(context, 'حُذفت', u.removed, AppSemanticColors.danger),
            _stat(
              context,
              'عادت كما كانت',
              u.restored,
              OilChangeFormTheme.goldOf(context),
            ),
            _stat(context, 'بقيت', u.kept.length, AppSemanticColors.warning),
            if (u.categoriesRemoved > 0)
              _stat(
                context,
                'تصنيف حُذف',
                u.categoriesRemoved,
                AppSemanticColors.info,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'كان الاستيراد: ${r.inserted} جديدة · ${r.updated} تحديث',
          textAlign: TextAlign.center,
          style: TextStyle(color: sec),
        ),
        if (u.kept.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          OilChangeRoyalCard.section(
            context: context,
            title: 'بقيت كما هي',
            icon: Icons.info_outline_rounded,
            children: [
              for (final k in u.kept.take(30))
                Text(
                  '• ${k.name.isEmpty ? 'سطر ${k.sourceRow}' : k.name} — ${k.reasonAr}',
                  style: const TextStyle(height: 1.4),
                ),
              if (u.kept.length > 30) Text('و ${u.kept.length - 30} أخرى'),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        FilledButton.icon(
          onPressed: _busy ? null : _restart,
          icon: const Icon(Icons.upload_file_rounded),
          label: const Text('استيراد ملف آخر'),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
          child: const Text('تم'),
        ),
      ],
    );
  }
}
