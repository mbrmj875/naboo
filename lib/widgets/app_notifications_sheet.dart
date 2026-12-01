import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../notifications/server_notifications_repository.dart';
import '../notifications/ui/owner_phone_banner.dart';
import '../notifications/ui/server_notifications_list.dart';
import '../providers/notification_provider.dart';
import '../theme/design_tokens.dart';
import 'notification_navigation.dart';

Future<bool> _confirmDismissImportant(
  BuildContext ctx,
  AppNotification item,
) async {
  final important = {
    NotificationType.cashAlert,
    NotificationType.financedSale,
    NotificationType.customerDebt,
    NotificationType.debtInvoiceAged,
    NotificationType.debtCustomerCeiling,
    NotificationType.debtInvoiceCeiling,
    NotificationType.supplierBillDue,
    NotificationType.expenseDue,
    NotificationType.installmentDue,
    NotificationType.installmentLate,
    NotificationType.negativeStockSale,
  }.contains(item.type);
  if (!important) return true;
  final r = await showDialog<bool>(
    context: ctx,
    barrierDismissible: true,
    builder: (dCtx) => AlertDialog(
      title: const Text('إخفاء التنبيه'),
      content: const Text('هذا تنبيه مهم. هل تريد تأكيد إخفائه من القائمة؟'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dCtx, false),
          style: TextButton.styleFrom(foregroundColor: AppColors.accentGold),
          child: const Text('إلغاء'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dCtx, true),
          style: TextButton.styleFrom(foregroundColor: AppColors.accentGold),
          child: const Text('تأكيد'),
        ),
      ],
    ),
  );
  return r == true;
}

Color _badgeBackground(AppNotification item) {
  return AppColors.accentGold;
}

/// يعرض تنبيهات مبنية على قاعدة البيانات (مخزون، أقساط، صلاحية، مرتجعات، …).
///
/// [contentNavigator] المسار الداخلي للمحتوى (مثل الشاشة المنقسمة)؛ إن وُجد يُستخدم للانتقال عند الضغط على تنبيه.
Future<void> showAppNotificationsSheet(
  BuildContext context, {
  NavigatorState? contentNavigator,
}) async {
  final notifier = context.read<NotificationProvider>();
  await notifier.refresh();
  if (!context.mounted) return;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => _NotificationsSheet(contentNavigator: contentNavigator),
  );
}

class _NotificationsSheet extends StatefulWidget {
  const _NotificationsSheet({this.contentNavigator});

  final NavigatorState? contentNavigator;

  @override
  State<_NotificationsSheet> createState() => _NotificationsSheetState();
}

class _NotificationsSheetState extends State<_NotificationsSheet> {
  final Set<String> _hiddenIds = {};

  /// 0 = تنبيهات هذا الجهاز، 1 = إشعارات المحل (السجل الموحد على الخادم).
  int _tab = 0;
  int? _serverUnread;
  final bool _hasServer = ServerNotificationsRepository.available;

  @override
  Widget build(BuildContext context) {
    final nav = widget.contentNavigator;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        minChildSize: 0.35,
        maxChildSize: 0.95,
        builder: (context, scrollController) {
          return Consumer<NotificationProvider>(
            builder: (context, n, _) {
              final theme = Theme.of(context);
              final visible = n.all
                  .where((e) => !_hiddenIds.contains(e.id))
                  .toList();

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  Center(
                    child: Container(
                      width: 42,
                      height: 5,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.92,
                        ),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Material(
                    color: theme.colorScheme.surface,
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: 12,
                        end: 8,
                        top: 8,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Text(
                                'التنبيهات',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.accentGold,
                                ),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: n.isLoading ? null : () => n.refresh(),
                            style: TextButton.styleFrom(
                              foregroundColor: AppColors.accentGold,
                            ),
                            child: const Text('تحديث'),
                          ),
                          if (n.unreadCount > 0)
                            TextButton(
                              onPressed: () => n.markAllAsRead(),
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.accentGold,
                              ),
                              child: const Text('تعليم الكل مقروءاً'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const OwnerPhoneBanner(
                    margin: EdgeInsets.fromLTRB(12, 6, 12, 2),
                  ),
                  if (_hasServer)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                      child: SegmentedButton<int>(
                        showSelectedIcon: false,
                        segments: [
                          const ButtonSegment(
                            value: 0,
                            label: Text('هذا الجهاز'),
                          ),
                          ButtonSegment(
                            value: 1,
                            label: Text(
                              (_serverUnread ?? 0) > 0
                                  ? 'إشعارات المحل ($_serverUnread)'
                                  : 'إشعارات المحل',
                            ),
                          ),
                        ],
                        selected: {_tab},
                        onSelectionChanged: (v) =>
                            setState(() => _tab = v.first),
                      ),
                    ),
                  if (_tab == 1)
                    Expanded(
                      child: ServerNotificationsList(
                        scrollController: scrollController,
                        onUnreadChanged: (c) {
                          if (mounted && c != _serverUnread)
                            setState(() => _serverUnread = c);
                        },
                      ),
                    ),
                  if (_tab == 0 && n.isLoading)
                    LinearProgressIndicator(
                      minHeight: 2,
                      backgroundColor: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.45),
                      color: AppColors.accentGold,
                    ),
                  if (_tab == 0 && n.lastError != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'تعذر التحديث: ${n.lastError}',
                        style: TextStyle(
                          color: theme.colorScheme.error,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (_tab == 0)
                    Expanded(
                      child: n.isLoading && visible.isEmpty
                          ? const Center(child: CircularProgressIndicator())
                          : visible.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.notifications_off_outlined,
                                      size: 56,
                                      color: theme.colorScheme.outlineVariant,
                                    ),
                                    const SizedBox(height: 14),
                                    Text(
                                      'لا توجد تنبيهات حالياً',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : ListView.builder(
                              controller: scrollController,
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                              itemCount: visible.length,
                              itemBuilder: (context, i) {
                                final item = visible[i];
                                final unread = !item.isRead;
                                final bg = unread
                                    ? theme.colorScheme.primaryContainer
                                          .withValues(alpha: 0.22)
                                    : theme.colorScheme.surfaceContainerHighest
                                          .withValues(alpha: 0.35);
                                final badgeBg = _badgeBackground(item);

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Dismissible(
                                    key: ValueKey('nid-${item.id}'),
                                    direction: DismissDirection.endToStart,
                                    confirmDismiss: (_) async =>
                                        _confirmDismissImportant(context, item),
                                    onDismissed: (_) {
                                      n.markAsRead(item.id);
                                      setState(() {
                                        _hiddenIds.add(item.id);
                                      });
                                    },
                                    child: Material(
                                      color: bg,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        side: BorderSide(
                                          color: AppColors.accentGold
                                              .withValues(alpha: 0.5),
                                        ),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: InkWell(
                                        onTap: () {
                                          n.markAsRead(item.id);
                                          Navigator.of(
                                            context,
                                          ).maybePop<void>();
                                          final navLocal =
                                              nav ??
                                              Navigator.maybeOf(
                                                context,
                                                rootNavigator: false,
                                              ) ??
                                              Navigator.maybeOf(context);
                                          if (navLocal != null) {
                                            WidgetsBinding.instance
                                                .addPostFrameCallback((_) {
                                                  navigateFromAppNotification(
                                                    navLocal,
                                                    item,
                                                  );
                                                });
                                          }
                                        },
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 11,
                                          ),
                                          child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Expanded(
                                                child: Row(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    Icon(
                                                      item.icon,
                                                      color:
                                                          AppColors.accentGold,
                                                      size: 26,
                                                    ),
                                                    const SizedBox(width: 10),
                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Text(
                                                            item.title,
                                                            style: TextStyle(
                                                              fontWeight: unread
                                                                  ? FontWeight
                                                                        .w800
                                                                  : FontWeight
                                                                        .w600,
                                                              fontSize: 14,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 4,
                                                          ),
                                                          Text(
                                                            item.body,
                                                            style: TextStyle(
                                                              fontSize: 13,
                                                              height: 1.35,
                                                              color: theme
                                                                  .colorScheme
                                                                  .onSurfaceVariant,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            height: 4,
                                                          ),
                                                          Text(
                                                            item.timeAgo,
                                                            style: TextStyle(
                                                              fontSize: 11,
                                                              color: theme
                                                                  .hintColor,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Padding(
                                                padding:
                                                    const EdgeInsetsDirectional.only(
                                                      start: 8,
                                                    ),
                                                child: Container(
                                                  constraints:
                                                      const BoxConstraints(
                                                        minHeight: 24,
                                                      ),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 5,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: badgeBg,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          999,
                                                        ),
                                                  ),
                                                  child: Center(
                                                    child: Text(
                                                      item.typeLabel,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        color: Colors.white,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
