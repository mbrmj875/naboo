import 'package:flutter/material.dart';

import '../../services/seasonal/seasonal_icon_rules.dart';
import '../../theme/app_corner_style.dart';
import '../../theme/app_spacing.dart';
import '../../theme/app_typography.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';

/// نافذة تهنئة المناسبة: صورة أيقونة المناسبة، العنوان، النص، وزر «شكراً».
///
/// بمظهر بطاقة غيار الزيت (ذهبي على أبيض نهاراً، كحلي داكن ليلاً) وزوايا
/// «إعدادات شاشة البيع». النص من لوحة الإدارة، أو النص الجاهز.
/// خطة: docs/specs/seasonal_app_icon_plan_ar.md (م4)
class SeasonalGreetingDialog extends StatelessWidget {
  const SeasonalGreetingDialog({
    required this.occasion,
    required this.greeting,
    super.key,
  });

  final SeasonalOccasion occasion;
  final SeasonalGreeting greeting;

  /// صورة المناسبة داخل التطبيق (أنتجتها أداة الأحجام من أيقونة المالك).
  static String assetFor(SeasonalOccasion o) =>
      'assets/images/seasonal/${o.key}.png';

  static Future<void> show(
    BuildContext context, {
    required SeasonalOccasion occasion,
    required SeasonalGreeting greeting,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (_) =>
          SeasonalGreetingDialog(occasion: occasion, greeting: greeting),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gold = OilChangeFormTheme.goldOf(context);
    final dark = OilChangeFormTheme.isDark(context);
    final corners = AppCornerStyle.of(context);
    final surface = dark
        ? OilChangeFormTheme.navyOf(context)
        : Theme.of(context).colorScheme.surface;

    return Dialog(
      backgroundColor: surface,
      insetPadding: const EdgeInsets.all(AppSpacing.xl),
      shape: RoundedRectangleBorder(
        borderRadius: corners.lg,
        side: BorderSide(color: gold.withValues(alpha: 0.6), width: 1.5),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.xl,
            AppSpacing.xl,
            AppSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipRRect(
                borderRadius: corners.lg,
                child: Image.asset(
                  assetFor(occasion),
                  width: 112,
                  height: 112,
                  fit: BoxFit.cover,
                  semanticLabel: greeting.title,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                greeting.title,
                textAlign: TextAlign.center,
                style: AppTypography.pageTitle(context)?.copyWith(
                  color: gold,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                greeting.body,
                textAlign: TextAlign.center,
                style: AppTypography.body(context)?.copyWith(
                  color: OilChangeFormTheme.emphasisText(context),
                  height: 1.6,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: gold,
                    foregroundColor: OilChangeFormTheme.navyOf(context),
                    shape: RoundedRectangleBorder(borderRadius: corners.md),
                    padding:
                        const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text(
                    'شكراً',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
