import 'package:flutter/material.dart';

import '../../../theme/app_spacing.dart';
import '../../../verticals/oil_change/widgets/oil_change_form_theme.dart';

/// خيار واحد في صندوق الاختيار.
class ExpenseSelectOption {
  const ExpenseSelectOption({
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

/// صندوق اختيار واحد بشكل حقول النموذج، يفتح قائمة منسدلة بعرضه تحته.
/// على نمط نافذة «إضافة مصروف» في قائمة الشراء: المبلغ أولاً ثم صناديق
/// قليلة بدل أزرار متجاورة كثيرة.
class ExpenseSelectBox extends StatefulWidget {
  const ExpenseSelectBox({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.options,
    this.helper,
    this.muted = false,
  });
  final String label;
  final IconData icon;
  final String value;
  final String? helper;
  final bool muted;
  final List<ExpenseSelectOption> options;

  @override
  State<ExpenseSelectBox> createState() => _ExpenseSelectBoxState();
}

class _ExpenseSelectBoxState extends State<ExpenseSelectBox> {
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
        Widget row(ExpenseSelectOption o) {
          final on = o.selected || o.accent;
          return SizedBox(
            width: width - 16,
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: on
                        ? gold.withValues(alpha: 0.16)
                        : (dark
                              ? Colors.white.withValues(alpha: 0.06)
                              : const Color(0xFFF1F5F9)),
                    borderRadius: radius,
                  ),
                  child: Icon(o.icon, size: 19, color: on ? gold : sub),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        o.label,
                        maxLines: 2,
                        style: TextStyle(
                          fontWeight: o.selected
                              ? FontWeight.w800
                              : FontWeight.w600,
                          color: o.accent ? gold : text,
                        ),
                      ),
                      if (o.subtitle != null)
                        Text(
                          o.subtitle!,
                          style: TextStyle(color: sub, fontSize: 12),
                        ),
                    ],
                  ),
                ),
                if (o.selected)
                  Icon(Icons.check_circle_rounded, color: gold, size: 20),
              ],
            ),
          );
        }

        return MenuAnchor(
          controller: _menu,
          onOpen: () => setState(() => _open = true),
          onClose: () => setState(() => _open = false),
          alignmentOffset: const Offset(0, 6),
          style: MenuStyle(
            backgroundColor: WidgetStatePropertyAll(
              dark ? const Color(0xFF111827) : Colors.white,
            ),
            surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
            elevation: const WidgetStatePropertyAll(8),
            shadowColor: WidgetStatePropertyAll(
              Colors.black.withValues(alpha: dark ? 0.5 : 0.18),
            ),
            minimumSize: WidgetStatePropertyAll(Size(width, 0)),
            maximumSize: WidgetStatePropertyAll(Size(width, 380)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(vertical: AppSpacing.xs),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(color: gold.withValues(alpha: 0.35)),
              ),
            ),
          ),
          menuChildren: [
            for (final o in widget.options) ...[
              if (o.dividerBefore)
                Divider(height: 8, color: gold.withValues(alpha: 0.2)),
              MenuItemButton(
                onPressed: o.onTap,
                style: MenuItemButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.sm,
                  ),
                  minimumSize: const Size(0, 52),
                ),
                child: row(o),
              ),
            ],
          ],
          child: ExpenseFieldBox(
            label: widget.label,
            icon: widget.icon,
            value: widget.value,
            helper: widget.helper,
            muted: widget.muted,
            open: _open,
            onTap: () {
              if (_open) {
                _menu.close();
                return;
              }
              // لوحة المفاتيح تُغلق أولاً حتى لا تزيح الصناديق تحت القائمة.
              FocusScope.of(context).unfocus();
              _menu.open();
            },
          ),
        );
      },
    );
  }
}

/// حقل بنفس شكل صندوق الاختيار يفتح شيئاً آخر (تقويم، قائمة موظفين…).
class ExpenseFieldBox extends StatelessWidget {
  const ExpenseFieldBox({
    super.key,
    required this.label,
    required this.icon,
    required this.value,
    required this.onTap,
    this.helper,
    this.muted = false,
    this.open = false,
    this.trailing = Icons.keyboard_arrow_down_rounded,
  });
  final String label;
  final IconData icon;
  final String value;
  final String? helper;
  final bool muted;
  final bool open;
  final IconData trailing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    return InkWell(
      borderRadius: OilChangeFormTheme.radiusOf(context),
      onTap: onTap,
      child: InputDecorator(
        isFocused: open,
        decoration: OilChangeFormTheme.field(
          context: context,
          labelText: label,
          helperText: helper,
          prefixIcon: Icon(icon, color: gold),
          suffixIcon: AnimatedRotation(
            turns: open ? 0.5 : 0,
            duration: const Duration(milliseconds: 180),
            child: Icon(trailing, color: sub),
          ),
        ),
        child: Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: muted ? sub : OilChangeFormTheme.emphasisText(context),
          ),
        ),
      ),
    );
  }
}
