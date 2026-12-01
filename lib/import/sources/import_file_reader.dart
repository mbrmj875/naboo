import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../raw_table.dart';
import 'csv_source.dart';
import 'xlsx_source.dart';

/// نوع الملف كما عُرف من محتواه (لا من امتداده).
enum ImportFileKind { xlsx, csv, sqlite }

/// ما قُرئ من الملف: ورقة أو أكثر.
class ImportFileContent {
  const ImportFileContent({
    required this.kind,
    required this.fileName,
    required this.tables,
  });

  final ImportFileKind kind;
  final String fileName;
  final List<RawTable> tables;
}

/// يفتح أي ملف يختاره صاحب المحل ويعيد جداوله الخام.
///
/// يعرف النوع من أول بايتات الملف: Excel حديث، ملف مضغوط فيه ملف واحد
/// مدعوم، قاعدة SQLite (أو مضغوطة gzip)، وإلا يُقرأ نصاً (CSV).
class ImportFileReader {
  ImportFileReader._();

  static Future<ImportFileContent> read(
    Uint8List bytes, {
    required String fileName,
  }) async {
    if (bytes.isEmpty) {
      throw const ImportFileException('empty', 'الملف فارغ.');
    }
    if (_isOle2(bytes)) {
      throw const ImportFileException(
        'xls_old',
        'هذا ملف Excel قديم (.xls). افتحه في Excel واحفظه باسم «مصنف Excel (.xlsx)» ثم اختره.',
      );
    }
    if (_isGzip(bytes)) {
      final inner = Uint8List.fromList(const GZipDecoder().decodeBytes(bytes));
      final base = fileName.toLowerCase().endsWith('.gz')
          ? fileName.substring(0, fileName.length - 3)
          : fileName;
      return read(inner, fileName: base);
    }
    if (_isSqlite(bytes)) {
      return ImportFileContent(
        kind: ImportFileKind.sqlite,
        fileName: fileName,
        tables: await _readSqlite(bytes),
      );
    }
    if (_isZip(bytes)) {
      final Archive zip;
      try {
        zip = ZipDecoder().decodeBytes(bytes);
      } catch (_) {
        throw const ImportFileException(
          'zip_broken',
          'تعذر فتح الملف المضغوط. قد يكون تالفاً أو محمياً بكلمة سر.',
        );
      }
      if (zip.findFile('xl/workbook.xml') != null) {
        return ImportFileContent(
          kind: ImportFileKind.xlsx,
          fileName: fileName,
          tables: XlsxSource.fromBytes(bytes),
        );
      }
      // ملف مضغوط عادي: يُقبل إن كان فيه ملف واحد مدعوم.
      final candidates = zip.files.where((f) {
        if (!f.isFile) return false;
        final n = f.name.toLowerCase();
        if (n.startsWith('__macosx/') || p.basename(n).startsWith('.')) {
          return false;
        }
        return n.endsWith('.xlsx') ||
            n.endsWith('.csv') ||
            n.endsWith('.txt') ||
            n.endsWith('.db') ||
            n.endsWith('.sqlite') ||
            n.endsWith('.sqlite3');
      }).toList();
      if (candidates.length != 1) {
        throw ImportFileException(
          'zip_ambiguous',
          candidates.isEmpty
              ? 'الملف المضغوط لا يحتوي ملف Excel أو CSV أو قاعدة بيانات.'
              : 'الملف المضغوط فيه ${candidates.length} ملفات. فُكّ ضغطه واختر الملف المطلوب وحده.',
        );
      }
      final f = candidates.single;
      return read(f.content, fileName: p.basename(f.name));
    }
    if (_looksBinary(bytes)) {
      throw const ImportFileException(
        'unsupported',
        'نوع الملف غير مدعوم. المدعوم: Excel (.xlsx)، CSV، أو قاعدة بيانات (.db).',
      );
    }
    return ImportFileContent(
      kind: ImportFileKind.csv,
      fileName: fileName,
      tables: [
        CsvSource.fromBytes(bytes, name: p.basenameWithoutExtension(fileName)),
      ],
    );
  }

  static Future<List<RawTable>> _readSqlite(Uint8List bytes) async {
    final dir = await getDatabasesPath();
    final tmp = p.join(
      dir,
      'import_src_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    await databaseFactory.writeDatabaseBytes(tmp, bytes);
    Database? db;
    try {
      db = await openDatabase(tmp);
      final names = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%' AND name <> 'android_metadata' "
        'ORDER BY name',
      );
      final tables = <RawTable>[];
      for (final n in names) {
        final name = n['name'] as String;
        final q = '"${name.replaceAll('"', '""')}"';
        final cols = await db.rawQuery('PRAGMA table_info($q)');
        final headers = [for (final c in cols) (c['name'] ?? '').toString()];
        if (headers.isEmpty) continue;
        final rows = await db.rawQuery(
          'SELECT * FROM $q ORDER BY rowid LIMIT ${XlsxSource.maxRows + 1}',
        );
        if (rows.length > XlsxSource.maxRows) {
          throw ImportFileException(
            'db_too_big',
            'الجدول «$name» أكبر من 100,000 سطر.',
          );
        }
        tables.add(
          RawTable(
            name: name,
            headers: headers,
            rows: [
              for (var i = 0; i < rows.length; i++)
                RawRow(i + 2, [for (final h in headers) _cellText(rows[i][h])]),
            ],
          ),
        );
      }
      if (tables.isEmpty) {
        throw const ImportFileException(
          'db_empty',
          'قاعدة البيانات لا تحتوي جداول.',
        );
      }
      return tables;
    } on ImportFileException {
      rethrow;
    } on DatabaseException {
      throw const ImportFileException(
        'db_broken',
        'تعذر قراءة قاعدة البيانات. قد تكون تالفة أو مشفرة.',
      );
    } finally {
      await db?.close();
      try {
        await databaseFactory.deleteDatabase(tmp);
      } catch (_) {}
    }
  }

  static String? _cellText(Object? v) {
    if (v == null) return null;
    if (v is double && v == v.truncateToDouble() && v.abs() < 1e15) {
      return v.toInt().toString();
    }
    if (v is List<int>) return null; // صورة أو بيانات ثنائية
    return v.toString();
  }

  static bool _isGzip(Uint8List b) =>
      b.length >= 2 && b[0] == 0x1f && b[1] == 0x8b;

  static bool _isZip(Uint8List b) =>
      b.length >= 4 &&
      b[0] == 0x50 &&
      b[1] == 0x4B &&
      b[2] == 0x03 &&
      b[3] == 0x04;

  static bool _isOle2(Uint8List b) =>
      b.length >= 8 &&
      b[0] == 0xD0 &&
      b[1] == 0xCF &&
      b[2] == 0x11 &&
      b[3] == 0xE0 &&
      b[4] == 0xA1 &&
      b[5] == 0xB1 &&
      b[6] == 0x1A &&
      b[7] == 0xE1;

  static bool _isSqlite(Uint8List b) {
    const magic = 'SQLite format 3';
    if (b.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (b[i] != magic.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// صورة أو PDF أو برنامج: فيه بايت صفر في أول 4 كيلو (النص لا يحتويه).
  static bool _looksBinary(Uint8List b) {
    final n = b.length < 4096 ? b.length : 4096;
    // UTF-16 يبدأ بعلامة ترتيب ويحتوي أصفاراً، وهو نص.
    if (n >= 2 &&
        ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
      return false;
    }
    for (var i = 0; i < n; i++) {
      if (b[i] == 0) return true;
    }
    if (n >= 4 &&
        b[0] == 0x25 &&
        b[1] == 0x50 &&
        b[2] == 0x44 &&
        b[3] == 0x46) {
      return true; // %PDF
    }
    return false;
  }
}
