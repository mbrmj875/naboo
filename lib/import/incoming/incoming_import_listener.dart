// يفتح «ماذا في الملف؟» حين يصل ملف بالمشاركة أو «فتح بواسطة».
// يعمل بعد الدخول فقط، ولمن يرى شاشة الاستيراد.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../home/employee_access_policy.dart';
import '../../home/home_dashboard_resolver.dart';
import '../../navigation/app_root_navigator_key.dart';
import '../../navigation/content_navigation.dart';
import '../../providers/business_features_provider.dart';
import '../../providers/permissions_provider.dart';
import '../../services/business_setup_settings.dart';
import '../../services/license_service.dart';
import '../ui/import_hub_screen.dart';
import 'incoming_import_file.dart';

class IncomingImportListener extends StatefulWidget {
  const IncomingImportListener({super.key, required this.child});

  final Widget child;

  @override
  State<IncomingImportListener> createState() => _IncomingImportListenerState();
}

class _IncomingImportListenerState extends State<IncomingImportListener> {
  final _files = IncomingImportFiles.instance;

  @override
  void initState() {
    super.initState();
    _files.pending.addListener(_onFile);
    unawaited(_files.start());
    WidgetsBinding.instance.addPostFrameCallback((_) => _onFile());
  }

  @override
  void dispose() {
    _files.pending.removeListener(_onFile);
    super.dispose();
  }

  void _onFile() {
    if (!mounted || _files.pending.value == null) return;
    final nav = appRootNavigatorKey.currentState;
    final navCtx = appRootNavigatorKey.currentContext;
    if (nav == null || navCtx == null) {
      // الواجهة لم تُبنَ بعد: نعيد المحاولة في الإطار التالي.
      WidgetsBinding.instance.addPostFrameCallback((_) => _onFile());
      return;
    }
    final features = context.read<BusinessFeaturesProvider>().data;
    final policy = EmployeeAccessPolicy(
      can: context.read<PermissionsProvider>().can,
      features: features,
      restricted:
          LicenseService.instance.state.status == LicenseStatus.restricted,
      hiddenRouteIds: HomeDashboardResolver.resolve(features).hideNavRouteIds,
    );
    final file = _files.consume();
    if (file == null) return;
    if (!policy.isVisible(AppContentRoutes.settingsRestore)) {
      ScaffoldMessenger.maybeOf(navCtx)?.showSnackBar(
        const SnackBar(
          content: Text('استيراد الملفات لصاحب المحل أو لمن عنده صلاحيته.'),
        ),
      );
      return;
    }
    final oil = features.enableOilChange ||
        features.effectiveVertical == BusinessVertical.oilChange;
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) =>
              ImportHubScreen(showVehicles: oil, initialFile: file),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
