// خطة الاستيراد: «ماذا تنقل إلى نابو؟» — مدخل واحد لكل أنواع الاستيراد.

import 'package:flutter/material.dart';

import '../../theme/app_spacing.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';
import '../../verticals/oil_change/widgets/oil_change_royal_card.dart';
import '../incoming/incoming_import_file.dart';
import '../morabaa/morabaa_export.dart';
import '../parties/party_schema.dart';
import 'any_file_import_screen.dart';
import 'morabaa_import_screen.dart';
import 'page_read_screen.dart';
import 'party_import_wizard_screen.dart';
import 'product_import_wizard_screen.dart';
import 'qr_upload_screen.dart';

class ImportHubScreen extends StatelessWidget {
  const ImportHubScreen({
    super.key,
    this.showVehicles = false,
    this.initialFile,
  });

  /// السيارات لمحلات تبديل الدهن فقط.
  final bool showVehicles;

  /// ملف وصل بالمشاركة أو رفع QR: يكفي اختيار نوعه.
  final ImportIncomingFile? initialFile;

  Future<void> _fromComputer(BuildContext context) async {
    final f = await QrUploadScreen.open(context);
    if (f == null || !context.mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) =>
            ImportHubScreen(showVehicles: showVehicles, initialFile: f),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = OilChangeFormTheme.wrap(context, Theme.of(context));
    return Theme(
      data: theme,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) {
            final gold = OilChangeFormTheme.goldOf(context);
            final sec = OilChangeFormTheme.secondaryText(context);
            Widget tile(
              IconData icon,
              String title,
              String subtitle,
              Widget Function() screen,
            ) => ListTile(
              contentPadding: const EdgeInsets.symmetric(
                vertical: AppSpacing.xs,
              ),
              leading: Icon(icon, color: gold, size: 30),
              title: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text(subtitle, style: TextStyle(color: sec)),
              trailing: const Icon(Icons.chevron_left_rounded),
              onTap: () => Navigator.of(
                context,
              ).push(MaterialPageRoute<void>(builder: (_) => screen())),
            );
            return Scaffold(
              appBar: OilChangeFormTheme.appBar(
                context: context,
                title: 'الانتقال إلى نابو',
                actions: const [],
              ),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    if (initialFile == null)
                      Text(
                        'انقل بياناتك من برنامجك القديم أو من ملف Excel. ترى '
                        'كل شيء قبل الحفظ، ويمكنك التراجع خلال 7 أيام.',
                        style: TextStyle(color: sec, height: 1.45),
                      )
                    else
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'وصل ملف',
                        icon: Icons.attach_file_rounded,
                        children: [
                          Text(
                            initialFile!.name,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            'اختر ما في الملف لتنتقل إلى ربط الأعمدة. لا يُحفظ '
                            'شيء قبل أن ترى المعاينة.',
                            style: TextStyle(color: sec, height: 1.45),
                          ),
                        ],
                      ),
                    const SizedBox(height: AppSpacing.md),
                    OilChangeRoyalCard.section(
                      context: context,
                      title: 'لا تعرف ما في الملف؟',
                      icon: Icons.auto_awesome_rounded,
                      children: [
                        tile(
                          Icons.folder_open_rounded,
                          initialFile == null
                              ? 'افتح أي ملف'
                              : 'اقرأ الملف وقل لي ما فيه',
                          'Excel، Word، CSV، صفحة ويب، جهات اتصال، أو ملف '
                          'مضغوط. نابو يقول ما فيه وأين يذهب',
                          () => AnyFileImportScreen(
                            showVehicles: showVehicles,
                            initialFile: initialFile,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    OilChangeRoyalCard.section(
                      context: context,
                      title: initialFile == null
                          ? 'أو اختر ما تنقله'
                          : 'أو اختر ما في الملف بنفسك',
                      icon: Icons.move_down_rounded,
                      children: [
                        tile(
                          Icons.inventory_2_rounded,
                          'المواد',
                          'الأسماء والأسعار والكميات والباركود',
                          () => ProductImportWizardScreen(
                            initialFile: initialFile,
                          ),
                        ),
                        const Divider(height: 1),
                        tile(
                          Icons.people_alt_rounded,
                          PartyKind.customer.labelAr,
                          'الأسماء والهواتف والديون القديمة',
                          () => PartyImportWizardScreen(
                            kind: PartyKind.customer,
                            initialFile: initialFile,
                          ),
                        ),
                        const Divider(height: 1),
                        tile(
                          Icons.local_shipping_rounded,
                          PartyKind.supplier.labelAr,
                          'الأسماء والهواتف وما لهم عليك',
                          () => PartyImportWizardScreen(
                            kind: PartyKind.supplier,
                            initialFile: initialFile,
                          ),
                        ),
                        if (showVehicles) ...[
                          const Divider(height: 1),
                          tile(
                            Icons.directions_car_rounded,
                            PartyKind.vehicle.labelAr,
                            'اللوحات والأنواع والعدادات وأصحابها',
                            () => PartyImportWizardScreen(
                              kind: PartyKind.vehicle,
                              initialFile: initialFile,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (initialFile == null && MorabaaBridge.supported) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'كنت تستعمل برنامج المربع؟',
                        icon: Icons.computer_rounded,
                        children: [
                          tile(
                            Icons.sync_alt_rounded,
                            'انقل من المربع مباشرة',
                            'المواد والزبائن والموردون، دون تغيير شيء في المربع',
                            () => const MorabaaImportScreen(),
                          ),
                        ],
                      ),
                    ],
                    if (initialFile == null) ...[
                      const SizedBox(height: AppSpacing.md),
                      OilChangeRoyalCard.section(
                        context: context,
                        title: 'الملف ليس على هذا الجهاز؟',
                        icon: Icons.devices_rounded,
                        children: [
                          ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.xs,
                            ),
                            leading: Icon(
                              Icons.qr_code_2_rounded,
                              color: gold,
                              size: 30,
                            ),
                            title: const Text(
                              'أرسله من الكمبيوتر',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                            subtitle: Text(
                              'افتح naboo.fun/u واكتب رمزاً يظهر هنا',
                              style: TextStyle(color: sec),
                            ),
                            trailing: const Icon(Icons.chevron_left_rounded),
                            onTap: () => _fromComputer(context),
                          ),
                          const Divider(height: 1),
                          tile(
                            Icons.menu_book_rounded,
                            'دفتر أو ورق مكتوب',
                            'صوّر الصفحات أو اختر PDF، وراجع كل سطر بجانب صورته',
                            () => PageReadScreen(showVehicles: showVehicles),
                          ),
                          const Divider(height: 1),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.sm,
                            ),
                            child: Text(
                              'في واتساب: اضغط الملف ← مشاركة ← «استيراد إلى نابو».',
                              style: TextStyle(color: sec, height: 1.45),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
