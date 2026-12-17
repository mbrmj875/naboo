part of 'printing_center_screen.dart';

// ------------------------------------------------------- ملصق السيارة

/// ما تعرضه شاشة الطباعة: الإيصال، أو ملصق السيارة، أو ملصق الباركود.
enum _PrintingMode { receipt, sticker, barcode }

class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({
    required this.mode,
    required this.onChanged,
    required this.hasSticker,
  });

  final _PrintingMode mode;
  final ValueChanged<_PrintingMode> onChanged;

  /// ملصق السيارة لبطاقة غيار الزيت فقط.
  final bool hasSticker;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<_PrintingMode>(
      key: const ValueKey('printing-mode'),
      segments: [
        const ButtonSegment(
          value: _PrintingMode.receipt,
          icon: Icon(Icons.receipt_long_outlined),
          label: Text('الإيصال'),
        ),
        if (hasSticker)
          const ButtonSegment(
            value: _PrintingMode.sticker,
            icon: Icon(Icons.qr_code_2),
            label: Text('ملصق السيارة'),
          ),
        const ButtonSegment(
          value: _PrintingMode.barcode,
          icon: Icon(Icons.barcode_reader),
          label: Text('ملصق الباركود'),
        ),
      ],
      selected: {mode},
      showSelectedIcon: false,
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

/// صورة الملصق مرسومة (للمعاينة والمعرض). تُبقي الصورة السابقة حتى تجهز
/// الجديدة فلا ترمش.
class _StickerImage extends StatefulWidget {
  const _StickerImage({
    required this.data,
    required this.design,
    required this.monochrome,
    this.scale = 3,
    super.key,
  });

  final CarStickerData data;
  final CarStickerDesign design;
  final bool monochrome;
  final double scale;

  @override
  State<_StickerImage> createState() => _StickerImageState();
}

class _StickerImageState extends State<_StickerImage> {
  ui.Image? _img;
  Object? _key;

  @override
  void initState() {
    super.initState();
    _render();
  }

  @override
  void didUpdateWidget(_StickerImage old) {
    super.didUpdateWidget(old);
    _render();
  }

  Future<void> _render() async {
    final key = (
      jsonEncode(widget.design.toJson()),
      widget.monochrome,
      widget.scale,
      widget.data.storeName,
      widget.data.plate,
      widget.data.logoBytes?.length,
    );
    if (key == _key) return;
    _key = key;
    final r = await CarStickerRenderer.render(
      widget.data,
      widget.design,
      scale: widget.scale,
      monochrome: widget.monochrome,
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
    final s = widget.design.dims;
    return AspectRatio(
      aspectRatio: s.widthMm / s.heightMm,
      child: _img == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : RawImage(
              image: _img,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
            ),
    );
  }
}

/// المعاينة: الملصق كما سيُطبع، في إطار يشبه ورقة الملصق.
class _StickerPreview extends StatelessWidget {
  const _StickerPreview({
    required this.data,
    required this.design,
    required this.monochrome,
    required this.onShare,
  });

  final CarStickerData data;
  final CarStickerDesign design;
  final bool monochrome;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = design.dims;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          icon: Icons.visibility_outlined,
          title: 'معاينة الملصق',
          subtitle: monochrome
              ? 'هذا ما ستطبعه طابعة الملصقات بالضبط: ${s.label} بالأسود.'
              : 'الملصق بمقاس ${s.label}. على الطابعة الحرارية يُطبع بالأسود.',
        ),
        const SizedBox(height: 14),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: _StickerImage(
                  key: const ValueKey('sticker-preview'),
                  data: data,
                  design: design,
                  monochrome: monochrome,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'الرمز في المعاينة تجريبي. عند الحفظ يأخذ كل سيارة رمزها الخاص.',
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const ValueKey('sticker-share-pdf'),
          onPressed: onShare,
          icon: const Icon(Icons.picture_as_pdf_outlined),
          label: const Text('مشاركة الملصق PDF بمقاسه الحقيقي'),
        ),
        if (data.storeName.trim().isEmpty) ...[
          const SizedBox(height: 10),
          Text(
            'اسم المحل فارغ. أضفه من الإعدادات ← «بيانات المتجر».',
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.error),
          ),
        ],
      ],
    );
  }
}

/// طابعة الملصقات: النوع واللغة والعنوان وطباعة تجربة.
class _LabelPrinterCard extends StatefulWidget {
  const _LabelPrinterCard({
    required this.conn,
    required this.testing,
    required this.onChanged,
    required this.onTest,
    required this.dims,
    this.onCalibrate,
  });

  final LabelPrinterConnection conn;
  final bool testing;
  final ValueChanged<LabelPrinterConnection> onChanged;
  final VoidCallback? onTest;

  /// مقاس الملصق في التصميم (لسطر «على اللفّة»).
  final StickerDims dims;

  /// «اطبع ملصق قياس».
  final VoidCallback? onCalibrate;

  @override
  State<_LabelPrinterCard> createState() => _LabelPrinterCardState();
}

class _LabelPrinterCardState extends State<_LabelPrinterCard> {
  late final _host = TextEditingController(text: widget.conn.lanHost);
  late final _port = TextEditingController(text: '${widget.conn.lanPort}');
  bool _scanning = false;

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  void _saveLan() {
    widget.onChanged(
      widget.conn.copyWith(
        lanHost: _host.text.trim(),
        lanPort: int.tryParse(_port.text.trim()) ?? 9100,
      ),
    );
  }

  Future<void> _pickBluetooth() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _scanning = true);
    final problem = await BluetoothTransport.checkReady();
    final list = problem == null
        ? await BluetoothTransport.paired()
        : const <BtPrinter>[];
    if (!mounted) return;
    setState(() => _scanning = false);
    if (problem != null) {
      messenger.showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    final picked = await showModalBottomSheet<BtPrinter>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const ListTile(
                title: Text(
                  'الطابعات المقترنة',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  'اقترن بطابعة الملصقات أولاً من إعدادات البلوتوث في الهاتف '
                  '(الرمز غالباً 0000 أو 1234).',
                ),
              ),
              if (list.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'لا توجد أجهزة مقترنة.',
                    textAlign: TextAlign.center,
                  ),
                ),
              for (final d in list)
                ListTile(
                  leading: const Icon(Icons.qr_code_2),
                  title: Text(d.name.isEmpty ? 'بلا اسم' : d.name),
                  subtitle: Text(
                    d.address,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.end,
                  ),
                  selected: d.address == widget.conn.btAddress,
                  onTap: () => Navigator.of(ctx).pop(d),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null) {
      widget.onChanged(
        widget.conn.copyWith(btAddress: picked.address, btName: picked.name),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = widget.conn;
    final ok = c.isConfigured;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final types = [
      for (final t in PrinterType.values)
        if (t != PrinterType.bluetooth || BluetoothTransport.supported) t,
    ];
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  ok ? Icons.qr_code_2 : Icons.print_disabled_outlined,
                  color: ok ? cs.primary : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'طابعة الملصقات',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        c.summary,
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'مستقلة عن طابعة الوصل. بلا طابعة ملصقات لا يُطبع ملصق، '
              'ويبقى الوصل كما هو.',
              style: hint,
            ),
            const SizedBox(height: 14),
            _Pair([
              _Drop<PrinterType>(
                key: const ValueKey('label-printer-type'),
                label: 'نوع الاتصال',
                value: types.contains(c.type) ? c.type : PrinterType.none,
                values: types,
                text: (t) => switch (t) {
                  PrinterType.none => 'لا توجد طابعة ملصقات',
                  PrinterType.bluetooth => 'بلوتوث',
                  PrinterType.lan => 'شبكة: Wi-Fi أو كابل شبكة',
                  PrinterType.system => 'طابعة الحاسوب (كابل USB بتعريفها)',
                },
                onChanged: (t) => widget.onChanged(c.copyWith(type: t)),
              ),
              if (c.isDirect)
                _Drop<PrinterLanguage>(
                  key: const ValueKey('label-printer-language'),
                  label: 'لغة الطابعة',
                  value: c.language,
                  values: PrinterLanguage.values,
                  text: (l) => l.label,
                  onChanged: (l) => widget.onChanged(c.copyWith(language: l)),
                ),
            ]),
            if (c.isDirect) ...[
              const SizedBox(height: 6),
              Text(
                '${c.language.hint}. لا تعرف لغتها؟ ابدأ بـ TSPL واطبع تجربة؛ '
                'إن لم يخرج الملصق أو خرج رموزاً غريبة جرّب ESC/POS ثم ZPL.',
                style: hint,
              ),
            ],
            if (c.type == PrinterType.bluetooth) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('label-printer-bt'),
                onPressed: _scanning ? null : _pickBluetooth,
                icon: _scanning
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bluetooth_searching),
                label: Text(
                  c.btAddress.isEmpty
                      ? 'اختر طابعة الملصقات'
                      : 'تغيير الطابعة (${c.btName.isEmpty ? c.btAddress : c.btName})',
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'بلوتوث العادي (Classic). الطابعات التي تعمل بتطبيقها الخاص '
                'فقط (مثل Niimbot وPhomemo) لا ترتبط.',
                style: hint,
              ),
            ],
            if (c.type == PrinterType.lan) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      key: const ValueKey('label-printer-host'),
                      controller: _host,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: 'عنوان الطابعة (IP)',
                        hintText: '192.168.1.101',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => _saveLan(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('label-printer-port'),
                      controller: _port,
                      textDirection: TextDirection.ltr,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'المنفذ',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => _saveLan(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'اطبع ورقة الإعداد من الطابعة (اضغط زر التغذية عند تشغيلها) '
                'لمعرفة عنوانها. المنفذ غالباً 9100.',
                style: hint,
              ),
            ],
            if (c.type == PrinterType.system) ...[
              const SizedBox(height: 8),
              Text(
                'للطابعة الموصولة بكابل USB في الحاسوب بعد تثبيت تعريفها. '
                'يُرسل الملصق PDF بمقاسه، واختر مقاس الورق نفسه في نافذة الطباعة.',
                style: hint,
              ),
            ],
            if (c.type != PrinterType.none) ...[
              const SizedBox(height: 16),
              _StickerSetup(
                conn: c,
                dims: widget.dims,
                onChanged: widget.onChanged,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('label-printer-calibrate'),
                onPressed: widget.testing ? null : widget.onCalibrate,
                icon: const Icon(Icons.straighten_rounded),
                label: const Text('اطبع ملصق قياس'),
              ),
              const SizedBox(height: 4),
              Text(
                'يطبع إطاراً وسهماً «أعلى» بمقاس الملصق، ثم يسألك كيف خرج '
                'ويضبط الاتجاه بنفسه.',
                style: hint,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('label-printer-test'),
                onPressed: widget.testing ? null : widget.onTest,
                icon: widget.testing
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.print_outlined),
                label: const Text('طباعة ملصق تجريبي'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// ضبط الملصق داخل الطابعة: الاتجاه، ونوع الورق، والفراغ، والإزاحة، وعرض
/// رأس طابعة الوصل (docs/specs/sticker_orientation_plan_ar.md).
class _StickerSetup extends StatelessWidget {
  const _StickerSetup({
    required this.conn,
    required this.dims,
    required this.onChanged,
  });

  final LabelPrinterConnection conn;
  final StickerDims dims;
  final ValueChanged<LabelPrinterConnection> onChanged;

  static String _n(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = conn;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final (across, along) = c.physicalFor(dims);
    final continuous = c.continuousFor(dims);
    final escpos = c.isDirect && c.language == PrinterLanguage.escpos;
    final head = c.headMm;
    final tooWide = escpos && head > 0 && across > head;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'ضبط الملصق في الطابعة',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'على اللفّة: ${_n(across)} مم عبر الطابعة × ${_n(along)} مم '
            'باتجاه خروج الورق.',
            key: const ValueKey('label-physical'),
            style: hint,
          ),
          if (tooWide) ...[
            const SizedBox(height: 4),
            Text(
              'الملصق أعرض من رأس الطابعة ($head مم): سيُصغَّر ليتسع. '
              'إن كان الملصق في اللفّة بالطول، دوّره 90°.',
              style: hint?.copyWith(color: cs.error),
            ),
          ],
          const SizedBox(height: 12),
          _Pair([
            _Drop<int>(
              key: ValueKey('label-turns-${c.turns}'),
              label: 'اتجاه الملصق',
              value: c.turns,
              values: StickerTurns.labels.keys.toList(),
              text: (t) => StickerTurns.labels[t]!,
              onChanged: (t) => onChanged(c.copyWith(turns: t)),
            ),
            if (c.type != PrinterType.system)
              _Drop<LabelMedia>(
                key: ValueKey('label-media-${c.media.name}'),
                label: 'نوع الورق',
                value: c.media,
                values: LabelMedia.values,
                text: (m) => m.label,
                onChanged: (m) => onChanged(c.copyWith(media: m)),
              ),
          ]),
          if (c.type != PrinterType.system) ...[
            const SizedBox(height: 4),
            Text(c.media.hint, style: hint),
          ],
          if (escpos) ...[
            const SizedBox(height: 12),
            _Drop<int>(
              key: ValueKey('label-head-$head'),
              label: 'عرض رأس طابعة الوصل',
              value: head,
              values: LabelPrinterConnection.headOptions.keys.toList(),
              text: (h) => LabelPrinterConnection.headOptions[h]!,
              onChanged: (h) => onChanged(c.copyWith(headMm: h)),
            ),
          ],
          if (c.type != PrinterType.system) ...[
            const SizedBox(height: 8),
            if (!continuous)
              _MmStepper(
                key: const ValueKey('label-gap'),
                label: 'الفراغ بين ملصقين',
                value: c.gapMm,
                min: 0,
                max: LabelPrinterConnection.maxGapMm,
                onChanged: (v) => onChanged(c.copyWith(gapMm: v)),
              ),
            _MmStepper(
              key: const ValueKey('label-shift-y'),
              label: 'تحريك الرسم للأسفل',
              value: c.shiftYMm,
              min: -LabelPrinterConnection.maxShiftMm,
              max: LabelPrinterConnection.maxShiftMm,
              onChanged: (v) => onChanged(c.copyWith(shiftYMm: v)),
            ),
            _MmStepper(
              key: const ValueKey('label-shift-x'),
              label: 'تحريك الرسم لليمين',
              value: c.shiftXMm,
              min: -LabelPrinterConnection.maxShiftMm,
              max: LabelPrinterConnection.maxShiftMm,
              onChanged: (v) => onChanged(c.copyWith(shiftXMm: v)),
            ),
          ],
        ],
      ),
    );
  }
}

/// رقم بالمم بزري − و+ (خطوة 0.5).
class _MmStepper extends StatelessWidget {
  const _MmStepper({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    super.key,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final v = _StickerSetup._n(value);
    return Row(
      children: [
        Expanded(child: Text(label)),
        IconButton(
          tooltip: 'أقل',
          onPressed: value - 0.5 < min - 1e-9
              ? null
              : () => onChanged(value - 0.5),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(
          width: 64,
          child: Text(
            '$v مم',
            textAlign: TextAlign.center,
            textDirection: TextDirection.rtl,
          ),
        ),
        IconButton(
          tooltip: 'أكثر',
          onPressed: value + 0.5 > max + 1e-9
              ? null
              : () => onChanged(value + 0.5),
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }
}

/// معرض الملصق: 25 قالباً جاهزاً في أربع مجموعات، والترتيب الحر، والسطر
/// الذي يكتبه المحل أسفل الملصق.
class _StickerGalleryCard extends StatefulWidget {
  const _StickerGalleryCard({
    required this.data,
    required this.design,
    required this.monochrome,
    required this.onPick,
  });

  final CarStickerData data;
  final CarStickerDesign design;
  final bool monochrome;
  final ValueChanged<CarStickerDesign> onPick;

  @override
  State<_StickerGalleryCard> createState() => _StickerGalleryCardState();
}

class _StickerGalleryCardState extends State<_StickerGalleryCard> {
  /// المجموعة المعروضة (مجموعة المختار)؛ `null` = الترتيب الحر.
  late StickerGroup? _group = widget.design.template?.group;
  late final _caption = TextEditingController(text: widget.design.caption);

  @override
  void didUpdateWidget(_StickerGalleryCard old) {
    super.didUpdateWidget(old);
    final c = widget.design.caption;
    if (c != _caption.text && c != old.design.caption) _caption.text = c;
  }

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.design;
    final cs = Theme.of(context).colorScheme;
    final t = d.template;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    Widget tile({
      required Key key,
      required String label,
      required bool selected,
      required CarStickerDesign shown,
    }) => _StickerTile(
      key: key,
      label: label,
      selected: selected,
      onTap: () => widget.onPick(shown),
      child: _StickerImage(
        data: widget.data,
        design: shown,
        monochrome: widget.monochrome,
        scale: 1.5,
      ),
    );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: _Fold(
          key: const ValueKey('sticker-fold-gallery'),
          icon: Icons.auto_awesome_mosaic_outlined,
          title: 'تصاميم الملصق',
          summary: t == null
              ? 'ترتيب حر: ${d.layout.label}'
              : '${t.number}. ${t.label} (${t.group.label})',
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final g in [...StickerGroup.values, null])
                  ChoiceChip(
                    key: ValueKey('sticker-group-${g?.name ?? 'free'}'),
                    label: Text(g?.label ?? 'ترتيب حر'),
                    selected: _group == g,
                    onSelected: (_) => setState(() => _group = g),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, c) {
                final cols = c.maxWidth >= 700
                    ? 3
                    : c.maxWidth >= 380
                    ? 2
                    : 1;
                final w = (c.maxWidth - (cols - 1) * 10) / cols;
                final g = _group;
                return Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (g == null)
                      for (final l in StickerLayout.values)
                        SizedBox(
                          width: w,
                          child: tile(
                            key: ValueKey('sticker-layout-${l.name}'),
                            label: l.label,
                            selected: t == null && l == d.layout,
                            shown: d.copyWith(layout: l, clearTemplate: true),
                          ),
                        )
                    else
                      for (final x in StickerTemplate.values)
                        if (x.group == g)
                          SizedBox(
                            width: w,
                            child: tile(
                              key: ValueKey('sticker-template-${x.name}'),
                              label: '${x.number}. ${x.label}',
                              selected: x == t,
                              shown: d.copyWith(template: x),
                            ),
                          ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('sticker-gallery-caption'),
              controller: _caption,
              maxLength: CarStickerDesign.maxCaption,
              decoration: const InputDecoration(
                labelText: 'السطر أسفل الملصق',
                hintText: CarStickerDesign.defaultCaption,
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) =>
                  widget.onPick(d.copyWith(caption: v, showCaption: true)),
            ),
            Text(
              _group == null
                  ? 'الترتيب الحر تختار له الألوان والخط من «تصميم الملصق».'
                  : 'كل تصميم يحمل شعار نابو، وشعار محلك داخل الرمز، '
                        'ويتكيّف وحده مع مقاس الملصق المختار. '
                        'على الطابعة الحرارية يُطبع بالأسود.',
              style: hint,
            ),
          ],
        ),
      ),
    );
  }
}

class _StickerTile extends StatelessWidget {
  const _StickerTile({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.child,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: selected ? cs.primaryContainer : cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? cs.primary : cs.outlineVariant,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRRect(borderRadius: BorderRadius.circular(6), child: child),
              const SizedBox(height: 6),
              Row(
                children: [
                  if (selected) ...[
                    Icon(
                      Icons.check_circle,
                      size: 18,
                      color: cs.onPrimaryContainer,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 2,
                      style: TextStyle(
                        color: selected ? cs.onPrimaryContainer : cs.onSurface,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// تصميم الملصق: المقاس، وما يظهر عليه، والخط، والألوان، وشكل الرمز.
class _StickerStyleCard extends StatefulWidget {
  const _StickerStyleCard({
    required this.design,
    required this.monochrome,
    required this.logoBytes,
    required this.onChanged,
  });

  final CarStickerDesign design;
  final bool monochrome;
  final Uint8List? logoBytes;
  final ValueChanged<CarStickerDesign> onChanged;

  @override
  State<_StickerStyleCard> createState() => _StickerStyleCardState();
}

class _StickerStyleCardState extends State<_StickerStyleCard> {
  late final _caption = TextEditingController(text: widget.design.caption);
  late final _cw = TextEditingController(
    text: StickerDims(widget.design.customWidthMm, 1).label.split(' ').first,
  );
  late final _ch = TextEditingController(
    text: StickerDims(widget.design.customHeightMm, 1).label.split(' ').first,
  );

  void _custom() {
    final w = double.tryParse(_cw.text.trim());
    final h = double.tryParse(_ch.text.trim());
    if (w == null || h == null) return;
    widget.onChanged(
      widget.design.copyWith(customWidthMm: w, customHeightMm: h),
    );
  }

  @override
  void didUpdateWidget(_StickerStyleCard old) {
    super.didUpdateWidget(old);
    if (widget.design.caption != _caption.text &&
        widget.design.caption != old.design.caption) {
      _caption.text = widget.design.caption;
    }
  }

  @override
  void dispose() {
    _caption.dispose();
    _cw.dispose();
    _ch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.design;
    final on = widget.onChanged;
    final free = d.template == null;
    final cs = Theme.of(context).colorScheme;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    final shown = [
      if (d.showLogo) 'الشعار',
      if (d.showStoreName) 'اسم المحل',
      if (d.showPlate) 'اللوحة',
      if (d.showCaption) 'سطر الدعوة',
    ];
    Widget color(ReceiptColorSlot slot) => _ColorTile(
      slot: slot,
      palette: d.palette,
      onChanged: (v) => on(d.copyWith(palette: d.palette.withSlot(slot, v))),
    );
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionHeader(
              icon: Icons.brush_outlined,
              title: 'تصميم الملصق',
              subtitle: 'مشترك لكل أجهزة المحل. الطابعة خاصة بهذا الجهاز.',
            ),
            _Fold(
              key: const ValueKey('sticker-fold-size'),
              icon: Icons.straighten,
              title: 'المقاس',
              summary: d.size == StickerSize.custom
                  ? '${d.dims.label} · مقاس آخر'
                  : '${d.size.label} · ${d.size.hint}',
              children: [
                _Drop<StickerSize>(
                  key: const ValueKey('sticker-size'),
                  label: 'مقاس الملصق',
                  value: d.size,
                  values: StickerSize.values,
                  text: (s) => '${s.label} — ${s.hint}',
                  onChanged: (s) => on(d.copyWith(size: s)),
                ),
                if (d.size == StickerSize.custom) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      for (final (key, label, ctl) in [
                        ('sticker-custom-w', 'العرض (مم)', _cw),
                        ('sticker-custom-h', 'الارتفاع (مم)', _ch),
                      ]) ...[
                        Expanded(
                          child: TextField(
                            key: ValueKey(key),
                            controller: ctl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            textDirection: TextDirection.ltr,
                            decoration: InputDecoration(
                              labelText: label,
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => _custom(),
                          ),
                        ),
                        if (key == 'sticker-custom-w')
                          const SizedBox(width: 10),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'من ${StickerDims.minMm.toInt()} إلى '
                    '${StickerDims.maxWidthMm.toInt()} مم عرضاً، وإلى '
                    '${StickerDims.maxHeightMm.toInt()} مم ارتفاعاً. '
                    'تجده مكتوباً على علبة لفافة الملصقات.',
                    style: hint,
                  ),
                ],
                Text(
                  'اختر مقاس لفافة الملصقات التي في الطابعة نفسه. '
                  'التصميم يتكيّف وحده: المربع والطولي يضعان الرمز في الأعلى.',
                  style: hint,
                ),
              ],
            ),
            _Fold(
              key: const ValueKey('sticker-fold-content'),
              icon: Icons.checklist,
              title: 'ما يظهر على الملصق',
              summary: shown.isEmpty ? 'الرمز وحده' : shown.join('، '),
              children: [
                SwitchListTile(
                  key: const ValueKey('sticker-show-logo'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('شعار المحل'),
                  subtitle: widget.logoBytes == null
                      ? const Text('أضف الشعار من «بيانات المتجر» أولاً.')
                      : null,
                  value: d.showLogo,
                  onChanged: (v) => on(d.copyWith(showLogo: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('sticker-show-store'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('اسم المحل'),
                  value: d.showStoreName,
                  onChanged: (v) => on(d.copyWith(showStoreName: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('sticker-show-plate'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('رقم اللوحة'),
                  subtitle: const Text('يُعرف به الملصق لأي سيارة هو.'),
                  value: d.showPlate,
                  onChanged: (v) => on(d.copyWith(showPlate: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('sticker-show-caption'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('سطر الدعوة'),
                  value: d.showCaption,
                  onChanged: (v) => on(d.copyWith(showCaption: v)),
                ),
                if (d.showCaption)
                  TextField(
                    key: const ValueKey('sticker-caption'),
                    controller: _caption,
                    maxLength: CarStickerDesign.maxCaption,
                    decoration: const InputDecoration(
                      labelText: 'نص سطر الدعوة',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => on(d.copyWith(caption: v)),
                  ),
                Text(
                  'لا يُطبع كيلومتر الغيار القادم على الملصق لأنه يتغيّر كل '
                  'زيارة؛ يراه الزبون محدّثاً حين يمسح الرمز.',
                  style: hint,
                ),
              ],
            ),
            if (!free)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'الخط والألوان وشكل الرمز جزء من التصميم المختار. '
                  'لتغييرها اختر «ترتيب حر» من «تصاميم الملصق».',
                  style: hint,
                ),
              ),
            if (free)
              _Fold(
                key: const ValueKey('sticker-fold-font'),
                icon: Icons.text_fields,
                title: 'الخط',
                summary: '${d.font.label} · ${d.textSize.label}',
                children: [
                  _Pair([
                    _Drop<ReceiptFont>(
                      key: const ValueKey('sticker-font'),
                      label: 'الخط',
                      value: d.font,
                      values: ReceiptFont.values,
                      text: (f) => f.label,
                      itemStyle: (f) => TextStyle(fontFamily: f.family),
                      onChanged: (f) => on(d.copyWith(font: f)),
                    ),
                    _Drop<ReceiptTextSize>(
                      key: const ValueKey('sticker-text-size'),
                      label: 'حجم الكتابة',
                      value: d.textSize,
                      values: ReceiptTextSize.values,
                      text: (s) => s.label,
                      onChanged: (s) => on(d.copyWith(textSize: s)),
                    ),
                  ]),
                  Text(
                    'الكتابة تصغر وحدها إن لم تتسع، ولا تُقطع.',
                    style: hint,
                  ),
                ],
              ),
            if (free)
              _Fold(
                key: const ValueKey('sticker-fold-colors'),
                icon: Icons.palette_outlined,
                title: 'الألوان',
                summary: widget.monochrome
                    ? 'طابعتك حرارية: يُطبع بالأسود، والألوان للـ PDF'
                    : 'للـ PDF والمشاركة والطابعات الملوّنة',
                children: [
                  color(ReceiptColorSlot.accent),
                  color(ReceiptColorSlot.ink),
                  color(ReceiptColorSlot.paper),
                  if (d.layout == StickerLayout.banner)
                    color(ReceiptColorSlot.onAccent),
                ],
              ),
            if (free)
              _Fold(
                key: const ValueKey('sticker-fold-qr'),
                icon: Icons.qr_code_2,
                title: 'رمز QR',
                summary: '${d.qrStyle.label}${d.qrLogo ? ' · بالشعار' : ''}',
                children: [
                  _Drop<ReceiptQrStyle>(
                    key: const ValueKey('sticker-qr-style'),
                    label: 'شكل الرمز',
                    value: d.qrStyle,
                    values: ReceiptQrStyle.values,
                    text: (v) => v.label,
                    leading: (v) => _QrThumb(
                      design: d.copyWith(qrStyle: v, qrLogo: false).qrDesign,
                      monochrome: widget.monochrome,
                    ),
                    onChanged: (v) => on(d.copyWith(qrStyle: v)),
                  ),
                  SwitchListTile(
                    key: const ValueKey('sticker-qr-logo'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('شعار المحل داخل الرمز'),
                    subtitle: Text(
                      widget.logoBytes == null
                          ? 'أضف شعار المحل من «بيانات المتجر» أولاً.'
                          : 'يبقى الرمز مقروءاً: يُرفع تصحيح الأخطاء تلقائياً.',
                    ),
                    value: d.qrLogo,
                    onChanged: (v) => on(d.copyWith(qrLogo: v)),
                  ),
                  _ColorTile(
                    slot: ReceiptColorSlot.qr,
                    palette: d.palette,
                    onChanged: (v) => on(
                      d.copyWith(
                        palette: d.palette.withSlot(ReceiptColorSlot.qr, v),
                      ),
                    ),
                  ),
                  if (d.qrContrast < 3)
                    Text(
                      'لون الرمز قريب من لون الخلفية؛ قد لا تقرؤه الكاميرا. '
                      'اختر لوناً أغمق للرمز أو أفتح للخلفية.',
                      style: TextStyle(color: cs.error),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// مفتاح «سجل السيارة برمز QR»: طباعة الملصق بعد البيع (مشترك لكل الأجهزة).
class _CarRecordCard extends StatelessWidget {
  const _CarRecordCard({
    required this.record,
    required this.printerReady,
    required this.onChanged,
  });

  final CarRecordSettings record;
  final bool printerReady;
  final ValueChanged<CarRecordSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hint = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionHeader(
              icon: Icons.qr_code_2_rounded,
              title: 'سجل السيارة برمز QR',
              subtitle:
                  'ملصق على السيارة يفتح للزبون سجل غياراته وموعد الغيار القادم.',
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('تشغيل الميزة'),
              subtitle: const Text(
                'بعد بيع بطاقة غيار يُطبع الملصق أو يُسأل عنه.',
              ),
              value: record.enabled,
              onChanged: (v) => onChanged(record.copyWith(enabled: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('طباعة الملصق تلقائياً في أول زيارة'),
              subtitle: const Text(
                'إن أُطفئ يُسأل الموظف «هل تحتاج طباعة رمز السيارة؟».',
              ),
              value: record.autoFirstVisit,
              onChanged: record.enabled
                  ? (v) => onChanged(record.copyWith(autoFirstVisit: v))
                  : null,
            ),
            if (record.enabled && !printerReady)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'لا طابعة ملصقات مربوطة بهذا الجهاز، فلن يُطبع شيء منه بعد البيع.',
                  style: hint?.copyWith(color: cs.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
