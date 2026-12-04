import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/shift_provider.dart';
import '../../screens/shift/close_shift_dialog.dart';
import '../../utils/shift_actor_conflict_guard.dart';
import '../../verticals/oil_change/widgets/oil_change_owner_pin_confirm_dialog.dart';

/// «وردية مفتوحة باسم X» في لوحة المالك.
///
/// وردية موظف بقيت مفتوحة تمنع المالك من حفظ أي بطاقة أو بيع، ولا زر للمالك
/// في لوحته يغلقها (زر الوردية في شاشة الموظفين فقط). هنا يغلقها المالك بعد
/// رمزه، بنفس نافذة الإغلاق (جرد الصندوق والمسحوب)، فتُسجَّل كإغلاق عادي.
class OwnerOpenShiftBanner extends StatelessWidget {
  const OwnerOpenShiftBanner({
    super.key,
    this.margin = const EdgeInsets.fromLTRB(12, 8, 12, 4),
  });

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final shift = context.watch<ShiftProvider>().activeShift;
    if (!auth.isOwner || shift == null) return const SizedBox.shrink();
    final conflict = ShiftActorConflictGuard.evaluate(
      sessionUserId: auth.userId,
      activeShift: shift,
    );
    if (!conflict.hasConflict) return const SizedBox.shrink();

    final cs = Theme.of(context).colorScheme;
    final name = conflict.shiftStaffName;
    return Padding(
      padding: margin,
      child: Material(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: const ValueKey('owner-close-staff-shift'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(_close(context, name)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(Icons.event_busy_outlined, color: cs.onErrorContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'وردية $name ما زالت مفتوحة',
                        style: TextStyle(
                          color: cs.onErrorContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'لا يُحفظ بيع ولا بطاقة حتى تُغلق. اضغط لإغلاقها',
                        style: TextStyle(color: cs.onErrorContainer),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_left_rounded, color: cs.onErrorContainer),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Future<void> _close(BuildContext context, String name) async {
    final ok = await confirmOwnerPinForSensitiveAction(
      context,
      title: 'إغلاق وردية $name',
      message:
          'أدخل رمز المالك لإغلاق وردية $name. بعدها تجرد الصندوق كالمعتاد.',
      confirmLabel: 'متابعة',
    );
    if (!ok || !context.mounted) return;
    await showCloseShiftDialog(
      context,
      // المالك يبقى في لوحته؛ لا يُطلب منه فتح وردية.
      onClosed: (detail) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        messenger?.showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 6),
            content: Text('أُغلقت وردية $name.\n\n$detail'),
          ),
        );
      },
    );
  }
}
