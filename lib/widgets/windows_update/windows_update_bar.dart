import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../navigation/app_root_navigator_key.dart';
import '../../providers/open_ops_registry.dart';
import '../../services/app_remote_config_service.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/windows_update/windows_updater_service.dart';
import '../../theme/app_corner_style.dart';

/// شريط تحديث ويندوز الصغير أعلى الشاشة (قرار المالك 2026-12-02: نافذة عند
/// الإقلاع + شريط أثناء العمل). لا يظهر شيء ما دام لا تحديث.
///
/// يسجّل أيضاً: الفحص الدوري، والتثبيت عند إغلاق البرنامج، ورسالة
/// «تم التحديث» بعد الفتح.
class WindowsUpdateBar extends StatefulWidget {
  const WindowsUpdateBar({super.key, WindowsUpdaterService? service})
      : _service = service;

  final WindowsUpdaterService? _service;

  @override
  State<WindowsUpdateBar> createState() => _WindowsUpdateBarState();
}

class _WindowsUpdateBarState extends State<WindowsUpdateBar> {
  WindowsUpdaterService get _svc =>
      widget._service ?? WindowsUpdaterService.instance;

  AppLifecycleListener? _life;
  bool _hidden = false;
  String? _afterLaunch;
  Timer? _afterLaunchTimer;

  static Future<String> _installed() async =>
      (await PackageInfo.fromPlatform()).version;

  @override
  void initState() {
    super.initState();
    if (widget._service != null) return;
    _life = AppLifecycleListener(
      onExitRequested: () async {
        await _svc.installIfRequestedOnExit();
        return AppExitResponse.exit;
      },
    );
    _svc.startPeriodicCheck(installedVersion: _installed);
    unawaited(_showAfterLaunch());
  }

  Future<void> _showAfterLaunch() async {
    final msg = await _svc.takeResultAfterLaunch(await _installed());
    if (msg == null || !mounted) return;
    setState(() => _afterLaunch = msg);
    _afterLaunchTimer = Timer(const Duration(seconds: 10), () {
      if (mounted) setState(() => _afterLaunch = null);
    });
  }

  @override
  void dispose() {
    _life?.dispose();
    _afterLaunchTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _svc,
      builder: (context, _) {
        final after = _afterLaunch;
        if (after != null) {
          return _BarFrame(
            icon: Icons.check_circle_outline,
            text: after,
            actions: [
              _BarAction(
                label: 'إغلاق',
                onTap: () => setState(() => _afterLaunch = null),
              ),
            ],
          );
        }
        final phase = _svc.phase;
        // الشريط يُخفى بـ×، لكن التحميل والجاهزية يظهران دائماً.
        if (phase == WindowsUpdatePhase.idle ||
            (_hidden && phase == WindowsUpdatePhase.available)) {
          return const SizedBox.shrink();
        }
        return _content(context, phase);
      },
    );
  }

  Widget _content(BuildContext context, WindowsUpdatePhase phase) {
    final v = _svc.latestVersion;
    switch (phase) {
      case WindowsUpdatePhase.available:
        return _BarFrame(
          icon: Icons.system_update_alt,
          text: 'تحديث جديد $v متوفر',
          actions: [
            _BarAction(
              label: 'تحديث الآن',
              primary: true,
              onTap: () => unawaited(_svc.download()),
            ),
            _BarAction(
              label: 'لاحقاً',
              onTap: () => setState(() => _hidden = true),
            ),
          ],
        );
      case WindowsUpdatePhase.downloading:
        return _BarFrame(
          icon: Icons.downloading,
          text: 'جارٍ تحميل التحديث $v… ${_progressLabel()}',
          progress: _svc.progress,
          busy: true,
          actions: [_BarAction(label: 'إيقاف', onTap: _svc.cancel)],
        );
      case WindowsUpdatePhase.ready:
        return _BarFrame(
          icon: Icons.restart_alt,
          text: _svc.installOnExit
              ? 'التحديث $v جاهز، وسيُثبَّت عند إغلاق البرنامج'
              : 'التحديث $v جاهز. سيُغلق نابو لثوانٍ ثم يفتح، وبياناتك محفوظة',
          actions: [
            _BarAction(
              label: 'أعد التشغيل الآن',
              primary: true,
              onTap: () => unawaited(restartToUpdate(context, _svc)),
            ),
            if (!_svc.installOnExit)
              _BarAction(
                label: 'عند إغلاق البرنامج',
                onTap: () => _svc.setInstallOnExit(true),
              ),
          ],
        );
      case WindowsUpdatePhase.installing:
        return const _BarFrame(
          icon: Icons.hourglass_top,
          text: 'جارٍ التحديث… سيعود نابو بعد ثوانٍ',
          busy: true,
          actions: [],
        );
      case WindowsUpdatePhase.failed:
        return _BarFrame(
          icon: Icons.error_outline,
          text: _svc.error ?? 'تعذّر التحديث',
          error: true,
          actions: [
            _BarAction(
              label: 'حاول مجدداً',
              primary: true,
              onTap: () => unawaited(_svc.download()),
            ),
            _BarAction(label: 'من الموقع', onTap: _openWebsite),
          ],
        );
      case WindowsUpdatePhase.idle:
        return const SizedBox.shrink();
    }
  }

  String _progressLabel() {
    final mb = _svc.received / (1024 * 1024);
    final p = _svc.progress;
    if (p == null) return '${mb.toStringAsFixed(1)} م.ب';
    final totalMb = _svc.total / (1024 * 1024);
    return '${(p * 100).round()}٪ · ${mb.toStringAsFixed(1)} / ${totalMb.toStringAsFixed(1)} م.ب';
  }

  Future<void> _openWebsite() async {
    final url = AppRemoteConfigService.instance.current
        .downloadUrlForPlatform(isWindows: true);
    final u = Uri.tryParse(url);
    if (u != null) await launchUrl(u, mode: LaunchMode.externalApplication);
  }
}

/// «أعد التشغيل الآن»: يمنع الإغلاق فوق فاتورة مفتوحة، يرفع ما لم يُرسَل،
/// ثم يشغّل المثبّت الصامت ويغلق نابو.
Future<void> restartToUpdate(
  BuildContext context,
  WindowsUpdaterService svc,
) async {
  final ops = Provider.of<OpenOpsRegistry?>(context, listen: false);
  if (ops != null && (ops.hasUnsavedSale || ops.hasUnsavedReturn)) {
    final nav = appRootNavigatorKey.currentContext;
    if (nav != null && nav.mounted) {
      ScaffoldMessenger.maybeOf(nav)?.showSnackBar(
        const SnackBar(
          content: Text('أكمل الفاتورة المفتوحة أولاً، ثم أعد التشغيل للتحديث.'),
        ),
      );
    }
    return;
  }
  await svc.install(
    beforeInstall: () => CloudSyncService.instance.syncNow(),
  );
}

class _BarFrame extends StatelessWidget {
  const _BarFrame({
    required this.icon,
    required this.text,
    required this.actions,
    this.progress,
    this.error = false,
    this.busy = false,
  });

  final IconData icon;
  final String text;
  final List<Widget> actions;
  final double? progress;
  final bool error;

  /// شريط تقدّم تحت السطر: بنسبة إن عُرف الحجم، ومتحرّك إن لم يُعرف.
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = error ? cs.error : cs.onSurface;
    return Material(
      color: cs.surfaceContainerHighest,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 8, 6),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: error ? cs.error : cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 2,
                      softWrap: true,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: fg, fontWeight: FontWeight.w600),
                    ),
                  ),
                  ...actions,
                ],
              ),
            ),
            if (busy)
              LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                color: cs.primary,
                backgroundColor: cs.outlineVariant,
              ),
          ],
        ),
      ),
    );
  }
}

class _BarAction extends StatelessWidget {
  const _BarAction({
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(borderRadius: context.appCorners.sm);
    final child = Text(label);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: primary
          ? FilledButton(
              onPressed: onTap,
              style: FilledButton.styleFrom(shape: shape),
              child: child,
            )
          : TextButton(
              onPressed: onTap,
              style: TextButton.styleFrom(shape: shape),
              child: child,
            ),
    );
  }
}

/// نافذة «تحديث جديد» عند الإقلاع. «تحديث الآن» يبدأ التحميل والشريط يكمل،
/// و«لاحقاً» يُخفيها حتى اليوم التالي.
Future<void> showWindowsUpdateDialog(
  BuildContext context, {
  WindowsUpdaterService? service,
}) async {
  final svc = service ?? WindowsUpdaterService.instance;
  if (svc.phase != WindowsUpdatePhase.available &&
      svc.phase != WindowsUpdatePhase.ready) {
    return;
  }
  if (await svc.dismissedToday()) return;
  if (!context.mounted) return;
  final size = svc.info.sizeBytes;
  final sizeLine =
      size > 0 ? ' · الحجم ${(size / (1024 * 1024)).toStringAsFixed(1)} م.ب' : '';
  final notes = svc.info.notesAr;
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => AlertDialog(
      title: Text('تحديث جديد ${svc.latestVersion}'),
      content: SingleChildScrollView(
        child: Text(
          'نسختك ${svc.installedVersion}$sizeLine'
          '${notes.isNotEmpty ? '\n\n$notes' : ''}'
          '\n\nيُحمَّل داخل البرنامج، وتستطيع متابعة البيع أثناء التحميل.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            unawaited(svc.dismissForToday());
          },
          child: const Text('لاحقاً'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            unawaited(svc.download());
          },
          child: const Text('تحديث الآن'),
        ),
      ],
    ),
  );
}
