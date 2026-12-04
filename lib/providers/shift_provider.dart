import 'package:flutter/foundation.dart';

import '../services/database_helper.dart';

/// حالة الوردية المفتوحة (جلسة عمل الصندوق).
class ShiftProvider extends ChangeNotifier {
  ShiftProvider() : _active = null {
    refresh();
  }

  @visibleForTesting
  ShiftProvider.testing({Map<String, dynamic>? activeShift})
    : _active = activeShift;

  final DatabaseHelper _db = DatabaseHelper();
  Map<String, dynamic>? _active;

  Map<String, dynamic>? get activeShift => _active;

  bool get hasOpenShift => _active != null;

  /// موظف الجلسة — المتجر قد يضم ورديات نشطة لعدة موظفين، فالقراءة بلا نطاق
  /// تعيد أحدثها وقد تكون لزميل. `null` للمالك.
  int? _sessionStaffUserId;
  int _refreshGeneration = 0;

  void syncSessionStaff(int? staffUserId) {
    final scoped = staffUserId != null && staffUserId > 0 ? staffUserId : null;
    if (scoped == _sessionStaffUserId) return;
    _sessionStaffUserId = scoped;
    refresh();
  }

  Future<void> refresh({int? forStaffUserId}) async {
    final generation = ++_refreshGeneration;
    final staffId = forStaffUserId ?? _sessionStaffUserId;
    final Map<String, dynamic>? active;
    if (staffId != null && staffId > 0) {
      active = await _db.getOpenWorkShiftForStaff(staffId);
    } else {
      active = await _db.getOpenWorkShift();
    }
    // قراءة أقدم انتهت متأخرة لا تكتب فوق قراءة موظف الجلسة الحالي.
    if (generation != _refreshGeneration) return;
    _active = active;
    notifyListeners();
  }

  Future<int> openShift({
    required int sessionUserId,
    required int shiftStaffUserId,
    required double systemBalanceAtOpen,
    required double declaredPhysicalCash,
    required double addedCashAtOpen,
    required String shiftStaffName,
    required String shiftStaffPin,
  }) async {
    final id = await _db.openWorkShift(
      sessionUserId: sessionUserId,
      shiftStaffUserId: shiftStaffUserId,
      systemBalanceAtOpen: systemBalanceAtOpen,
      declaredPhysicalCash: declaredPhysicalCash,
      addedCashAtOpen: addedCashAtOpen,
      shiftStaffName: shiftStaffName,
      shiftStaffPin: shiftStaffPin,
    );
    await refresh(forStaffUserId: shiftStaffUserId);
    return id;
  }

  Future<void> closeShift({
    required int shiftId,
    required double systemBalanceAtCloseMoment,
    required double declaredCashInBox,
    required double withdrawnAmount,
    required double declaredClosingCash,
  }) async {
    final staffId = (_active?['shiftStaffUserId'] as num?)?.toInt();
    await _db.closeWorkShift(
      shiftId: shiftId,
      systemBalanceAtCloseMoment: systemBalanceAtCloseMoment,
      declaredCashInBox: declaredCashInBox,
      withdrawnAmount: withdrawnAmount,
      declaredClosingCash: declaredClosingCash,
    );
    await refresh(forStaffUserId: staffId);
    // وردية أخرى قديمة لنفس الموظف قد تظهر بعدها؛ الخطأ فقط إن بقيت هذه نفسها.
    if ((_active?['id'] as num?)?.toInt() == shiftId) {
      throw StateError('تعذّر إغلاق الوردية — ما زالت وردية مفتوحة');
    }
  }

  Future<Map<String, int>> invoiceCountsForShift(int shiftId) =>
      _db.getWorkShiftInvoiceCounts(shiftId);
}
