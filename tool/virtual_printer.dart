// طابعة وهمية على الشبكة لتجربة الطباعة بلا طابعة حقيقية.
//
//   dart run tool/virtual_printer.dart [المنفذ=9100] [مجلد الحفظ=build/virtual_printer]
//
// تفهم لغات الطابعات الثلاث كما يرسلها التطبيق:
// - ESC/POS: طابعة الوصل (وبعض طابعات الملصقات).
// - TSPL: أغلب طابعات الملصقات (Xprinter، TSC، HPRT، Gprinter).
// - ZPL: طابعات Zebra.
//
// لتجربة طابعتين معاً (وصل وملصقات) شغّل نسختين على منفذين:
//   dart run tool/virtual_printer.dart 9100 build/vp_receipt
//   dart run tool/virtual_printer.dart 9101 build/vp_sticker
//
// ثم في التطبيق: الطباعة ← طابعة شبكة ← عنوان هذا الحاسوب والمنفذ. من محاكي
// أندرويد عنوان الحاسوب هو 10.0.2.2. كل ما يصل يُحفظ صورة PNG كما كانت
// ستطبعه الطابعة بالضبط، ومعه ملف الأوامر الخام (.bin).
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:naboo/printing/label_commands.dart';

Future<void> main(List<String> args) async {
  final port = args.isNotEmpty ? int.parse(args[0]) : 9100;
  final outDir = Directory(args.length > 1 ? args[1] : 'build/virtual_printer')
    ..createSync(recursive: true);
  final server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
  final ips = [
    for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
      for (final a in i.addresses)
        if (!a.isLoopback) a.address,
  ];
  stdout.writeln('الطابعة الوهمية تعمل على: ${ips.join('، ')} المنفذ $port');
  stdout.writeln('ما يصلها يُحفظ في: ${outDir.absolute.path}');
  var n = 0;
  await for (final socket in server) {
    final b = BytesBuilder();
    await for (final chunk in socket) {
      b.add(chunk);
    }
    final data = b.toBytes();
    final job = ++n;
    final lang = _language(data);
    File('${outDir.path}/job_${job}_$lang.bin').writeAsBytesSync(data);
    final pages = LabelCommands.decodeAny(data);
    if (pages.isEmpty) {
      stdout.writeln('وصلت ${data.length} بايت ($lang) بلا صورة.');
      continue;
    }
    for (var i = 0; i < pages.length; i++) {
      final p = pages[i];
      final f = File('${outDir.path}/job_${job}_${lang}_${i + 1}.png')
        ..writeAsBytesSync(img.encodePng(_image(p)));
      stdout.writeln('$lang ${p.width}×${p.height} نقطة ← ${f.path}');
    }
  }
}

String _language(Uint8List d) {
  final head = String.fromCharCodes(d.take(4));
  if (head.startsWith('SIZE')) return 'tspl';
  if (head.startsWith('^XA')) return 'zpl';
  return 'escpos';
}

img.Image _image(LabelPage p) {
  final im = img.Image(width: p.width, height: p.height);
  for (var y = 0; y < p.height; y++) {
    for (var x = 0; x < p.width; x++) {
      final v = p.isBlack(x, y) ? 0 : 255;
      im.setPixelRgb(x, y, v, v, v);
    }
  }
  return im;
}
