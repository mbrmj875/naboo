import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/open_ops_registry.dart';
import '../../services/seasonal/seasonal_icon_service.dart';
import 'seasonal_greeting_dialog.dart';

/// يُوضع داخل الشاشة الرئيسية فقط (المالك، غيار الزيت، المشتركة).
///
/// يعرض نافذة التهنئة مرة واحدة لكل جهاز في كل موسم، حين تكون الشاشة
/// الرئيسية نفسها ظاهرة: لا شاشة بيع أو وحدة مفتوحة فوقها، لا نافذة أخرى،
/// ولا فاتورة أو مرتجع غير محفوظ. إن لم تكن ظاهرة ينتظر ويعيد المحاولة.
///
/// خطة: docs/specs/seasonal_app_icon_plan_ar.md (م4)
class SeasonalGreetingGate extends StatefulWidget {
  const SeasonalGreetingGate({
    required this.child,
    this.service,
    this.checkEvery = const Duration(seconds: 3),
    super.key,
  });

  final Widget child;

  /// للاختبار؛ الافتراضي [SeasonalIconService.instance].
  final SeasonalIconService? service;

  /// المحاولة الأولى بعد هذه المدة (حتى تستقر شاشات الإقلاع)، ثم كل مثلها.
  final Duration checkEvery;

  @override
  State<SeasonalGreetingGate> createState() => _SeasonalGreetingGateState();
}

class _SeasonalGreetingGateState extends State<SeasonalGreetingGate> {
  SeasonalIconService get _service =>
      widget.service ?? SeasonalIconService.instance;

  Timer? _timer;
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    _service.active.addListener(_onActiveChanged);
    _onActiveChanged();
  }

  @override
  void dispose() {
    _service.active.removeListener(_onActiveChanged);
    _timer?.cancel();
    super.dispose();
  }

  /// لا مؤقت إلا أثناء مناسبة لم تظهر تهنئتها بعد، فلا عمل في باقي السنة.
  Future<void> _onActiveChanged() async {
    _timer?.cancel();
    _timer = null;
    if (!_service.active.value.isSeasonal) return;
    if (await _service.pendingGreeting() == null) return;
    if (!mounted) return;
    _timer = Timer.periodic(widget.checkEvery, (_) => _tryShow());
  }

  bool _homeIsInFront() {
    if (!TickerMode.valuesOf(context).enabled) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return false;
    // كل المسارات من هنا إلى الجذر في المقدمة (لا شاشة ولا نافذة فوقها).
    BuildContext? ctx = context;
    while (ctx != null) {
      final route = ModalRoute.of(ctx);
      if (route == null) break;
      if (!route.isCurrent) return false;
      ctx = route.navigator?.context;
    }
    try {
      final ops = context.read<OpenOpsRegistry>();
      if (ops.hasUnsavedSale || ops.hasUnsavedReturn) return false;
    } catch (_) {
      // بلا سجل عمليات (اختبار أو شاشة قبل التهيئة) لا يوجد ما يمنع.
    }
    return true;
  }

  Future<void> _tryShow() async {
    if (_showing || !mounted || !_homeIsInFront()) return;
    final occasion = await _service.pendingGreeting();
    if (!mounted) return;
    if (occasion == null) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    if (!_homeIsInFront()) return;
    _showing = true;
    _timer?.cancel();
    _timer = null;
    await _service.markGreeted(occasion);
    if (!mounted) return;
    await SeasonalGreetingDialog.show(
      context,
      occasion: occasion,
      greeting: _service.config.greetingFor(occasion),
    );
    _showing = false;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

