// خطة الاستيراد، المرحلة 4: «دفتر أو ورق مكتوب» — صوّر الصفحات أو اختر PDF،
// تُقرأ جدولاً، وتراجع كل سطر بجانب صورة صفحته قبل ربط الأعمدة والمعاينة.

import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:printing/printing.dart';

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../incoming/incoming_import_file.dart';
import '../pages/page_read.dart';
import '../parties/party_schema.dart';
import 'party_import_wizard_screen.dart';
import 'product_import_wizard_screen.dart';

class PageReadScreen extends StatefulWidget {
  const PageReadScreen({super.key, this.showVehicles = false});

  final bool showVehicles;

  @override
  State<PageReadScreen> createState() => _PageReadScreenState();
}

class _PageReadScreenState extends State<PageReadScreen> {
  String _entity = 'customer';
  final _pages = <ReadPage>[];
  bool _busy = false;
  String? _progress;
  String? _error;

  static const _entities = {
    'customer': 'زبائن وديون',
    'supplier': 'موردون',
    'product': 'مواد وأسعار',
    'vehicle': 'سيارات',
  };

  bool get _anyRead => _pages.any((p) => p.done);

  // ───────────── إضافة الصفحات ─────────────

  Future<void> _addImages(List<Uint8List> raw) async {
    final room = PageReader.maxPages - _pages.length;
    if (room <= 0) {
      setState(() => _error = 'الحد ${PageReader.maxPages} صفحة في المرة.');
      return;
    }
    setState(() {
      _busy = true;
      _error = raw.length > room
          ? 'أُخذت أول $room صفحات فقط (الحد ${PageReader.maxPages}).'
          : null;
    });
    try {
      for (final b in raw.take(room)) {
        final jpg = await compute(PageReader.prepareImage, b);
        _pages.add(ReadPage(jpg));
        if (mounted) setState(() {});
      }
    } on PageReadException catch (e) {
      _error = e.messageAr;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _camera() async {
    final f = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 92,
    );
    if (f == null) return;
    await _addImages([await f.readAsBytes()]);
  }

  Future<void> _gallery() async {
    final fs = await ImagePicker().pickMultiImage(
      maxWidth: 2400,
      maxHeight: 2400,
      imageQuality: 92,
    );
    if (fs.isEmpty) return;
    await _addImages([for (final f in fs) await f.readAsBytes()]);
  }

  Future<void> _file() async {
    final f = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png'],
    );
    if (f == null) return;
    Uint8List bytes;
    try {
      bytes = await f.readAsBytes();
    } catch (_) {
      return;
    }
    if (!f.name.toLowerCase().endsWith('.pdf')) {
      await _addImages([bytes]);
      return;
    }
    setState(() {
      _busy = true;
      _progress = 'تُجهَّز صفحات الملف…';
    });
    final images = <Uint8List>[];
    try {
      final room = PageReader.maxPages - _pages.length;
      var i = 0;
      await for (final page in Printing.raster(bytes, dpi: 160)) {
        if (i++ >= room) break;
        images.add(await page.toPng());
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
          _error = 'تعذّر فتح ملف PDF. إن كان محمياً بكلمة سر فافتحه وصوّره.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _progress = null);
    await _addImages(images);
  }

  // ───────────── القراءة ─────────────

  Future<void> _readAll() async {
    final todo = [
      for (final p in _pages)
        if (!p.done) p,
    ];
    if (todo.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    for (var i = 0; i < todo.length; i++) {
      if (!mounted) return;
      setState(() => _progress = 'تُقرأ الصفحة ${i + 1} من ${todo.length}…');
      try {
        await PageReader.read(_entity, todo[i]);
      } on PageReadException catch (e) {
        todo[i].error = e.messageAr;
        // انتهاء السقف أو انقطاع الشبكة يوقف الباقي.
        if (e.messageAr.contains('اليوم') || e.messageAr.contains('اتصال')) {
          for (final p in todo.skip(i + 1)) {
            p.error = e.messageAr;
          }
          break;
        }
      }
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _progress = null;
      });
    }
  }

  // ───────────── المتابعة ─────────────

  Future<void> _continue() async {
    final unclear = _pages.fold<int>(
      0,
      (a, p) => a + (p.done ? p.unclearLeft : 0),
    );
    if (unclear > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('خلايا غير واضحة'),
          content: Text(
            '$unclear خلية لم تُقرأ بوضوح وما زالت فارغة. تدخل فارغة '
            '(والسطر بلا سعر أو اسم يُرفض في المعاينة). أتتابع؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('أراجعها'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('تابع'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final csv = PageReader.toCsv(_pages);
    final file = ImportIncomingFile(
      Uint8List.fromList(utf8.encode(csv)),
      'دفتر.csv',
    );
    final Widget next = switch (_entity) {
      'product' => ProductImportWizardScreen(initialFile: file),
      'supplier' => PartyImportWizardScreen(
        kind: PartyKind.supplier,
        initialFile: file,
      ),
      'vehicle' => PartyImportWizardScreen(
        kind: PartyKind.vehicle,
        initialFile: file,
      ),
      _ => PartyImportWizardScreen(kind: PartyKind.customer, initialFile: file),
    };
    await Navigator.of(
      context,
    ).pushReplacement(MaterialPageRoute<void>(builder: (_) => next));
  }

  Future<void> _editRow(ReadPage p, int r) async {
    final ctrls = [for (final v in p.rows[r]) TextEditingController(text: v)];
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (c) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: EdgeInsets.only(
            left: AppSpacing.lg,
            right: AppSpacing.lg,
            top: AppSpacing.lg,
            bottom: MediaQuery.of(c).viewInsets.bottom + AppSpacing.lg,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 160,
                  child: _PageImage(bytes: p.image, compact: true),
                ),
                const SizedBox(height: AppSpacing.md),
                for (var c2 = 0; c2 < p.headers.length; c2++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    child: TextField(
                      controller: ctrls[c2],
                      decoration: InputDecoration(
                        labelText: p.headers[c2],
                        helperText: p.unclear.contains((r, c2))
                            ? 'لم تُقرأ بوضوح — اكتبها من الصورة'
                            : null,
                      ),
                    ),
                  ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: const Text('حفظ السطر'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (saved == true) {
      setState(() {
        p.rows[r] = [for (final t in ctrls) t.text.trim()];
      });
    }
    for (final t in ctrls) {
      t.dispose();
    }
  }

  // ───────────── الواجهة ─────────────

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) {
            final sec = OilChangeFormTheme.secondaryText(context);
            final gold = OilChangeFormTheme.goldOf(context);
            final entities = {
              for (final e in _entities.entries)
                if (e.key != 'vehicle' || widget.showVehicles) e.key: e.value,
            };
            final pending = _pages.where((p) => !p.done).length;
            return Scaffold(
              appBar: OilChangeFormTheme.appBar(
                context: context,
                title: 'دفتر أو ورق مكتوب',
                actions: const [],
              ),
              bottomNavigationBar: _anyRead
                  ? SafeArea(
                      child: Padding(
                        padding: const EdgeInsets.all(AppSpacing.md),
                        child: FilledButton.icon(
                          onPressed: _busy ? null : _continue,
                          icon: const Icon(Icons.arrow_back_rounded),
                          label: const Text('متابعة إلى ربط الأعمدة'),
                        ),
                      ),
                    )
                  : null,
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text(
                      'صوّر صفحات الدفتر واضحة ومستقيمة، صفحة في كل صورة. '
                      'تُقرأ ثم تراجع كل سطر بجانب صورته. الرقم غير الواضح '
                      'يبقى فارغاً ولا يُخمَّن، والسطر المشطوب يُستبعد إلا إن أعدته.',
                      style: TextStyle(color: sec, height: 1.45),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    OilChangeRoyalCard.section(
                      context: context,
                      title: 'ماذا في الدفتر؟',
                      icon: Icons.menu_book_rounded,
                      children: [
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: [
                            for (final e in entities.entries)
                              ChoiceChip(
                                label: Text(e.value),
                                selected: _entity == e.key,
                                onSelected: _busy || _anyRead
                                    ? null
                                    : (_) => setState(() => _entity = e.key),
                              ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    OilChangeRoyalCard.section(
                      context: context,
                      title: 'الصفحات (${_pages.length})',
                      icon: Icons.photo_library_rounded,
                      children: [
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: [
                            if (!kIsWeb &&
                                (defaultTargetPlatform ==
                                        TargetPlatform.android ||
                                    defaultTargetPlatform ==
                                        TargetPlatform.iOS))
                              OutlinedButton.icon(
                                onPressed: _busy ? null : _camera,
                                icon: const Icon(Icons.photo_camera_rounded),
                                label: const Text('صوّر صفحة'),
                              ),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _gallery,
                              icon: const Icon(Icons.photo_rounded),
                              label: const Text('من الصور'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : _file,
                              icon: const Icon(Icons.picture_as_pdf_rounded),
                              label: const Text('ملف PDF'),
                            ),
                          ],
                        ),
                        if (pending > 0) ...[
                          const SizedBox(height: AppSpacing.md),
                          FilledButton.icon(
                            onPressed: _busy ? null : _readAll,
                            icon: const Icon(Icons.document_scanner_rounded),
                            label: Text('اقرأ الصفحات ($pending)'),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            'كل صفحة تُحسب مساعدة من 30 في اليوم.',
                            style: TextStyle(color: sec, fontSize: 12),
                          ),
                        ],
                      ],
                    ),
                    if (_progress != null || _error != null) ...[
                      const SizedBox(height: AppSpacing.md),
                      if (_progress != null)
                        Row(
                          children: [
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Text(_progress!),
                          ],
                        ),
                      if (_error != null)
                        Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                    ],
                    for (var i = 0; i < _pages.length; i++) ...[
                      const SizedBox(height: AppSpacing.md),
                      _pageCard(context, i, gold, sec),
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

  Widget _pageCard(BuildContext context, int i, Color gold, Color sec) {
    final p = _pages[i];
    final err = Theme.of(context).colorScheme.error;
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (p.error != null)
          Text(p.error!, style: TextStyle(color: err))
        else if (!p.done)
          Text('لم تُقرأ بعد', style: TextStyle(color: sec))
        else ...[
          Text(
            '${p.rows.length} سطر · ${p.headers.join(' · ')}',
            style: TextStyle(color: sec, fontSize: 12),
          ),
          for (var r = 0; r < p.rows.length; r++)
            _rowTile(context, p, r, gold, sec, err),
        ],
      ],
    );
    return OilChangeRoyalCard.section(
      context: context,
      title: 'صفحة ${i + 1}',
      icon: Icons.description_rounded,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final image = _PageImage(bytes: p.image);
            if (c.maxWidth >= 640) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: c.maxWidth * 0.42, height: 420, child: image),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: rows),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 220, child: image),
                const SizedBox(height: AppSpacing.sm),
                rows,
              ],
            );
          },
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            onPressed: _busy ? null : () => setState(() => _pages.removeAt(i)),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('احذف الصفحة'),
          ),
        ),
      ],
    );
  }

  Widget _rowTile(
    BuildContext context,
    ReadPage p,
    int r,
    Color gold,
    Color sec,
    Color err,
  ) {
    final excluded = p.excluded.contains(r);
    final cells = p.rows[r];
    return InkWell(
      onTap: () => _editRow(p, r),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          children: [
            Checkbox(
              value: !excluded,
              onChanged: (v) => setState(() {
                v == true ? p.excluded.remove(r) : p.excluded.add(r);
              }),
            ),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    for (var c = 0; c < cells.length; c++) ...[
                      if (c > 0)
                        TextSpan(
                          text: ' · ',
                          style: TextStyle(color: sec),
                        ),
                      p.unclear.contains((r, c)) && cells[c].isEmpty
                          ? TextSpan(
                              text: '؟ غير واضح',
                              style: TextStyle(
                                color: err,
                                fontWeight: FontWeight.w800,
                              ),
                            )
                          : TextSpan(
                              text: cells[c].isEmpty ? '—' : cells[c],
                              style: TextStyle(
                                decoration: excluded
                                    ? TextDecoration.lineThrough
                                    : null,
                                color: excluded ? sec : null,
                              ),
                            ),
                    ],
                  ],
                ),
              ),
            ),
            if (p.crossed.contains(r))
              Padding(
                padding: const EdgeInsetsDirectional.only(start: AppSpacing.xs),
                child: Text(
                  'مشطوب',
                  style: TextStyle(color: gold, fontSize: 12),
                ),
              ),
            Icon(Icons.edit_rounded, size: 18, color: sec),
          ],
        ),
      ),
    );
  }
}

/// صورة الصفحة، تُكبَّر بالضغط.
class _PageImage extends StatelessWidget {
  const _PageImage({required this.bytes, this.compact = false});

  final Uint8List bytes;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.black,
              foregroundColor: Colors.white,
            ),
            body: InteractiveViewer(
              maxScale: 6,
              child: Center(child: Image.memory(bytes)),
            ),
          ),
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.memory(
          bytes,
          fit: compact ? BoxFit.cover : BoxFit.contain,
          alignment: Alignment.topCenter,
        ),
      ),
    );
  }
}
