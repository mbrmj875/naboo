// خطة «افتح أي ملف»: يختار صاحب المحل ملفاً بأي امتداد، فيقرؤه نابو ويقول
// ما في كل ورقة وأين تذهب، ثم كل ورقة تفتح معالجها (معاينة ثم حفظ ثم تراجع).
// لا يُحفظ شيء في هذه الشاشة.

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../file_understanding.dart';
import '../incoming/incoming_import_file.dart';
import '../raw_table.dart';
import '../sources/import_file_reader.dart';
import 'page_read_screen.dart';
import 'party_import_wizard_screen.dart';
import 'product_import_wizard_screen.dart';

class AnyFileImportScreen extends StatefulWidget {
  const AnyFileImportScreen({
    super.key,
    this.showVehicles = false,
    this.initialFile,
  });

  final bool showVehicles;

  /// ملف وصل بالمشاركة أو رفع QR: يُقرأ مباشرة.
  final ImportIncomingFile? initialFile;

  @override
  State<AnyFileImportScreen> createState() => _AnyFileImportScreenState();
}

class _AnyFileImportScreenState extends State<AnyFileImportScreen> {
  ImportIncomingFile? _file;
  ImportFileContent? _content;
  List<SheetPlan> _plans = const [];
  String? _error;
  String? _errorCode;
  bool _busy = false;

  /// اختيار صاحب المحل إن غيّر الوجهة المقترحة.
  final Map<int, SheetDestination> _override = {};

  @override
  void initState() {
    super.initState();
    final f = widget.initialFile;
    if (f != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _open(f);
      });
    }
  }

  Future<void> _pick() async {
    final picked = await FilePicker.pickFile(type: FileType.any);
    if (picked == null) return;
    Uint8List bytes;
    try {
      bytes = await picked.readAsBytes();
    } catch (_) {
      bytes = Uint8List(0);
    }
    await _open(ImportIncomingFile(bytes, picked.name));
  }

  Future<void> _open(ImportIncomingFile f) async {
    setState(() {
      _busy = true;
      _error = null;
      _errorCode = null;
      _file = f;
      _content = null;
      _plans = const [];
      _override.clear();
    });
    try {
      if (f.bytes.isEmpty) {
        throw const ImportFileException('empty', 'تعذر قراءة الملف المختار.');
      }
      final c = await ImportFileReader.read(f.bytes, fileName: f.name);
      final plans = FileUnderstanding.of(
        c,
      ).where((p) => p.rowCount > 0 || c.tables.length == 1).toList();
      if (!mounted) return;
      setState(() {
        _content = c;
        _plans = plans;
      });
    } on ImportFileException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.messageAr;
          _errorCode = e.code;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذر قراءة الملف: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  SheetDestination _dest(SheetPlan p) => _override[p.index] ?? p.destination;

  void _go(SheetPlan p) {
    final f = _file!;
    final d = _dest(p);
    final Widget screen = switch (d) {
      SheetDestination.products => ProductImportWizardScreen(
        initialFile: f,
        initialSheet: p.table.name,
      ),
      _ => PartyImportWizardScreen(
        kind: d.partyKind!,
        initialFile: f,
        initialSheet: p.table.name,
      ),
    };
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  IconData _icon(SheetDestination d) => switch (d) {
    SheetDestination.products => Icons.inventory_2_rounded,
    SheetDestination.customers => Icons.people_alt_rounded,
    SheetDestination.suppliers => Icons.local_shipping_rounded,
    SheetDestination.vehicles => Icons.directions_car_rounded,
    SheetDestination.none => Icons.block_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) {
            final gold = OilChangeFormTheme.goldOf(context);
            final sec = OilChangeFormTheme.secondaryText(context);
            final useful = _plans
                .where((p) => _dest(p) != SheetDestination.none)
                .toList();
            final useless = _plans
                .where((p) => _dest(p) == SheetDestination.none)
                .toList();
            return Scaffold(
              appBar: OilChangeFormTheme.appBar(
                context: context,
                title: 'افتح أي ملف',
                actions: const [],
              ),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text(
                      'Excel (الجديد والقديم)، Word، LibreOffice، CSV، صفحة '
                      'ويب، JSON، XML، جهات اتصال الهاتف، أو ملف مضغوط. نابو '
                      'يقرؤه ويقول ما فيه، ولا يُحفظ شيء قبل أن ترى المعاينة.',
                      style: TextStyle(color: sec, height: 1.45),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    FilledButton.icon(
                      onPressed: _busy ? null : _pick,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.folder_open_rounded),
                      label: Text(
                        _busy
                            ? 'يُقرأ الملف…'
                            : (_file == null ? 'اختر الملف' : 'اختر ملفاً آخر'),
                      ),
                    ),
                    if (_file != null && !_busy) ...[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        _file!.name,
                        textDirection: TextDirection.ltr,
                        textAlign: TextAlign.right,
                        style: TextStyle(color: sec, fontSize: 12),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'لم يُقرأ الملف',
                        icon: Icons.info_outline_rounded,
                        children: [
                          Text(_error!, style: const TextStyle(height: 1.45)),
                          if (_errorCode == 'needs_page_read') ...[
                            const SizedBox(height: AppSpacing.sm),
                            OutlinedButton.icon(
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => PageReadScreen(
                                    showVehicles: widget.showVehicles,
                                  ),
                                ),
                              ),
                              icon: const Icon(Icons.document_scanner_rounded),
                              label: const Text('افتح «صفحات الدفتر»'),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (_content != null && useful.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'ماذا في الملف',
                        icon: Icons.fact_check_rounded,
                        children: [
                          for (final p in useful) ...[
                            _sheetTile(p, gold, sec),
                            if (p != useful.last) const Divider(height: 1),
                          ],
                        ],
                      ),
                    ],
                    if (_content != null && useless.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: useful.isEmpty
                            ? 'لم نجد في الملف ما يفيد نابو'
                            : 'أوراق لا تفيد نابو',
                        icon: Icons.block_rounded,
                        children: [
                          for (final p in useless) ...[
                            _sheetTile(p, gold, sec),
                            if (p != useless.last) const Divider(height: 1),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _sheetTile(SheetPlan p, Color gold, Color sec) {
    final d = _dest(p);
    final many = _plans.length > 1;
    final choices = [
      SheetDestination.products,
      SheetDestination.customers,
      SheetDestination.suppliers,
      if (widget.showVehicles || d == SheetDestination.vehicles)
        SheetDestination.vehicles,
      SheetDestination.none,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(_icon(d), color: d == SheetDestination.none ? sec : gold),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  many
                      ? '${p.table.name} — ${rowsAr(p.rowCount)}'
                      : rowsAr(p.rowCount),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              DropdownButton<SheetDestination>(
                value: d,
                underline: const SizedBox.shrink(),
                items: [
                  for (final c in choices)
                    DropdownMenuItem(value: c, child: Text(c.labelAr)),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _override[p.index] = v);
                },
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            _override.containsKey(p.index) ? 'اختيارك.' : p.reasonAr,
            style: TextStyle(color: sec, height: 1.4),
          ),
          if (p.fieldsAr.isNotEmpty && !_override.containsKey(p.index)) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'عرفنا: ${p.fieldsAr.join('، ')}',
              style: TextStyle(color: sec, fontSize: 12),
            ),
          ],
          if (d != SheetDestination.none) ...[
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: () => _go(p),
                icon: const Icon(Icons.chevron_left_rounded),
                label: Text('راجعها وأدخلها في ${d.labelAr}'),
              ),
            ),
          ],
          if (_previewRows(p).isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(_previewRows(p), style: TextStyle(color: sec, fontSize: 12)),
          ],
        ],
      ),
    );
  }

  /// أول سطرين كما في الملف، ليعرف صاحب المحل الورقة.
  String _previewRows(SheetPlan p) {
    String line(RawRow r) => r.cells
        .where((c) => c != null && c.trim().isNotEmpty)
        .take(4)
        .join(' · ');
    return p.table.rows.take(2).map(line).where((l) => l.isNotEmpty).join('\n');
  }
}
