part of 'printing_center_screen.dart';

// ------------------------------------------------------- ملصق الباركود

/// صورة ملصق باركود مرسومة بنقاط الطابعة (للمعاينة والمعرض).
class _BarcodeLabelImage extends StatefulWidget {
  const _BarcodeLabelImage({
    required this.data,
    required this.design,
    this.scale = 3,
    super.key,
  });

  final BarcodeLabelData data;
  final BarcodeLabelDesign design;
  final double scale;

  @override
  State<_BarcodeLabelImage> createState() => _BarcodeLabelImageState();
}

class _BarcodeLabelImageState extends State<_BarcodeLabelImage> {
  ui.Image? _img;
  Object? _key;

  @override
  void initState() {
    super.initState();
    _render();
  }

  @override
  void didUpdateWidget(_BarcodeLabelImage old) {
    super.didUpdateWidget(old);
    _render();
  }

  Future<void> _render() async {
    final key = (
      widget.design,
      widget.scale,
      widget.data.storeName,
      widget.data.logoBytes?.length,
    );
    if (key == _key) return;
    _key = key;
    final r = await BarcodeLabelRenderer.render(
      widget.data,
      widget.design,
      scale: widget.scale,
    );
    if (!mounted || key != _key) {
      r.dispose();
      return;
    }
    setState(() {
      _img?.dispose();
      _img = r.image;
    });
  }

  @override
  void dispose() {
    _img?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.design;
    return AspectRatio(
      aspectRatio: d.widthMm / d.heightMm,
      child: ColoredBox(
        color: Colors.white,
        child: _img == null
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
            : RawImage(
                image: _img,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.medium,
              ),
      ),
    );
  }
}

/// المعاينة: صف واحد من اللفّة كما سيُطبع.
class _BarcodePreview extends StatelessWidget {
  const _BarcodePreview({
    required this.data,
    required this.design,
    required this.paper,
    required this.onShare,
  });

  final BarcodeLabelData data;
  final BarcodeLabelDesign design;
  final BarcodeLabelPaper paper;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final placed = design.onPaper(paper);
    Widget one(int i) => DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: _BarcodeLabelImage(
          key: ValueKey('barcode-preview-$i'),
          data: data,
          design: placed,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          icon: Icons.visibility_outlined,
          title: 'معاينة ملصق الباركود',
          subtitle:
              'هذا ما تطبعه طابعة الملصقات بالضبط: ${paper.label} بالأسود'
              '${paper.perRow > 1 ? '، ${paper.perRow} في الصف' : ''}.',
        ),
        const SizedBox(height: 14),
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: paper.perRow > 1 ? 420 : 340,
            ),
            child: Row(
              children: [
                for (var i = 0; i < paper.perRow; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(child: one(i)),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'المنتج في المعاينة تجريبي. عند الطباعة يأخذ كل منتج اسمه وسعره وباركوده.',
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const ValueKey('barcode-share-pdf'),
          onPressed: onShare,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('مشاركة الملصق PDF بمقاسه الحقيقي'),
        ),
      ],
    );
  }
}

/// ورق الملصقات في طابعة هذا الجهاز: المقاس وعدد الملصقات في الصف.
class _BarcodePaperCard extends StatelessWidget {
  const _BarcodePaperCard({required this.paper, required this.onChanged});

  final BarcodeLabelPaper paper;
  final ValueChanged<BarcodeLabelPaper> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final custom = !paper.isPreset;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionHeader(
              icon: Icons.straighten,
              title: 'ورق ملصقات الباركود',
              subtitle:
                  'مقاس الملصق كما هو مكتوب على اللفّة (العرض × الارتفاع). '
                  'يُحفظ لهذا الجهاز.',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (w, h) in BarcodeLabelPaper.presets)
                  ChoiceChip(
                    key: ValueKey('barcode-size-${w.toInt()}x${h.toInt()}'),
                    label: Text(
                      '${w.toInt()} × ${h.toInt()}',
                      textDirection: TextDirection.ltr,
                    ),
                    selected: paper.widthMm == w && paper.heightMm == h,
                    onSelected: (_) =>
                        onChanged(paper.copyWith(widthMm: w, heightMm: h)),
                  ),
                ChoiceChip(
                  key: const ValueKey('barcode-size-custom'),
                  label: const Text('مقاس آخر'),
                  selected: custom,
                  onSelected: (_) => onChanged(
                    paper.copyWith(widthMm: paper.widthMm + 0.5),
                  ),
                ),
              ],
            ),
            if (custom) ...[
              const SizedBox(height: 8),
              _MmStepper(
                key: const ValueKey('barcode-width'),
                label: 'العرض',
                value: paper.widthMm,
                min: BarcodeLabelPaper.minMm,
                max: BarcodeLabelPaper.maxMm,
                onChanged: (v) => onChanged(paper.copyWith(widthMm: v)),
              ),
              _MmStepper(
                key: const ValueKey('barcode-height'),
                label: 'الارتفاع',
                value: paper.heightMm,
                min: BarcodeLabelPaper.minMm,
                max: BarcodeLabelPaper.maxMm,
                onChanged: (v) => onChanged(paper.copyWith(heightMm: v)),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                const Expanded(child: Text('عدد الملصقات في الصف')),
                SegmentedButton<int>(
                  key: const ValueKey('barcode-per-row'),
                  segments: const [
                    ButtonSegment(value: 1, label: Text('1')),
                    ButtonSegment(value: 2, label: Text('2')),
                    ButtonSegment(value: 3, label: Text('3')),
                  ],
                  selected: {paper.perRow},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) =>
                      onChanged(paper.copyWith(perRow: s.first)),
                ),
              ],
            ),
            if (paper.perRow > 1)
              _MmStepper(
                key: const ValueKey('barcode-column-gap'),
                label: 'الفراغ بين عمودين',
                value: paper.columnGapMm,
                min: 0,
                max: BarcodeLabelPaper.maxColumnGapMm,
                onChanged: (v) => onChanged(paper.copyWith(columnGapMm: v)),
              ),
            const SizedBox(height: 4),
            Text(
              paper.perRow > 1
                  ? 'عرض الصف كله ${_StickerSetup._n(paper.rowWidthMm)} مم. '
                        'إن خرج الملصق الثاني منزاحاً عدّل الفراغ بين عمودين.'
                  : 'إن كانت لفّتك فيها ملصقان أو ثلاثة جنباً إلى جنب اختر العدد.',
              style: hint,
            ),
          ],
        ),
      ),
    );
  }
}

/// تصميم ملصق الباركود وما يظهر عليه (للمحل كله).
class _BarcodeDesignCard extends StatelessWidget {
  const _BarcodeDesignCard({
    required this.data,
    required this.design,
    required this.paper,
    required this.onChanged,
  });

  final BarcodeLabelData data;
  final BarcodeLabelDesign design;
  final BarcodeLabelPaper paper;
  final ValueChanged<BarcodeLabelDesign> onChanged;

  @override
  Widget build(BuildContext context) {
    final d = design;
    Widget toggle(String key, String label, bool v, BarcodeLabelDesign next) =>
        SwitchListTile(
          key: ValueKey('barcode-show-$key'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(label),
          value: v,
          onChanged: (_) => onChanged(next),
        );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionHeader(
              icon: Icons.auto_awesome_mosaic_outlined,
              title: 'تصميم ملصق الباركود',
              subtitle: 'يتكيّف كل تصميم وحده مع مقاس الملصق. يُحفظ للمحل كله.',
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, c) {
                final cols = c.maxWidth >= 520 ? 4 : 2;
                final w = (c.maxWidth - (cols - 1) * 10) / cols;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final s in BarcodeLabelStyle.values)
                      SizedBox(
                        width: w,
                        child: _StickerTile(
                          key: ValueKey('barcode-style-${s.name}'),
                          label: s.label,
                          selected: s == d.style,
                          onTap: () => onChanged(d.copyWith(style: s)),
                          child: _BarcodeLabelImage(
                            data: data,
                            design: d.copyWith(style: s).onPaper(paper),
                            scale: 1.5,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            Text(
              d.style.hint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Divider(height: 24),
            toggle('logo', 'شعار المحل', d.showLogo,
                d.copyWith(showLogo: !d.showLogo)),
            toggle('store', 'اسم المحل', d.showStore,
                d.copyWith(showStore: !d.showStore)),
            toggle('name', 'اسم المنتج', d.showName,
                d.copyWith(showName: !d.showName)),
            toggle('spec', 'اللزوجة أو الحجم', d.showSpec,
                d.copyWith(showSpec: !d.showSpec)),
            toggle('price', 'السعر', d.showPrice,
                d.copyWith(showPrice: !d.showPrice)),
          ],
        ),
      ),
    );
  }
}
