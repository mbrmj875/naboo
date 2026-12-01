// قارئ Excel القديم (.xls، صيغة BIFF8 من Excel 97 إلى 2003 و LibreOffice).
//
// الملف «مستند مركّب» (OLE2) فيه تيار اسمه Workbook. نقرأ منه أسماء الأوراق
// والنصوص المشتركة (SST) وخلايا النص والأرقام ونتائج المعادلات المحفوظة.
// لا نعيد حساب المعادلات، والتاريخ يبقى رقماً تسلسلياً كما في قارئ .xlsx.

import 'dart:typed_data';

import '../raw_table.dart';
import 'xlsx_source.dart';

/// المستند المركّب (Compound File Binary): تيارات بأسمائها.
class Ole2File {
  Ole2File._(
    this._b,
    this._sectorSize,
    this._fat,
    this._miniFat,
    this._miniStream,
    this._miniCutoff,
    this.entries,
  );

  final Uint8List _b;
  final int _sectorSize;
  final List<int> _fat;
  final List<int> _miniFat;
  final Uint8List _miniStream;
  final int _miniCutoff;

  /// اسم التيار ← (أول قطاع، الحجم).
  final Map<String, ({int start, int size})> entries;

  static bool matches(Uint8List b) =>
      b.length >= 512 &&
      b[0] == 0xD0 &&
      b[1] == 0xCF &&
      b[2] == 0x11 &&
      b[3] == 0xE0 &&
      b[4] == 0xA1 &&
      b[5] == 0xB1 &&
      b[6] == 0x1A &&
      b[7] == 0xE1;

  static Ole2File parse(Uint8List b) {
    final d = ByteData.sublistView(b);
    int u32(int o) => d.getUint32(o, Endian.little);
    final sectorSize = 1 << d.getUint16(0x1E, Endian.little);
    final miniSize = 1 << d.getUint16(0x20, Endian.little);
    final numFat = u32(0x2C);
    final firstDir = u32(0x30);
    final miniCutoff = u32(0x38);
    final firstMiniFat = u32(0x3C);
    var difatSector = u32(0x44);
    final perSector = sectorSize ~/ 4;
    int off(int s) => (s + 1) * sectorSize;
    bool inFile(int s) => s >= 0 && off(s) + sectorSize <= b.length;

    // جدول القطاعات (FAT) من قائمة DIFAT.
    final fatSectors = <int>[];
    for (var i = 0; i < 109 && fatSectors.length < numFat; i++) {
      fatSectors.add(u32(0x4C + i * 4));
    }
    var guard = 0;
    while (fatSectors.length < numFat &&
        difatSector < 0xFFFFFFFA &&
        inFile(difatSector) &&
        guard++ < 10000) {
      final o = off(difatSector);
      for (var i = 0; i < perSector - 1 && fatSectors.length < numFat; i++) {
        fatSectors.add(u32(o + i * 4));
      }
      difatSector = u32(o + (perSector - 1) * 4);
    }
    final fat = <int>[];
    for (final s in fatSectors) {
      if (!inFile(s)) continue;
      final o = off(s);
      for (var i = 0; i < perSector; i++) {
        fat.add(u32(o + i * 4));
      }
    }

    Uint8List chain(int start, [int? size]) {
      final out = BytesBuilder(copy: false);
      var s = start;
      var n = 0;
      while (s < 0xFFFFFFFA && inFile(s) && n++ <= fat.length) {
        out.add(Uint8List.sublistView(b, off(s), off(s) + sectorSize));
        s = s < fat.length ? fat[s] : 0xFFFFFFFE;
      }
      final all = out.takeBytes();
      return size != null && size < all.length
          ? Uint8List.sublistView(all, 0, size)
          : all;
    }

    // الدليل: 128 بايت لكل مدخل.
    final dir = chain(firstDir);
    final entries = <String, ({int start, int size})>{};
    var rootStart = 0xFFFFFFFE;
    var rootSize = 0;
    final dd = ByteData.sublistView(dir);
    for (var o = 0; o + 128 <= dir.length; o += 128) {
      final nameLen = dd.getUint16(o + 0x40, Endian.little);
      final type = dir[o + 0x42];
      if (type == 0 || nameLen < 2 || nameLen > 64) continue;
      final units = <int>[
        for (var i = 0; i < nameLen - 2; i += 2)
          dd.getUint16(o + i, Endian.little),
      ];
      final name = String.fromCharCodes(units);
      final start = dd.getUint32(o + 0x74, Endian.little);
      final size = dd.getUint32(o + 0x78, Endian.little);
      if (type == 5) {
        rootStart = start;
        rootSize = size;
      } else if (type == 2) {
        entries[name] = (start: start, size: size);
      }
    }
    final miniStream = rootStart < 0xFFFFFFFA
        ? chain(rootStart, rootSize)
        : Uint8List(0);
    final miniFatBytes = firstMiniFat < 0xFFFFFFFA
        ? chain(firstMiniFat)
        : Uint8List(0);
    final mfd = ByteData.sublistView(miniFatBytes);
    final miniFat = <int>[
      for (var i = 0; i + 4 <= miniFatBytes.length; i += 4)
        mfd.getUint32(i, Endian.little),
    ];
    final f = Ole2File._(
      b,
      sectorSize,
      fat,
      miniFat,
      miniStream,
      miniCutoff,
      entries,
    );
    f._miniSize = miniSize;
    return f;
  }

  int _miniSize = 64;

  /// محتوى التيار، أو null إن لم يوجد.
  Uint8List? stream(String name) {
    ({int start, int size})? e;
    for (final k in entries.keys) {
      if (k.toLowerCase() == name.toLowerCase()) e = entries[k];
    }
    if (e == null) return null;
    if (e.size < _miniCutoff) {
      final out = BytesBuilder(copy: false);
      var s = e.start;
      var n = 0;
      while (s < 0xFFFFFFFA && n++ <= _miniFat.length) {
        final o = s * _miniSize;
        if (o + _miniSize > _miniStream.length) break;
        out.add(Uint8List.sublistView(_miniStream, o, o + _miniSize));
        s = s < _miniFat.length ? _miniFat[s] : 0xFFFFFFFE;
      }
      final all = out.takeBytes();
      return Uint8List.sublistView(all, 0, e.size.clamp(0, all.length));
    }
    final out = BytesBuilder(copy: false);
    var s = e.start;
    var n = 0;
    while (s < 0xFFFFFFFA && n++ <= _fat.length) {
      final o = (s + 1) * _sectorSize;
      if (o + _sectorSize > _b.length) break;
      out.add(Uint8List.sublistView(_b, o, o + _sectorSize));
      s = s < _fat.length ? _fat[s] : 0xFFFFFFFE;
    }
    final all = out.takeBytes();
    return Uint8List.sublistView(all, 0, e.size.clamp(0, all.length));
  }
}

class XlsSource {
  XlsSource._();

  static List<RawTable> fromBytes(Uint8List bytes) {
    final Ole2File ole;
    try {
      ole = Ole2File.parse(bytes);
    } catch (_) {
      throw const ImportFileException(
        'xls_broken',
        'تعذر فتح ملف Excel القديم. قد يكون تالفاً أو محمياً بكلمة سر.',
      );
    }
    final wb = ole.stream('Workbook') ?? ole.stream('Book');
    if (wb == null) {
      throw const ImportFileException(
        'xls_no_workbook',
        'الملف ليس ملف Excel (.xls).',
      );
    }
    return _Biff(wb).read();
  }
}

class _Rec {
  const _Rec(this.type, this.offset, this.data);
  final int type;
  final int offset;
  final Uint8List data;
}

class _Biff {
  _Biff(this.s) : d = ByteData.sublistView(s);

  final Uint8List s;
  final ByteData d;

  static const _bof = 0x0809;
  static const _eof = 0x000A;
  static const _boundSheet = 0x0085;
  static const _sst = 0x00FC;
  static const _continue = 0x003C;
  static const _filePass = 0x002F;
  static const _labelSst = 0x00FD;
  static const _label = 0x0204;
  static const _number = 0x0203;
  static const _rk = 0x027E;
  static const _mulRk = 0x00BD;
  static const _boolErr = 0x0205;
  static const _formula = 0x0006;
  static const _string = 0x0207;

  List<_Rec> _records(int from) {
    final out = <_Rec>[];
    var o = from;
    while (o + 4 <= s.length) {
      final type = d.getUint16(o, Endian.little);
      final len = d.getUint16(o + 2, Endian.little);
      if (o + 4 + len > s.length) break;
      out.add(_Rec(type, o, Uint8List.sublistView(s, o + 4, o + 4 + len)));
      o += 4 + len;
      if (type == _eof) break;
    }
    return out;
  }

  List<RawTable> read() {
    final globals = _records(0);
    if (globals.isEmpty || globals.first.type != _bof) {
      throw const ImportFileException(
        'xls_broken',
        'تعذر فتح ملف Excel القديم. قد يكون تالفاً.',
      );
    }
    final version = ByteData.sublistView(
      globals.first.data,
    ).getUint16(0, Endian.little);
    if (version != 0x0600) {
      throw const ImportFileException(
        'xls_too_old',
        'هذا ملف Excel قديم جداً (قبل 97). افتحه في Excel واحفظه باسم «مصنف Excel (.xlsx)».',
      );
    }
    final sheets = <({String name, int pos})>[];
    var sst = const <String>[];
    for (var i = 0; i < globals.length; i++) {
      final r = globals[i];
      if (r.type == _filePass) {
        throw const ImportFileException(
          'xls_password',
          'ملف Excel محمي بكلمة سر. افتحه في Excel وأزل كلمة السر ثم اختره.',
        );
      }
      if (r.type == _boundSheet && r.data.length >= 8) {
        final rd = ByteData.sublistView(r.data);
        final pos = rd.getUint32(0, Endian.little);
        final kind = r.data[5]; // 0 = ورقة عادية
        if (kind != 0) continue;
        final name = _shortString(r.data, 6);
        sheets.add((name: name, pos: pos));
      } else if (r.type == _sst) {
        final chunks = <Uint8List>[r.data];
        for (
          var j = i + 1;
          j < globals.length && globals[j].type == _continue;
          j++
        ) {
          chunks.add(globals[j].data);
        }
        sst = _readSst(chunks);
      }
    }
    final tables = <RawTable>[];
    for (final sh in sheets) {
      if (sh.pos >= s.length) continue;
      tables.add(RawTable.fromGrid(sh.name, _sheetGrid(sh.pos, sst)));
    }
    if (tables.isEmpty) {
      throw const ImportFileException(
        'xls_no_sheets',
        'لم أجد أي ورقة فيها بيانات داخل ملف Excel.',
      );
    }
    return tables;
  }

  /// ShortXLUnicodeString: طول بايت، ثم علم، ثم الحروف.
  static String _shortString(Uint8List b, int o) {
    if (o + 2 > b.length) return '';
    final cch = b[o];
    final high = b[o + 1] & 1 == 1;
    return _chars(b, o + 2, cch, high);
  }

  static String _chars(Uint8List b, int o, int cch, bool high) {
    final units = <int>[];
    for (var i = 0; i < cch; i++) {
      if (high) {
        if (o + 1 >= b.length) break;
        units.add(b[o] | (b[o + 1] << 8));
        o += 2;
      } else {
        if (o >= b.length) break;
        units.add(b[o]);
        o += 1;
      }
    }
    return String.fromCharCodes(units);
  }

  /// النصوص المشتركة، وقد تمتد عبر سجلات CONTINUE (وعند كل امتداد في وسط
  /// النص يأتي علم جديد يقول إن كانت الحروف بايتاً أو بايتين).
  static List<String> _readSst(List<Uint8List> chunks) {
    var ci = 0;
    var p = 0;
    bool more() {
      while (ci < chunks.length && p >= chunks[ci].length) {
        ci++;
        p = 0;
      }
      return ci < chunks.length;
    }

    int byte() {
      if (!more()) throw const FormatException('sst');
      return chunks[ci][p++];
    }

    int u16() => byte() | (byte() << 8);
    int u32() => u16() | (u16() << 16);
    void skip(int n) {
      for (var i = 0; i < n; i++) {
        byte();
      }
    }

    final out = <String>[];
    try {
      u32(); // مجموع الإشارات
      final unique = u32();
      for (var k = 0; k < unique && more(); k++) {
        final cch = u16();
        final flags = byte();
        var high = flags & 0x01 != 0;
        final rich = flags & 0x08 != 0;
        final ext = flags & 0x04 != 0;
        final runs = rich ? u16() : 0;
        final extLen = ext ? u32() : 0;
        final units = <int>[];
        while (units.length < cch) {
          if (p >= chunks[ci].length) {
            // نهاية السجل في وسط النص: السجل التالي يبدأ بعلم جديد.
            ci++;
            p = 0;
            if (ci >= chunks.length) break;
            high = chunks[ci][p++] & 0x01 != 0;
            continue;
          }
          if (high) {
            units.add(byte() | (byte() << 8));
          } else {
            units.add(byte());
          }
        }
        out.add(String.fromCharCodes(units));
        skip(runs * 4 + extLen);
      }
    } on FormatException {
      // ملف ناقص: نكتفي بما قُرئ.
    }
    return out;
  }

  List<List<String?>> _sheetGrid(int pos, List<String> sst) {
    final grid = <List<String?>>[];
    void put(int r, int c, String? v) {
      if (v == null) return;
      if (r > XlsxSource.maxRows + 1) {
        throw const ImportFileException(
          'xls_too_big',
          'الملف أكبر من 100,000 سطر. قسّمه إلى ملفات أصغر.',
        );
      }
      while (grid.length <= r) {
        grid.add(<String?>[]);
      }
      final row = grid[r];
      while (row.length <= c) {
        row.add(null);
      }
      row[c] = v;
    }

    final recs = _records(pos);
    ({int r, int c})? pendingString;
    for (final rec in recs) {
      final b = rec.data;
      final rd = ByteData.sublistView(b);
      int u16(int o) => rd.getUint16(o, Endian.little);
      switch (rec.type) {
        case _labelSst when b.length >= 10:
          final i = rd.getUint32(6, Endian.little);
          put(u16(0), u16(2), i < sst.length ? sst[i] : null);
        case _label when b.length >= 9:
          put(u16(0), u16(2), _chars(b, 9, u16(6), b[8] & 1 == 1));
        case _number when b.length >= 14:
          put(u16(0), u16(2), _num(rd.getFloat64(6, Endian.little)));
        case _rk when b.length >= 10:
          put(u16(0), u16(2), _num(_rkValue(rd.getUint32(6, Endian.little))));
        case _mulRk when b.length >= 6:
          final r = u16(0);
          var c = u16(2);
          for (var o = 4; o + 6 <= b.length - 2; o += 6) {
            put(r, c++, _num(_rkValue(rd.getUint32(o + 2, Endian.little))));
          }
        case _boolErr when b.length >= 8:
          if (b[7] == 0) put(u16(0), u16(2), b[6] != 0 ? 'نعم' : 'لا');
        case _formula when b.length >= 14:
          final r = u16(0);
          final c = u16(2);
          if (b[12] == 0xFF && b[13] == 0xFF) {
            switch (b[6]) {
              case 0: // النص في سجل STRING التالي
                pendingString = (r: r, c: c);
              case 1:
                put(r, c, b[8] != 0 ? 'نعم' : 'لا');
            }
          } else {
            put(r, c, _num(rd.getFloat64(6, Endian.little)));
          }
        case _string when b.length >= 3:
          final at = pendingString;
          if (at != null) {
            put(at.r, at.c, _chars(b, 3, u16(0), b[2] & 1 == 1));
            pendingString = null;
          }
      }
    }
    return grid;
  }

  static double _rkValue(int rk) {
    double v;
    if (rk & 0x02 != 0) {
      v = (rk >> 2).toSigned(30).toDouble();
    } else {
      final bd = ByteData(8)..setUint32(4, rk & 0xFFFFFFFC, Endian.little);
      v = bd.getFloat64(0, Endian.little);
    }
    return rk & 0x01 != 0 ? v / 100 : v;
  }

  static String? _num(double v) {
    if (v.isNaN || v.isInfinite) return null;
    if (v == v.truncateToDouble() && v.abs() < 1e15) {
      return v.toInt().toString();
    }
    // 0.1+0.2 → 0.30000000000000004: 12 رقماً معنوياً تكفي للأسعار.
    final s = v.toStringAsPrecision(12);
    return s.contains('e')
        ? v.toString()
        : s.replaceFirst(RegExp(r'\.?0+$'), '');
  }
}
