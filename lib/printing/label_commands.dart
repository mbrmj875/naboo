/// أوامر طابعات الملصقات بلغاتها الثلاث، وفكّها.
///
/// Dart خالص بلا Flutter: تستعمله الطابعة الوهمية (`tool/virtual_printer.dart`)
/// والاختبارات لتتأكد أن ما يصل الطابعة هو الملصق نفسه نقطةً بنقطة.
///
/// الصورة معبأة كما في `MonoBitmap`: كل بايت 8 نقاط أفقية، البت الأعلى أولاً،
/// و1 = أسود.
library;

import 'dart:convert';
import 'dart:typed_data';

/// صفحة أبيض وأسود (صورة الملصق أو ما فُكّ من الأوامر).
class LabelPage {
  LabelPage(this.width, this.height, this.bits);

  final int width;
  final int height;
  final Uint8List bits;

  int get bytesPerRow => (width + 7) >> 3;

  bool isBlack(int x, int y) =>
      (bits[y * bytesPerRow + (x >> 3)] & (0x80 >> (x & 7))) != 0;

  /// صفحة بيضاء بمقاس معيّن.
  factory LabelPage.blank(int width, int height) =>
      LabelPage(width, height, Uint8List(((width + 7) >> 3) * height));

  void _set(int x, int y) =>
      bits[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);

  /// تدوير بأرباع دورة مع عقارب الساعة (1 = 90° يميناً، 2 = مقلوب،
  /// 3 = 90° يساراً). نقطة (x,y) تذهب حيث تذهب في الصورة المدارة.
  LabelPage rotated(int quarterTurns) {
    final t = quarterTurns % 4;
    if (t == 0) return this;
    final out = t.isOdd
        ? LabelPage.blank(height, width)
        : LabelPage.blank(width, height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (!isBlack(x, y)) continue;
        switch (t) {
          case 1:
            out._set(height - 1 - y, x);
          case 2:
            out._set(width - 1 - x, height - 1 - y);
          default:
            out._set(y, width - 1 - x);
        }
      }
    }
    return out;
  }

  /// إزاحة الرسم داخل الصفحة نفسها (موجب = يمين/أسفل). ما يخرج يُقص.
  LabelPage shifted(int dx, int dy) {
    if (dx == 0 && dy == 0) return this;
    final out = LabelPage.blank(width, height);
    for (var y = 0; y < height; y++) {
      final ny = y + dy;
      if (ny < 0 || ny >= height) continue;
      for (var x = 0; x < width; x++) {
        final nx = x + dx;
        if (nx < 0 || nx >= width || !isBlack(x, y)) continue;
        out._set(nx, ny);
      }
    }
    return out;
  }

  /// لرأس طابعة الوصل بعرض [headDots]: الأعرض يُصغَّر بنسبته، والأضيق
  /// يتوسط الرأس (طابعات كثيرة تتجاهل أمر التوسيط مع الصور).
  LabelPage fittedToHead(int headDots) {
    if (headDots <= 0 || width == headDots) return this;
    if (width < headDots) {
      final out = LabelPage.blank(headDots, height);
      final left = (headDots - width) ~/ 2;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          if (isBlack(x, y)) out._set(x + left, y);
        }
      }
      return out;
    }
    final k = headDots / width;
    final h = (height * k).round().clamp(1, height);
    final out = LabelPage.blank(headDots, h);
    for (var y = 0; y < h; y++) {
      final sy = (y / k).floor().clamp(0, height - 1);
      for (var x = 0; x < headDots; x++) {
        final sx = (x / k).floor().clamp(0, width - 1);
        if (isBlack(sx, sy)) out._set(x, y);
      }
    }
    return out;
  }
}

/// كيف يتقدم الورق بعد كل ملصق في ESC/POS.
enum EscposFeed {
  /// لفافة متصلة: تغذية قصيرة ثم قص.
  roll,

  /// ملصقات بفراغ: تغذية الفراغ بالضبط بعد الملصق، بلا قص ولا حسّاس
  /// (طابعات الوصل العادية).
  gap,

  /// حسّاس الطابعة: GS FF (طابعات ملصقات تفهم ESC/POS).
  sensor,
}

abstract final class LabelCommands {
  static String _mm(double v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  /// TSPL (Xprinter، TSC، HPRT، Gprinter…).
  ///
  /// في أمر BITMAP البت 0 يطبع نقطة سوداء، فتُقلب البتات. [gapMm] = الفراغ
  /// بين الملصقات (0 للفافة المتصلة).
  static Uint8List tspl(
    LabelPage p, {
    required double widthMm,
    required double heightMm,
    double gapMm = 2,
    int copies = 1,
  }) {
    final b = BytesBuilder(copy: false);
    void line(String s) => b.add(ascii.encode('$s\r\n'));
    line('SIZE ${_mm(widthMm)} mm,${_mm(heightMm)} mm');
    line('GAP ${_mm(gapMm)} mm,0 mm');
    line('DIRECTION 1,0');
    line('REFERENCE 0,0');
    line('CLS');
    b.add(ascii.encode('BITMAP 0,0,${p.bytesPerRow},${p.height},0,'));
    final inv = Uint8List(p.bits.length);
    for (var i = 0; i < inv.length; i++) {
      inv[i] = ~p.bits[i] & 0xFF;
    }
    b.add(inv);
    b.add(ascii.encode('\r\n'));
    line('PRINT 1,${copies.clamp(1, 20)}');
    return b.toBytes();
  }

  /// ZPL (Zebra). ^GFA بالست عشري، و1 = أسود.
  static Uint8List zpl(LabelPage p, {int copies = 1}) {
    final hex = StringBuffer();
    for (final v in p.bits) {
      hex.write(v.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    final total = p.bits.length;
    final s =
        '^XA^PW${p.width}^LL${p.height}^LH0,0'
        '^FO0,0^GFA,$total,$total,${p.bytesPerRow},$hex^FS'
        '^PQ${copies.clamp(1, 20)}^XZ';
    return Uint8List.fromList(ascii.encode(s));
  }

  /// ESC/POS: صورة نقطية (GS v 0). ملصقات منفصلة: بعد كل ملصق GS FF
  /// (التقدم لبداية الملصق التالي). لفافة: تغذية ثم قص.
  static Uint8List escpos(
    LabelPage p, {
    bool roll = false,
    EscposFeed? feed,
    int gapDots = 16,
    int copies = 1,
  }) {
    const band = 128;
    final mode = feed ?? (roll ? EscposFeed.roll : EscposFeed.sensor);
    final b = BytesBuilder(copy: false);
    for (var c = 0; c < copies.clamp(1, 20); c++) {
      b.add(const [0x1B, 0x40]);
      b.add(const [0x1B, 0x61, 0x00]);
      for (var top = 0; top < p.height; top += band) {
        final h = (p.height - top).clamp(0, band);
        final x = p.bytesPerRow;
        b.add([0x1D, 0x76, 0x30, 0x00, x & 0xFF, x >> 8, h & 0xFF, h >> 8]);
        b.add(Uint8List.sublistView(p.bits, top * x, (top + h) * x));
      }
      switch (mode) {
        case EscposFeed.roll:
          b.add(const [0x1B, 0x64, 0x04]);
          b.add(const [0x1D, 0x56, 0x42, 0x00]);
        case EscposFeed.sensor:
          b.add(const [0x1D, 0x0C]);
        case EscposFeed.gap:
          // ESC J n: تغذية n نقطة بالضبط. خطوة الملصق = صورته + الفراغ.
          var left = gapDots < 0 ? 0 : gapDots;
          if (left == 0) b.add(const [0x1B, 0x4A, 0x00]);
          while (left > 0) {
            final n = left > 255 ? 255 : left;
            b.add([0x1B, 0x4A, n]);
            left -= n;
          }
      }
    }
    return b.toBytes();
  }

  // ------------------------------------------------------------- الفك

  /// يفك أي لغة من الثلاث، يتعرّف عليها من أول البايتات.
  static List<LabelPage> decodeAny(Uint8List d) {
    final head = ascii.decode(
      d.sublist(0, d.length < 8 ? d.length : 8),
      allowInvalid: true,
    );
    if (head.startsWith('SIZE')) return decodeTspl(d);
    if (head.startsWith('^XA')) return decodeZpl(d);
    return decodeEscpos(d);
  }

  static List<LabelPage> decodeTspl(Uint8List d) {
    final out = <LabelPage>[];
    var i = 0;
    final key = ascii.encode('BITMAP ');
    while (true) {
      final at = _indexOf(d, key, i);
      if (at < 0) break;
      var p = at + key.length;
      final nums = <int>[];
      var cur = StringBuffer();
      while (nums.length < 5 && p < d.length) {
        final ch = d[p++];
        if (ch == 0x2C) {
          nums.add(int.parse(cur.toString().trim()));
          cur = StringBuffer();
        } else {
          cur.writeCharCode(ch);
        }
      }
      if (nums.length < 5) break;
      final wBytes = nums[2];
      final h = nums[3];
      final n = wBytes * h;
      if (p + n > d.length) break;
      final bits = Uint8List(n);
      for (var k = 0; k < n; k++) {
        bits[k] = ~d[p + k] & 0xFF;
      }
      out.add(LabelPage(wBytes * 8, h, bits));
      i = p + n;
    }
    return out;
  }

  static List<LabelPage> decodeZpl(Uint8List d) {
    final s = ascii.decode(d, allowInvalid: true);
    final out = <LabelPage>[];
    final re = RegExp(r'\^GFA,(\d+),(\d+),(\d+),([0-9A-Fa-f]+)');
    for (final m in re.allMatches(s)) {
      final total = int.parse(m.group(1)!);
      final bpr = int.parse(m.group(3)!);
      final hex = m.group(4)!;
      if (hex.length < total * 2 || bpr <= 0) continue;
      final bits = Uint8List(total);
      for (var k = 0; k < total; k++) {
        bits[k] = int.parse(hex.substring(k * 2, k * 2 + 2), radix: 16);
      }
      out.add(LabelPage(bpr * 8, total ~/ bpr, bits));
    }
    return out;
  }

  /// صور GS v 0؛ الصفحة تنتهي عند القص (GS V) أو التقدم للملصق (GS FF).
  static List<LabelPage> decodeEscpos(Uint8List d) {
    final out = <LabelPage>[];
    final rows = BytesBuilder();
    int? width;
    var height = 0;
    void flush() {
      if (width != null && height > 0) {
        out.add(LabelPage(width!, height, rows.takeBytes()));
      }
      rows.clear();
      width = null;
      height = 0;
    }

    var i = 0;
    while (i < d.length) {
      final x = d[i];
      if (x == 0x1D &&
          i + 7 < d.length &&
          d[i + 1] == 0x76 &&
          d[i + 2] == 0x30) {
        final xb = d[i + 4] | (d[i + 5] << 8);
        final h = d[i + 6] | (d[i + 7] << 8);
        final end = i + 8 + xb * h;
        if (end > d.length) break;
        if (width != null && width != xb * 8) flush();
        width = xb * 8;
        rows.add(Uint8List.sublistView(d, i + 8, end));
        height += h;
        i = end;
      } else if (x == 0x1D && i + 1 < d.length && d[i + 1] == 0x56) {
        flush();
        i += 4;
      } else if (x == 0x1D && i + 1 < d.length && d[i + 1] == 0x0C) {
        flush();
        i += 2;
      } else if (x == 0x1B && i + 1 < d.length && d[i + 1] == 0x4A) {
        // تغذية الفراغ بعد ملصق: نهاية الصفحة.
        flush();
        i += 3;
      } else if (x == 0x1B && i + 1 < d.length) {
        i += switch (d[i + 1]) {
          0x40 => 2,
          0x61 || 0x64 => 3,
          _ => 2,
        };
      } else {
        i++;
      }
    }
    flush();
    return out;
  }

  static int _indexOf(Uint8List d, List<int> key, int from) {
    outer:
    for (var i = from; i <= d.length - key.length; i++) {
      for (var k = 0; k < key.length; k++) {
        if (d[i + k] != key[k]) continue outer;
      }
      return i;
    }
    return -1;
  }
}
