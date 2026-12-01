import 'package:flutter/material.dart';

import '../../../theme/app_spacing.dart';
import '../../../verticals/oil_change/widgets/oil_change_form_theme.dart';

class FormSelectOption {
  const FormSelectOption({
    required this.label,
    required this.icon,
    required this.onTap,
    this.subtitle,
    this.selected = false,
    this.accent = false,
    this.dividerBefore = false,
  });
  final String label;
  final String? subtitle;
  final IconData icon;
  final bool selected;
  final bool accent;
  final bool dividerBefore;
  final VoidCallback onTap;
}

class FormCheckOption {
  const FormCheckOption({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;
}

/// صندوق اختيار واحد بشكل حقول النموذج، يفتح قائمة منسدلة بعرضه تحته.
class FormSelectBox extends StatefulWidget {
  const FormSelectBox({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    this.options = const [],
    this.checks = const [],
    this.helper,
    this.muted = false,
    this.onTap,
    this.trailingIcon,
  });
  final String label;
  final IconData icon;
  final String value;
  final String? helper;
  final bool muted;
  final List<FormSelectOption> options;
  final List<FormCheckOption> checks;

  /// بلا قائمة: الضغط ينفّذ هذا (مثل فتح التقويم).
  final VoidCallback? onTap;
  final IconData? trailingIcon;

  @override
  State<FormSelectBox> createState() => _FormSelectBoxState();
}

class _FormSelectBoxState extends State<FormSelectBox> {
  final _menu = MenuController();
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    final text = OilChangeFormTheme.emphasisText(context);
    final dark = OilChangeFormTheme.isDark(context);
    final radius = OilChangeFormTheme.radiusOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth;
        Widget row({
          required IconData icon,
          required String label,
          String? subtitle,
          bool selected = false,
          bool accent = false,
          Widget? trailing,
        }) =>
            SizedBox(
              width: width - 16,
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: (selected || accent)
                          ? gold.withValues(alpha: 0.16)
                          : (dark
                              ? Colors.white.withValues(alpha: 0.06)
                              : const Color(0xFFF1F5F9)),
                      borderRadius: radius,
                    ),
                    child: Icon(icon,
                        size: 19, color: (selected || accent) ? gold : sub),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          label,
                          maxLines: 2,
                          style: TextStyle(
                            fontWeight:
                                selected ? FontWeight.w800 : FontWeight.w600,
                            color: accent ? gold : text,
                          ),
                        ),
                        if (subtitle != null)
                          Text(subtitle,
                              style: TextStyle(color: sub, fontSize: 12)),
                      ],
                    ),
                  ),
                  ?trailing,
                ],
              ),
            );
        final children = <Widget>[
          for (final o in widget.options) ...[
            if (o.dividerBefore)
              Divider(height: 8, color: gold.withValues(alpha: 0.2)),
            MenuItemButton(
              onPressed: o.onTap,
              style: MenuItemButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm, vertical: AppSpacing.sm),
                minimumSize: const Size(0, 52),
              ),
              child: row(
                icon: o.icon,
                label: o.label,
                subtitle: o.subtitle,
                selected: o.selected,
                accent: o.accent,
                trailing: o.selected
                    ? Icon(Icons.check_circle_rounded, color: gold, size: 20)
                    : null,
              ),
            ),
          ],
          for (final ch in widget.checks)
            MenuItemButton(
              closeOnActivate: false,
              onPressed: () => ch.onChanged(!ch.value),
              style: MenuItemButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
                minimumSize: const Size(0, 48),
              ),
              child: row(
                icon: Icons.inventory_2_outlined,
                label: ch.label,
                selected: ch.value,
                trailing: Icon(
                  ch.value
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  color: ch.value ? gold : sub,
                ),
              ),
            ),
        ];
        return MenuAnchor(
          controller: _menu,
          onOpen: () => setState(() => _open = true),
          onClose: () => setState(() => _open = false),
          alignmentOffset: const Offset(0, 6),
          style: MenuStyle(
            backgroundColor: WidgetStatePropertyAll(
                dark ? const Color(0xFF111827) : Colors.white),
            surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
            elevation: const WidgetStatePropertyAll(8),
            shadowColor: WidgetStatePropertyAll(
                Colors.black.withValues(alpha: dark ? 0.5 : 0.18)),
            minimumSize: WidgetStatePropertyAll(Size(width, 0)),
            maximumSize: WidgetStatePropertyAll(Size(width, 380)),
            padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(vertical: AppSpacing.xs)),
            shape: WidgetStatePropertyAll(RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(color: gold.withValues(alpha: 0.35)),
            )),
          ),
          menuChildren: children,
          child: InkWell(
            borderRadius: radius,
            onTap: () {
              if (widget.onTap != null) {
                FocusScope.of(context).unfocus();
                widget.onTap!();
                return;
              }
              if (_open) {
                _menu.close();
                return;
              }
              // لوحة المفاتيح تُغلق أولاً حتى لا تزيح الصناديق تحت القائمة.
              FocusScope.of(context).unfocus();
              _menu.open();
            },
            child: InputDecorator(
              isFocused: _open,
              decoration: OilChangeFormTheme.field(
                context: context,
                labelText: widget.label,
                helperText: widget.helper,
                prefixIcon: Icon(widget.icon, color: gold),
                suffixIcon: widget.trailingIcon != null
                    ? Icon(widget.trailingIcon, color: sub)
                    : AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(Icons.keyboard_arrow_down_rounded, color: sub),
                ),
              ),
              child: Text(
                widget.value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: widget.muted ? sub : text,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}


/// إطار موحّد للنوافذ السفلية: أيقونة وعنوان وسطر شرح وزر إغلاق، ثم المحتوى
/// قابلاً للتمرير، ثم زر رئيسي ثابت في الأسفل.
class FormSheetFrame extends StatelessWidget {
  const FormSheetFrame({
    super.key,
    required this.icon,
    required this.title,
    required this.children,
    required this.primaryLabel,
    required this.onPrimary,
    this.subtitle,
    this.primaryIcon = Icons.check_rounded,
    this.busy = false,
    this.error,
    this.header,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final List<Widget> children;
  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback? onPrimary;
  final bool busy;
  final String? error;

  /// يظهر تحت العنوان قبل الحقول (مثل رصيد المحل والمخزن).
  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                  AppSpacing.lg, AppSpacing.xs, AppSpacing.sm, AppSpacing.sm),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: gold.withValues(alpha: 0.14),
                      borderRadius: OilChangeFormTheme.radiusOf(context),
                    ),
                    child: Icon(icon, color: gold),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: OilChangeFormTheme.emphasisText(context),
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: sub, fontSize: 12),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: sub),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: gold.withValues(alpha: 0.25)),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg, AppSpacing.lg, AppSpacing.lg, AppSpacing.md),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (header != null) ...[
                      header!,
                      const SizedBox(height: AppSpacing.md),
                    ],
                    ...children,
                    if (error != null) FormErrorLine(error!),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg, AppSpacing.xs, AppSpacing.lg, AppSpacing.md),
              child: FormPrimaryButton(
                label: primaryLabel,
                icon: primaryIcon,
                busy: busy,
                onPressed: onPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// الزر الرئيسي بعرض كامل وارتفاع ثابت.
class FormPrimaryButton extends StatelessWidget {
  const FormPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon = Icons.check_rounded,
    this.busy = false,
  });

  final String label;
  final IconData icon;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 52,
        child: FilledButton.icon(
          onPressed: busy ? null : onPressed,
          icon: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon),
          label: Text(
            label,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          ),
        ),
      );
}

/// سطر خطأ أحمر بأيقونة.
class FormErrorLine extends StatelessWidget {
  const FormErrorLine(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: AppSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline_rounded,
                size: 18, color: Color(0xFFDC2626)),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(
                  color: Color(0xFFDC2626),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
}

/// عنوان قسم صغير داخل النموذج: أيقونة ذهبية ونص.
class FormSectionTitle extends StatelessWidget {
  const FormSectionTitle(this.text, {super.key, this.icon});
  final String text;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 18, color: gold),
            const SizedBox(width: AppSpacing.xs),
          ],
          Text(
            text,
            style: TextStyle(
              color: gold,
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Divider(height: 1, color: gold.withValues(alpha: 0.25)),
          ),
        ],
      ),
    );
  }
}
