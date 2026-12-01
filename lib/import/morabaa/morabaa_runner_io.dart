import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'morabaa_export.dart';

bool get morabaaSupported => !kIsWeb && Platform.isWindows;

const _asset = 'assets/migration/naboo_morabaa_export.ps1';

Future<MorabaaExport> runMorabaaExport() async {
  if (!morabaaSupported) {
    return const MorabaaExport(
      ok: false,
      error: 'unsupported',
      messageAr: 'النقل من المربع يعمل في نابو لويندوز فقط.',
    );
  }
  final dir = await Directory.systemTemp.createTemp('naboo_morabaa_');
  final out = Directory('${dir.path}\\out');
  final script = File('${dir.path}\\naboo_morabaa_export.ps1');
  final data = await rootBundle.load(_asset);
  await script.writeAsBytes(data.buffer.asUint8List(), flush: true);
  try {
    await Process.run('powershell.exe', [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      '-OutDir',
      out.path,
    ], runInShell: false).timeout(const Duration(minutes: 5));
  } catch (_) {
    return const MorabaaExport(
      ok: false,
      error: 'run',
      messageAr:
          'تعذّر تشغيل القراءة من المربع. صدّر من المربع إلى Excel ثم اختر الملف.',
    );
  }
  final result = File('${out.path}\\result.json');
  if (!await result.exists()) {
    return const MorabaaExport(
      ok: false,
      error: 'no_result',
      messageAr:
          'لم تكتمل القراءة من المربع. صدّر من المربع إلى Excel ثم اختر الملف.',
    );
  }
  return MorabaaExport.parse(await result.readAsString(), out.path);
}

Future<List<int>> readMorabaaFile(String path) => File(path).readAsBytes();
