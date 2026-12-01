import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../raw_table.dart';
import 'document_sources.dart';
import 'text_decode.dart';
import 'xls_source.dart';
import 'xlsx_source.dart';

/// نوع الملف كما عُرف من محتواه (لا من امتداده).
enum ImportFileKind {
  xlsx,
  xls,
  csv,
  sqlite,
  docx,
  ods,
  html,
  xml,
  json,
  vcard,
  text,
  archive,
}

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
/// يعرف النوع من محتوى الملف لا من اسمه: Excel الحديث والقديم، Word،
/// LibreOffice، ملف مضغوط (كل ما فيه)، قاعدة SQLite، ثم النصوص: جهات اتصال،
/// JSON، صفحة ويب، XML، وإلا CSV أو نص حر. الصور و PDF تذهب لقراءة الصفحات.
class ImportFileReader {
  ImportFileReader._();

  static Future<ImportFileContent> read(
    Uint8List bytes, {
    required String fileName,
    int depth = 0,
  }) async {
    if (depth > 3) {
      throw const ImportFileException(
        'zip_nested',
        'ملفات مضغوطة داخل بعضها. فُكّ ضغطها واختر الملف.',
      );
    }
    if (bytes.isEmpty) {
      throw const ImportFileException('empty', 'الملف فارغ.');
    }
    if (Ole2File.matches(bytes)) {
      return _readOle2(bytes, fileName);
    }
    final binary = _knownBinary(bytes);
    if (binary != null) throw binary;
    if (_isGzip(bytes)) {
      final inner = Uint8List.fromList(const GZipDecoder().decodeBytes(bytes));
      final base = fileName.toLowerCase().endsWith('.gz')
          ? fileName.substring(0, fileName.length - 3)
          : fileName;
      return read(inner, fileName: base, depth: depth + 1);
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
      if (zip.findFile('word/document.xml') != null) {
        return ImportFileContent(
          kind: ImportFileKind.docx,
          fileName: fileName,
          tables: DocumentSources.docx(zip),
        );
      }
      if (zip.findFile('content.xml') != null) {
        return ImportFileContent(
          kind: ImportFileKind.ods,
          fileName: fileName,
          tables: DocumentSources.ods(zip),
        );
      }
      return _readArchive(zip, fileName, depth);
    }
    if (_looksBinary(bytes)) {
      throw const ImportFileException(
        'unsupported',
        'هذا الملف لا يحمل بيانات يقرؤها نابو (برنامج أو صيغة مغلقة). '
            'إن كانت فيه بيانات محلك فصدّرها من برنامجها إلى Excel.',
      );
    }
    return _readText(bytes, fileName);
  }

  static ImportFileContent _readText(Uint8List bytes, String fileName) {
    final text = ImportTextDecode.decode(bytes);
    final base = p.basenameWithoutExtension(fileName);
    ImportFileContent out(ImportFileKind k, List<RawTable> t) =>
        ImportFileContent(kind: k, fileName: fileName, tables: t);
    if (DocumentSources.looksVcard(text)) {
      return out(ImportFileKind.vcard, [DocumentSources.vcard(text)]);
    }
    if (DocumentSources.looksJson(text)) {
      try {
        return out(ImportFileKind.json, DocumentSources.json(text));
      } on ImportFileException {
        // ليس JSON صالحاً: يُقرأ نصاً.
      }
    }
    // ملف XML (ومنه جدول Excel 2003 وعنصره <Table>) قبل فحص HTML.
    final xmlFirst =
        text.trimLeft().startsWith('<?xml') &&
        !RegExp(r'<html', caseSensitive: false).hasMatch(text);
    if (xmlFirst) {
      try {
        return out(ImportFileKind.xml, DocumentSources.xml(text));
      } on ImportFileException {
        // ليس XML صالحاً: نجرّب HTML ثم النص.
      }
    }
    if (DocumentSources.looksHtml(text)) {
      return out(ImportFileKind.html, DocumentSources.html(text));
    }
    if (!xmlFirst && text.trimLeft().startsWith('<')) {
      try {
        return out(ImportFileKind.xml, DocumentSources.xml(text));
      } on ImportFileException {
        // XML بلا قائمة: يُقرأ نصاً.
      }
    }
    final table = DocumentSources.textTable(text, base);
    return out(
      table.headers.length == 1 && table.headers.first == 'النص'
          ? ImportFileKind.text
          : ImportFileKind.csv,
      [table],
    );
  }

  static ImportFileContent _readOle2(Uint8List bytes, String fileName) {
    final Ole2File ole;
    try {
      ole = Ole2File.parse(bytes);
    } catch (_) {
      throw const ImportFileException(
        'ole_broken',
        'تعذر فتح الملف. قد يكون تالفاً أو محمياً بكلمة سر.',
      );
    }
    final names = ole.entries.keys.map((k) => k.toLowerCase()).toSet();
    if (names.contains('workbook') || names.contains('book')) {
      return ImportFileContent(
        kind: ImportFileKind.xls,
        fileName: fileName,
        tables: XlsSource.fromBytes(bytes),
      );
    }
    if (names.contains('worddocument')) {
      throw const ImportFileException(
        'doc_old',
        'هذا ملف Word قديم (.doc). افتحه في Word واحفظه باسم «مستند Word (.docx)» ثم اختره.',
      );
    }
    if (names.contains('encryptedpackage')) {
      throw const ImportFileException(
        'office_password',
        'الملف محمي بكلمة سر. افتحه وأزل كلمة السر ثم اختره.',
      );
    }
    throw const ImportFileException(
      'unsupported',
      'هذا ملف مكتب قديم لا يحمل جدولاً يقرؤه نابو. صدّره إلى Excel ثم اختره.',
    );
  }

  /// ملف مضغوط: يُقرأ كل ملف فيه (حتى 20)، وكل جدول باسم ملفه.
  static Future<ImportFileContent> _readArchive(
    Archive zip,
    String fileName,
    int depth,
  ) async {
    final inner = zip.files.where((f) {
      if (!f.isFile || f.size == 0) return false;
      final n = f.name.toLowerCase();
      return !n.startsWith('__macosx/') && !p.basename(n).startsWith('.');
    }).toList();
    if (inner.isEmpty) {
      throw const ImportFileException('zip_empty', 'الملف المضغوط فارغ.');
    }
    if (inner.length > 20) {
      throw ImportFileException(
        'zip_too_many',
        'الملف المضغوط فيه ${inner.length} ملفاً. فُكّ ضغطه واختر الملفات المهمة.',
      );
    }
    if (inner.length == 1) {
      return read(
        inner.single.content,
        fileName: p.basename(inner.single.name),
        depth: depth + 1,
      );
    }
    final tables = <RawTable>[];
    final skipped = <String>[];
    for (final f in inner) {
      final name = p.basename(f.name);
      try {
        final c = await read(f.content, fileName: name, depth: depth + 1);
        for (final t in c.tables) {
          tables.add(
            RawTable(
              name: c.tables.length == 1
                  ? p.basenameWithoutExtension(name)
                  : '${p.basenameWithoutExtension(name)} / ${t.name}',
              headers: t.headers,
              rows: t.rows,
            ),
          );
        }
      } on ImportFileException {
        skipped.add(name);
      }
    }
    if (tables.isEmpty) {
      throw ImportFileException(
        'zip_nothing',
        'لم أجد في الملف المضغوط ملفاً فيه بيانات (${skipped.join('، ')}).',
      );
    }
    return ImportFileContent(
      kind: ImportFileKind.archive,
      fileName: fileName,
      tables: tables,
    );
  }

  /// صيغ نعرفها ولا تُقرأ هنا: رسالة تقول ماذا يفعل صاحب المحل.
  static ImportFileException? _knownBinary(Uint8List b) {
    bool at(int o, List<int> sig) {
      if (b.length < o + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[o + i] != sig[i]) return false;
      }
      return true;
    }

    if (at(0, const [0x25, 0x50, 0x44, 0x46]) || // %PDF
        at(0, const [0x89, 0x50, 0x4E, 0x47]) || // PNG
        at(0, const [0xFF, 0xD8, 0xFF]) || // JPEG
        at(0, const [0x47, 0x49, 0x46, 0x38]) || // GIF
        (at(0, const [0x52, 0x49, 0x46, 0x46]) &&
            at(8, const [0x57, 0x45, 0x42, 0x50])) || // WEBP
        at(4, const [0x66, 0x74, 0x79, 0x70])) {
      // ftyp: HEIC من الآيفون
      return const ImportFileException(
        'needs_page_read',
        'هذا ملف صورة أو PDF. نابو يقرؤه صفحةً صفحة بالذكاء من «صفحات الدفتر أو كشف».',
      );
    }
    if (at(4, 'Standard Jet DB'.codeUnits) ||
        at(4, 'Standard ACE DB'.codeUnits)) {
      return const ImportFileException(
        'access',
        'هذا ملف Access. افتحه في Access وصدّر الجدول إلى Excel ثم اختره.',
      );
    }
    if (at(0, const [0x52, 0x61, 0x72, 0x21]) ||
        at(0, const [0x37, 0x7A, 0xBC, 0xAF])) {
      return const ImportFileException(
        'rar',
        'هذا ملف مضغوط RAR أو 7z. فُكّ ضغطه ثم اختر الملف الذي فيه.',
      );
    }
    return null;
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
