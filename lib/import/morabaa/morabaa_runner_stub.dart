import 'morabaa_export.dart';

const morabaaSupported = false;

Future<MorabaaExport> runMorabaaExport() async => const MorabaaExport(
  ok: false,
  error: 'unsupported',
  messageAr: 'النقل من المربع يعمل في نابو لويندوز فقط.',
);

Future<List<int>> readMorabaaFile(String path) async => const [];
