import 'dart:async';

import 'package:flutter/material.dart';

import '../../../theme/design_tokens.dart';
import '../services/wa_custom_text_service.dart';
import 'oil_change_form_theme.dart';

/// «قوالب الرسالة» لنوع واحد: الجاهز + قوالب يبنيها صاحب المحل (حتى
/// [waCustomTextMaxPerKind]). كل قالب يمر بموافقة ميتا، والإرسال بما يختاره
/// المالك هنا فقط — موافقة ميتا لا تغيّر الإرسال وحدها. يُستعمل في «شكل بطاقة
/// واتساب» وإعدادات الدين وتذكير الغيار. الخطة §10.
class WaCustomTextSection extends StatefulWidget {
  const WaCustomTextSection({
    super.key,
    required this.kind,
    this.previewValues = const {},
    this.readyHintAr,
    this.onChanged,
  });

  final WaCustomTextKind kind;

  /// قيم حقيقية للمعاينة (من آخر بطاقة مثلاً)؛ الغائب يُعرض بمثاله.
  final Map<String, String> previewValues;

  /// وصف الرسالة الجاهزة تحت خيارها. null مع تذكير الغيار = لا خيار جاهز.
  final String? readyHintAr;

  /// بعد أي تغيير (لتحديث معاينة الصفحة).
  final VoidCallback? onChanged;

  @override
  State<WaCustomTextSection> createState() => _WaCustomTextSectionState();
}

class _WaCustomTextSectionState extends State<WaCustomTextSection> {
  final _svc = WaCustomTextService.instance;
  WaCustomTextState _state = const WaCustomTextState();
  bool _loaded = false;
  bool _busy = false;

  bool get _hasReady => widget.kind != WaCustomTextKind.followup;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final cached = await _svc.cached();
    if (mounted) setState(() => _state = cached);
    try {
      final fresh = await _svc.load();
      if (mounted) setState(() => _state = fresh);
    } catch (_) {
      // يبقى المحفوظ على الجهاز.
    } finally {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _run(Future<WaCustomTextResult> Function() op) async {
    setState(() => _busy = true);
    final r = await op();
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(r.messageAr)));
    await _load();
    widget.onChanged?.call();
  }

  Future<void> _new() async {
    final res = await showModalBottomSheet<(String, String)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _CustomTextEditor(
        kind: widget.kind,
        initial: waCustomTextStarter[widget.kind]!,
        previewValues: widget.previewValues,
      ),
    );
    if (res == null || !mounted) return;
    await _run(() => _svc.submit(widget.kind, res.$2, title: res.$1));
  }

  Future<void> _delete(WaCustomText t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('نحذف هذا القالب؟'),
        content: const Text('يُحذف من قوالبك ومن ميتا، ويتحرر مكانه لقالب جديد.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('احذف')),
        ],
      ),
    );
    if (ok == true && mounted) await _run(() => _svc.delete(t.id));
  }

  @override
  Widget build(BuildContext context) {
    final kind = widget.kind;
    final secondary = OilChangeFormTheme.secondaryText(context);
    final mine = _state.of(kind);
    final chosen = _state.chosen(kind);
    return Container(
      key: ValueKey('wa-custom-text-${kind.id}'),
      padding: const EdgeInsets.all(14),
      decoration: OilChangeFormTheme.fieldContainerDecoration(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.edit_note_rounded, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'قوالب ${kind.titleAr}',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                ),
              ),
              if (_busy || !_loaded)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  tooltip: 'تحديث الحالة من ميتا',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => unawaited(_load()),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _state.official
                ? 'ابنِ قالبك بكلامك وأرسله لميتا. بعد موافقتها اختره هنا ليبدأ '
                    'الإرسال به؛ حتى تختار يبقى القالب الحالي يُرسل.'
                : 'قوالبك الخاصة تمر بموافقة ميتا، فتحتاج ربط واتساب الرسمي. '
                    'حتى ذلك تُرسل الرسالة الجاهزة.',
            style: TextStyle(fontSize: 12.5, height: 1.4, color: secondary),
          ),
          if (_state.official) ...[
            const SizedBox(height: 10),
            if (_hasReady)
              _ChoiceTile(
                key: ValueKey('wa-custom-ready-${kind.id}'),
                title: 'الرسالة الجاهزة',
                subtitle: widget.readyHintAr ?? 'رسالة نابو المعتمدة',
                inUse: chosen == null,
                onChoose: _busy || chosen == null
                    ? null
                    : () => unawaited(_run(() => _svc.choose(kind, null))),
              ),
            for (var i = 0; i < mine.length; i++) ...[
              const SizedBox(height: 8),
              _TemplateCard(
                key: ValueKey('wa-custom-item-${mine[i].id}'),
                text: mine[i],
                label: mine[i].title ?? 'قالبي ${i + 1}',
                preview: renderWaCustomText(
                  kind,
                  mine[i].body,
                  widget.previewValues,
                  useExamples: true,
                ),
                inUse: chosen?.id == mine[i].id,
                busy: _busy,
                onChoose: () => unawaited(_run(() => _svc.choose(kind, mine[i].id))),
                onDelete: () => unawaited(_delete(mine[i])),
              ),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: ValueKey('wa-custom-text-new-${kind.id}'),
              onPressed: _busy || _state.full(kind) ? null : () => unawaited(_new()),
              icon: const Icon(Icons.add_rounded),
              label: Text(
                _state.full(kind)
                    ? 'وصلت الحد ($waCustomTextMaxPerKind قوالب) — احذف قالباً لتضيف'
                    : 'قالب جديد (${mine.length} من $waCustomTextMaxPerKind)',
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.inUse,
    required this.onChoose,
  });

  final String title;
  final String subtitle;
  final bool inUse;
  final VoidCallback? onChoose;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 8, 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: inUse ? Colors.green.shade600 : Theme.of(context).dividerColor,
          width: inUse ? 1.6 : 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    color: OilChangeFormTheme.secondaryText(context),
                  ),
                ),
              ],
            ),
          ),
          if (inUse)
            const _InUseBadge()
          else
            TextButton(onPressed: onChoose, child: const Text('اختره للإرسال')),
        ],
      ),
    );
  }
}

class _InUseBadge extends StatelessWidget {
  const _InUseBadge();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle_rounded, color: Colors.green.shade600, size: 18),
          const SizedBox(width: 4),
          Text(
            'يُرسل الآن',
            style: TextStyle(color: Colors.green.shade700, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({
    super.key,
    required this.text,
    required this.label,
    required this.preview,
    required this.inUse,
    required this.busy,
    required this.onChoose,
    required this.onDelete,
  });

  final WaCustomText text;
  final String label;
  final String preview;
  final bool inUse;
  final bool busy;
  final VoidCallback onChoose;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final t = text;
    final statusColor = t.approved
        ? Colors.green.shade700
        : t.waiting
        ? OilChangeFormTheme.accentText(context)
        : Theme.of(context).colorScheme.error;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: inUse ? Colors.green.shade600 : Theme.of(context).dividerColor,
          width: inUse ? 1.6 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
              Text(
                t.statusAr,
                key: ValueKey('wa-custom-status-${t.id}'),
                style: TextStyle(color: statusColor, fontWeight: FontWeight.w700, fontSize: 12.5),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFDCF8C6).withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(preview, style: const TextStyle(color: Colors.black87, height: 1.45)),
          ),
          if (!t.approved && !t.waiting && (t.lastError ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'سبب ميتا: ${t.lastError}',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 4),
          Row(
            children: [
              if (inUse)
                const _InUseBadge()
              else if (t.approved)
                FilledButton(
                  key: ValueKey('wa-custom-choose-${t.id}'),
                  onPressed: busy ? null : onChoose,
                  child: const Text('اختره للإرسال'),
                )
              else
                Expanded(
                  child: Text(
                    t.waiting
                        ? 'تختاره بعد موافقة ميتا'
                        : 'لا يمكن الإرسال به. احذفه واكتب قالباً معدّلاً.',
                    style: TextStyle(
                      fontSize: 12,
                      color: OilChangeFormTheme.secondaryText(context),
                    ),
                  ),
                ),
              const Spacer(),
              if (!inUse)
                IconButton(
                  key: ValueKey('wa-custom-delete-${t.id}'),
                  tooltip: 'احذف القالب',
                  onPressed: busy ? null : onDelete,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CustomTextEditor extends StatefulWidget {
  const _CustomTextEditor({
    required this.kind,
    required this.initial,
    required this.previewValues,
  });

  final WaCustomTextKind kind;
  final String initial;
  final Map<String, String> previewValues;

  @override
  State<_CustomTextEditor> createState() => _CustomTextEditorState();
}

class _CustomTextEditorState extends State<_CustomTextEditor> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );
  final _title = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    _title.dispose();
    super.dispose();
  }

  void _insert(String token) {
    final sel = _ctrl.selection;
    final text = _ctrl.text;
    final at = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final next = text.replaceRange(at, end, token);
    _ctrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: at + token.length),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final problem = waCustomTextProblemAr(widget.kind, _ctrl.text);
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(16, 12, 16, 16 + bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'قالب جديد لـ${widget.kind.titleAr}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('wa-custom-text-title'),
              controller: _title,
              maxLength: 40,
              decoration: const InputDecoration(
                labelText: 'اسم القالب (لك فقط، اختياري)',
                hintText: 'مثل: قالب رمضان',
                border: OutlineInputBorder(),
                counterText: '',
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'اضغط زراً ليضاف مكان المؤشر، ويُستبدل بالقيمة الحقيقية لكل زبون.',
              style: TextStyle(
                fontSize: 12.5,
                color: OilChangeFormTheme.secondaryText(context),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in waCustomTextTokens[widget.kind]!)
                  Tooltip(
                    message: t.hintAr,
                    child: ActionChip(
                      key: ValueKey('wa-custom-token-${t.key}'),
                      label: Text(t.token),
                      onPressed: () => _insert(t.token),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('wa-custom-text-field'),
              controller: _ctrl,
              minLines: 5,
              maxLines: 12,
              maxLength: waCustomTextMaxLength,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                errorText: problem,
                errorMaxLines: 4,
              ),
            ),
            const SizedBox(height: 6),
            const Text('معاينة', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFDCF8C6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                renderWaCustomText(
                  widget.kind,
                  _ctrl.text,
                  widget.previewValues,
                  useExamples: true,
                ),
                style: const TextStyle(color: Colors.black87, height: 1.45),
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('wa-custom-text-submit'),
              onPressed: problem == null
                  ? () => Navigator.pop(context, (_title.text.trim(), _ctrl.text.trim()))
                  : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(50),
              ),
              child: const Text(
                'أرسله لميتا للموافقة',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
