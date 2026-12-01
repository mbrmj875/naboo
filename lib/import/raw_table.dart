// خطة الاستيراد، المرحلة 1: الجدول الخام كما قُرئ من الملف، قبل أي فهم.

/// سطر من الملف كما هو، برقمه في الملف الأصلي (ليُذكر في أسباب الرفض).
class RawRow {
  const RawRow(this.sourceRow, this.cells);

  /// رقم السطر في الملف (1 = أول سطر في الورقة، بما فيه سطر العناوين).
  final int sourceRow;
  final List<String?> cells;

  String? cell(int col) => col >= 0 && col < cells.length ? cells[col] : null;

  bool get isBlank => cells.every((c) => c == null || c.trim().isEmpty);
}

/// ورقة واحدة: عناوين الأعمدة ثم الأسطر.
class RawTable {
  RawTable({required this.name, required this.headers, required this.rows});

  /// اسم الورقة أو الجدول (لملف فيه أكثر من ورقة).
  final String name;
  final List<String> headers;
  final List<RawRow> rows;

  int get columnCount => headers.length;

  /// يبني جدولاً من مصفوفة خلايا. سطر العناوين: أول سطر (في أول 20) فيه
  /// أكثر خلايا نصية — فعنوان مثل «قائمة مواد المحل» فوق الجدول لا يُحسب
  /// عناوين. الأسطر الفارغة تماماً تُحذف، والأعمدة بلا عنوان تأخذ «عمود N».
  static RawTable fromGrid(String name, List<List<String?>> grid) {
    final headerIndex = _headerRow(grid);
    if (headerIndex < 0) {
      return RawTable(name: name, headers: const [], rows: const []);
    }
    var width = 0;
    for (final r in grid) {
      if (r.length > width) width = r.length;
    }
    final headerRow = grid[headerIndex];
    final headers = <String>[
      for (var c = 0; c < width; c++)
        () {
          final h = c < headerRow.length ? headerRow[c]?.trim() ?? '' : '';
          return h.isEmpty ? 'عمود ${c + 1}' : h;
        }(),
    ];
    // أعمدة فارغة في آخر الجدول (بلا عنوان ولا قيمة) تُقص.
    var used = width;
    while (used > 0) {
      final c = used - 1;
      final hasHeader =
          c < headerRow.length && (headerRow[c]?.trim().isNotEmpty ?? false);
      final hasValue = grid.any(
        (r) => c < r.length && (r[c]?.trim().isNotEmpty ?? false),
      );
      if (hasHeader || hasValue) break;
      used--;
    }
    final rows = <RawRow>[];
    for (var i = headerIndex + 1; i < grid.length; i++) {
      final r = grid[i];
      final cells = <String?>[
        for (var c = 0; c < used; c++) c < r.length ? r[c] : null,
      ];
      final row = RawRow(i + 1, cells);
      if (!row.isBlank) rows.add(row);
    }
    return RawTable(name: name, headers: headers.sublist(0, used), rows: rows);
  }

  static final _numberLike = RegExp(
    r'^[\s\d\u0660-\u0669\u06F0-\u06F9.,٬٫\-+()]+$',
  );

  static int _headerRow(List<List<String?>> grid) {
    var best = -1;
    var bestScore = 0;
    var seen = 0;
    for (var i = 0; i < grid.length && seen < 20; i++) {
      final cells = grid[i].where((c) => c != null && c.trim().isNotEmpty);
      if (cells.isEmpty) continue;
      seen++;
      final text = cells.where((c) => !_numberLike.hasMatch(c!.trim())).length;
      if (text > bestScore) {
        best = i;
        bestScore = text;
      }
    }
    if (best >= 0 && bestScore >= 2) return best;
    // جدول بعمود نصي واحد: أول سطر غير فارغ.
    for (var i = 0; i < grid.length; i++) {
      if (grid[i].any((c) => c != null && c.trim().isNotEmpty)) return i;
    }
    return -1;
  }
}

/// سبب رفض الملف كله (لا سطر واحد)، برسالة يفهمها صاحب المحل.
class ImportFileException implements Exception {
  const ImportFileException(this.code, this.messageAr);

  final String code;
  final String messageAr;

  @override
  String toString() => 'ImportFileException($code)';
}
