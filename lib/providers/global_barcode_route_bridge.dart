import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../navigation/app_root_navigator_key.dart';
import '../utils/app_logger.dart';
import 'auth_provider.dart';

/// جسر يُسجَّل من [HomeScreen] لتوجيه مسح الباركود (HID) إلى منطق البيع/إضافة المنتج
/// داخل النافذة الداخلية للمحتوى. يمكن لشاشة أخرى تسجيل [setBarcodePriorityHandler]
/// لاعتراض المسح أولاً (مثل «تحديث منتج موجود»).
///
/// عند عدم ربط المعالج (مثلاً المستخدم ما زال على [OpenShiftScreen] وليس على `/home`)
/// يُخزَّن المسح ويُفتح `/home` تلقائياً ثم تُنفَّذ المعالجة بعد تركيب [HomeScreen].
class GlobalBarcodeRouteBridge {
  Future<void> Function(String scanned)? _handler;

  /// يُستهلك المسح قبل [attach] (مثلاً شاشة «تحديث منتج موجود»).
  /// [owner] يُمرَّر لضمان أن [clearBarcodePriorityHandler] لا يزيل معالج شاشة أخرى.
  ///
  /// في تخصص الدهن قائمة، الأحدث أولاً: إن أُغلقت شاشة فوق أخرى عاد معالج
  /// التي تحتها بدل أن يضيع. باقي التخصصات خانة واحدة كما كانت.
  final List<_PriorityEntry> _priority = [];

  /// في تخصص الدهن: شاشة مخفية (وحدة حية في الخلفية أو صفحة تحت أخرى)
  /// لا تأخذ المسح. باقي التخصصات على سلوكها القديم.
  bool Function()? _skipHiddenWhen;

  bool get _skipHiddenOwners => _skipHiddenWhen?.call() ?? false;

  static String? _pendingScan;

  bool get isAttached => _handler != null;

  /// موجّه الدهن مربوط (الشاشات المخفية لا تأخذ المسح).
  bool get skipsHiddenOwners => _skipHiddenOwners;

  /// [skipHiddenWhen] يُسأل عند كل مسح (الميزات قد تُحمَّل بعد الربط).
  void attach(
    Future<void> Function(String scanned) handler, {
    bool Function()? skipHiddenWhen,
  }) {
    _handler = handler;
    _skipHiddenWhen = skipHiddenWhen;
  }

  void detach() {
    _handler = null;
    _skipHiddenWhen = null;
  }

  /// إذا عادت [true] لا تُنفَّذ معالجة [HomeScreen] الافتراضية (بيع / إضافة منتج).
  void setBarcodePriorityHandler(
    Object owner,
    Future<bool> Function(String scanned) handler,
  ) {
    if (_skipHiddenOwners) {
      _priority.removeWhere((e) => identical(e.owner, owner));
    } else {
      _priority.clear();
    }
    _priority.add(_PriorityEntry(owner, handler));
  }

  void clearBarcodePriorityHandler(Object owner) {
    _priority.removeWhere((e) => identical(e.owner, owner));
  }

  /// شاشة ظاهرة الآن: ليست في وحدة مخفية ولا تحت صفحة أخرى.
  static bool isOwnerShown(Object owner) {
    if (owner is! State) return true;
    if (!owner.mounted) return false;
    final ctx = owner.context;
    var shown = true;
    ctx.visitAncestorElements((e) {
      final w = e.widget;
      if ((w is TickerMode && !w.enabled) || (w is Offstage && w.offstage)) {
        shown = false;
        return false;
      }
      return true;
    });
    if (!shown) return false;
    return ModalRoute.isCurrentOf(ctx) ?? true;
  }

  /// تُستدعى من [HomeScreen] بعد [attach] لتنفيذ مسح وُضع في الانتظار.
  static String? takePendingScan() {
    final s = _pendingScan;
    _pendingScan = null;
    return s;
  }

  Future<void> dispatch(String scanned) async {
    final entries = _skipHiddenOwners
        ? _priority.reversed.toList()
        : [if (_priority.isNotEmpty) _priority.last];
    for (final entry in entries) {
      if (_skipHiddenOwners && !isOwnerShown(entry.owner)) continue;
      try {
        if (await entry.handler(scanned)) return;
      } catch (e, st) {
        AppLogger.error(
          'GlobalBarcodeBridge',
          'فشل معالج أولوية الباركود',
          e,
          st,
        );
      }
      if (!_skipHiddenOwners) break;
    }
    final h = _handler;
    if (h != null) {
      await h(scanned);
      return;
    }
    _pendingScan = scanned;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _deferredWhenNoHandler();
    });
  }

  void _deferredWhenNoHandler() {
    final ctx = appRootNavigatorKey.currentContext;
    if (ctx == null) return;

    final h = _handler;
    if (h != null) {
      final code = takePendingScan();
      if (code != null) {
        unawaited(h(code));
      }
      return;
    }

    if (!Provider.of<AuthProvider>(ctx, listen: false).isLoggedIn) {
      takePendingScan();
      return;
    }

    final name = ModalRoute.of(ctx)?.settings.name;
    // شاشة فتح الوردية: لا يوجد [HomeScreen] ولا جسر — ننتقل للرئيسية ويُكمَل المسح لاحقاً.
    if (name == '/open-shift') {
      Navigator.of(ctx).pushReplacementNamed('/home');
      return;
    }
    // مسار آخر بدون جسر (نادر): إبقاء الانتظار حتى يُرفق [HomeScreen].
  }
}

class _PriorityEntry {
  _PriorityEntry(this.owner, this.handler);

  final Object owner;
  final Future<bool> Function(String scanned) handler;
}
